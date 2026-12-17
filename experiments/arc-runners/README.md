# ARC runner scale sets (Flux or Argo CD)

Self-hosted GitHub Actions runners on the lab cluster, using GitHub's [Actions Runner Controller](https://github.com/actions/actions-runner-controller) in runner scale set mode. Jobs run in a fresh pod each and target the set with `runs-on: <ARC_RUNNER_SET_NAME>` (default `labcluster-k3d`).

**Read the safety section before attaching runners to any repo.** A self-hosted runner executes whatever a workflow tells it to, on your machine.

## Layout

```
shared/        arc-runners namespace (Pod Security) + NetworkPolicy, used by BOTH tools
flux/          arc-scale-sets.yaml: 2 Kustomizations, controller/ then runner-set/ (includes shared/)
argocd/        2 Applications: controller.yaml, then runner-set.yaml (includes shared/);
               values/runner-set.yaml holds the runner set's Helm values
```

The runner set's Helm values exist twice: inline in `flux/runner-set/runner-set.yaml`, and in `argocd/values/runner-set.yaml`. Change both together. The security settings in `shared/` exist once.

Use **one tool per cluster** for ARC. Both make targets refuse to run if the other tool already manages it.

## Setup

1. Pick a **private** repo for the runners (see [why](#1-who-can-send-jobs-to-your-runners)), and put it in `config.local.mk` (gitignored) at the repo root:
   ```make
   ARC_GITHUB_CONFIG_URL := https://github.com/<you>/<private-repo>
   ```
2. Have a PAT ready with access to that repo. Classic: `repo` scope. Fine-grained: *Administration: read and write* on that repo.
3. Make sure the cluster runs Flux (`make flux-up`) or Argo CD. Push any changes to this folder (both tools deploy from `main`), then run one of:
   ```sh
   make arc-scale-set-flux      # Flux
   make arc-scale-set-argocd    # Argo CD
   ```
   Both dedicate `ARC_RUNNER_NODE` to CI (`make arc-runner-node`), create the `arc-runners` namespace with its Pod Security labels, ask for the PAT, and apply the pointers. The Flux path also writes the `arc-scale-set-config` ConfigMap; the Argo CD path fills your settings into the Applications.
4. Put a workflow **in the private repo** that targets the set. For example, copy `.github/workflows/runner-smoke-test.yaml` from this repo and run it from that repo's Actions tab.

Check it's working:
```sh
kubectl get pods -n arc-systems     # controller + listener Running; no runner pods while idle
kubectl get pods -n arc-runners -w  # a runner pod appears per job, on ARC_RUNNER_NODE
```

Remove it, whichever tool runs it: `make remove-arc-scale-set`. It removes the runner set first and waits, then the controller. The runner set's finalizers are cleared by the controller, so removing both at once can leave `arc-runners` stuck in `Terminating`.

### Argo CD notes

- **Ordering:** Argo CD has no `dependsOn` between Applications, so `arc-runner-set` retries until `arc-controller` has installed the CRDs. A few failed syncs right after setup are expected.
- **Label tracking (Argo CD 2.x):** ARC copies the runner set's labels onto the objects it creates. Argo CD 2.x tracks ownership with the `app.kubernetes.io/instance` label, so it would treat those objects as its own and prune them. `controller.yaml` sets `excludeLabelPropagationPrefixes` to stop that. Argo CD 3.x tracks by annotation and isn't affected.

## Safety: keeping other people's jobs off your machine, and jobs out of your cluster

### 1. Who can send jobs to your runners

A runner registered on a repo runs jobs from that repo's workflows. On a **public** repo, anyone can fork it and open a pull request that adds a workflow with `runs-on: labcluster-k3d`. For pull requests from forks, GitHub runs the workflow from the pull request's code, so a stranger's job would run on your laptop. Checks inside your own workflow files don't help, because the pull request brings its own.

What this setup does about it:

- **Runners register on a private repo only.** Both make targets require `ARC_GITHUB_CONFIG_URL` and refuses the public labCluster URL. On a private repo, only people you've given access can run workflows.
- **On any public repo you own, require approval for fork pull requests:** *Settings → Actions → General → Approval for running fork pull request workflows from contributors → Require approval for all external contributors*. "First-time contributors" isn't enough: after one merged pull request, that person's later ones run without approval.
- **Before approving a pull request,** check *Files changed* for anything under `.github/workflows/`.
- **Collaborators with write access** can always run workflows. Only add people you'd trust with your machine.
- **Never use `pull_request_target`** on a repo with self-hosted runners. It runs fork pull requests with your repo's secrets.

### 2. What a job can reach once it runs

Assume a job may be hostile, or just buggy. Every layer below was tested on the lab cluster:

| Layer | Setting | Effect |
|---|---|---|
| No cluster credentials | `automountServiceAccountToken: false` (runner-set values) | The job has no Kubernetes API token. The chart's runner service account has no permissions either. |
| Network | `shared/network-policy.yaml` | DNS and the public internet only. Pods, Services, the Kubernetes API, k3d nodes, the colima/Mac host, and your LAN are blocked. Nothing can connect *to* runner pods. |
| No privileged containers | Pod Security `enforce: baseline` on `arc-runners` (`shared/namespace.yaml`) | The API server rejects privileged pods, host mounts, and host networking in the namespace. |
| Dedicated node | `nodeSelector: workload=ci` + toleration; `make arc-runner-node` taints the node `ci=true:NoSchedule` | Jobs never share a node with apps, Gitea, or the GitOps tool. |
| Fresh pod per job | ARC ephemeral runners | Nothing carries over between jobs: no files, credentials, or caches. |
| Capacity cap | `maxRunners: 3` | A flood of queued jobs can't use up the cluster. |

### 3. Docker in jobs (off by default)

`docker build` in a job needs Docker-in-Docker, and that needs a **privileged** container. A privileged job can break out into its k3d node, and every k3d node is a container on the same colima VM, so from there it reaches the whole cluster. That's why it's off.

To turn it on deliberately:
1. Uncomment `containerMode: type: dind` in the runner-set values (both copies: `flux/runner-set/runner-set.yaml` and `argocd/values/runner-set.yaml`).
2. Change `pod-security.kubernetes.io/enforce` on `arc-runners` to `privileged` in `shared/namespace.yaml`.
3. Commit and push.

The dedicated node and network policy still apply, but the privileged-container protection is gone. Only do this with a private repo whose workflows you control.

### Limits to be honest about

- **One VM.** k3d nodes are containers on one VM, so the dedicated node separates *scheduling*, not hardware. Real isolation needs separate VMs or hosts.
- **The internet is open.** Jobs can reach any public address: they need GitHub and registries, and anything can be fetched from there. Restricting to specific hosts needs an egress proxy or a CNI with DNS-aware policies.
- **Pods already on the CI node stay there.** The NoSchedule taint doesn't evict them. `make arc-runner-node` lists them so you can move them. Pods with local-path volumes can't move, because their data lives on that node.
- **A proxy on a private address** (some corporate networks) is blocked by the network policy. Add an egress rule for just that IP and port.
