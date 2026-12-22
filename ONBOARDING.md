# Onboarding: k3d + Istio + Argo CD

By the end of this session you will have, on your laptop:

- a 3-node Kubernetes cluster (k3d)
- Istio with a Gateway API gateway on `http://*.localhost:8080`
- Istio's Bookinfo sample at `http://bookinfo.localhost:8080/productpage`
- Argo CD 3.x at `http://argocd.localhost:8080`, syncing from **your fork**
- a sample app (podinfo) at `http://sample.localhost:8080`, deployed by Argo CD from Git

This repo has a lot more in it (Flux, Argo Workflows/Events/Rollouts, Kargo, Flagger...). Ignore it
for now. Everything for today is in `onboarding.mk`; run `make onboard-<tab>` to see the targets.

---

## Why this matters

The point of today isn't Argo CD. It's **GitOps**, the model Argo CD and Flux both implement:

1. **Git holds the desired state.** What should run, at which version, with which config, all in files.
2. **A controller in the cluster makes reality match.** It watches the repo and applies what changed.
3. **Drift gets corrected.** If someone changes the cluster by hand, the controller puts it back.
4. **Every change is a commit.** It gets reviewed, has an author, and can be reverted. "What's running and
   why?" is answered by `git log`, not by asking around.

Without it, a cluster ends up as the sum of everyone's `kubectl apply`: nobody can say exactly what's
in it, review is optional, and rebuilding it depends on someone's memory. With it, the cluster is
disposable and the repo is what matters. You'll prove that in step 5 by deleting everything and
getting it back from Git.

**Why Argo CD first?** Its UI shows the model working: the resource tree, sync status, diffs, and
history. You can watch drift get reverted. Flux implements the same model with a Git-first, CLI-first
workflow. Later sessions deploy this same sample app with Flux, from the same files, to show that
the controller is replaceable and the model is what you're learning.

**What carries over to real clusters**
- Change Git, not the cluster. If a fix only exists in the cluster, it will be reverted, or lost on the next rebuild.
- Know who owns what: the platform owns shared pieces (the Gateway, the root app); each app owns its
  own manifests and routes in its own namespace.
- When something doesn't deploy, work through the layers: Git → controller sync status → Kubernetes
  objects and events → pods and logs. Most debugging is finding which layer stopped.

---

## 0. Before the session

Install:

| Tool | macOS | Check |
|---|---|---|
| Docker Desktop or Colima | `brew install colima docker && colima start --cpu 4 --memory 8` | `docker info` |
| k3d | `brew install k3d` | `k3d version` |
| kubectl | `brew install kubectl` | `kubectl version --client` |
| helm | `brew install helm` | `helm version` |
| argocd CLI (optional) | `brew install argocd` | `argocd version --client` |

Give Docker at least 4 CPUs / 8 GB.

Fork this repo on GitHub (keep it **public**: Argo CD reads it over HTTPS with no credentials), then:

```sh
git clone git@github.com:<you>/labCluster.git
cd labCluster
make preflight
```

✅ Every line is a `✓`. If origin is detected as the upstream repo, you cloned the original, not your fork.

---

## 1. Cluster + Istio (~30 min)

```sh
make onboard-cluster
```

This creates the k3d cluster `lab` from `config/k3d-cluster-no-traefik.yaml`, installs the Gateway
API CRDs, installs Istio (`istio-base`, `istiod`) with Helm, and creates `shared-gateway` in
`istio-system` (`config/istio/shared-gateway.yaml`).

✅ Checkpoint:

```sh
kubectl config current-context                 # k3d-lab
kubectl get nodes                              # 3 nodes Ready
kubectl -n istio-system get gateway            # shared-gateway  PROGRAMMED=True
kubectl -n istio-system get pods,svc           # istiod + shared-gateway-istio (auto-provisioned)
```

Now deploy Istio's sample app:

```sh
make onboard-bookinfo
```

✅ Open `http://bookinfo.localhost:8080/productpage` and refresh a few times. The reviews section
changes (no stars / black / red) because three versions are behind one Service.

**Things to understand before moving on**
- How a request gets in: browser → `localhost:8080` → k3d load balancer → port 80 on the
  `shared-gateway-istio` Service → HTTPRoute (`apps/istio-bookstore/bookinfo-gateway.yaml`) → `productpage`.
- **Gateway** (owned by the platform, one shared) vs **HTTPRoute** (owned by each app, in its own namespace).
- Why `*.localhost` works without editing `/etc/hosts`.
- Bookinfo was installed with `kubectl apply`. Nothing will fix it if it drifts. Compare that with step 3.

---

## 2. Your first GitOps commit (~15 min)

Argo CD deploys from Git, so it has to know **which** Git repo. Open
`clusters/lab/argocd/sample-app.yaml` and change `repoURL` to your fork:

```yaml
    repoURL: https://github.com/<you>/labCluster
```

Commit and push:

```sh
git commit -am "point sample-app at my fork"
git push
make onboard-check-fork        # ✓ clusters/lab/argocd/ points at https://github.com/<you>/labCluster
```

From here on, **the repo is the source of truth**. If you want something to change in the cluster,
you change Git.

---

## 3. Argo CD (~45 min)

```sh
make onboard-argocd
```

This:
1. Installs Argo CD `v3.6.4` (`bootstrap/argocd/v3.6.4/install.yaml`, server-side apply) and sets the admin password to `admin`.
2. Exposes the UI through the Istio gateway (`config/istio/argocd-httproute.yaml`).
3. Applies **one** Application by hand: `root` (`bootstrap/argocd/root-app.yaml`), pointed at your
   fork's `clusters/lab/argocd/` directory.

`root` then finds `sample-app.yaml` in that directory and creates the `sample-app` Application, which
deploys `clusters/lab/apps/sample-app/` (Deployment + Service + HTTPRoute) into namespace `sample-app`.
This is the **app of apps** pattern.

✅ Checkpoint:

```sh
kubectl -n argocd get applications      # root and sample-app: Synced / Healthy
make onboard-status
```

- `http://argocd.localhost:8080`: log in as `admin` / `admin`. Click into `sample-app` and look at the resource tree.
- `http://sample.localhost:8080`: podinfo shows "Hello from my fork".

Optional CLI:

```sh
argocd login argocd.localhost:8080 --username admin --password admin --plaintext --grpc-web
argocd app list
argocd app get sample-app
```

---

## 4. Watch the loop (~20 min)

**Change something in Git**

Edit `clusters/lab/apps/sample-app/deployment.yaml`: change `PODINFO_UI_MESSAGE`, `PODINFO_UI_COLOR`,
or `replicas`. Commit and push, then either wait (Argo CD polls about every 3 minutes) or click
**Refresh** in the UI.

✅ The rollout happens without you running `kubectl`, and the page changes.

**Change something in the cluster (drift)**

```sh
kubectl -n sample-app scale deployment podinfo --replicas=5
kubectl -n sample-app get pods -w
```

✅ Argo CD scales it back (`selfHeal: true`). In the UI, the app's history shows what happened.

**Delete from Git (prune)**

Remove `httproute.yaml` from `clusters/lab/apps/sample-app/kustomization.yaml`, commit, push.
✅ The HTTPRoute is deleted and `sample.localhost:8080` returns 404. Revert the commit to bring it back.

**Add an app (homework)**

Copy `clusters/lab/argocd/sample-app.yaml` to `clusters/lab/argocd/<name>.yaml`, point it at a new
`clusters/lab/apps/<name>/` directory, use a new hostname, and push. You don't need to touch the cluster.

---

## 5. Tear down and rebuild

```sh
make onboard-down                     # deletes the k3d cluster (asks first)
make onboard-cluster onboard-bookinfo onboard-argocd   # or just: make onboard
```

Everything except Bookinfo comes back from Git. That's the point.

---

## Troubleshooting

| Symptom | Fix |
|---|---|
| `ERROR: wrong context` | `kubectl config use-context k3d-lab`. The targets refuse to run against any other cluster. |
| `docker network k3d-lab already exists` | Leftover from an old cluster: `docker network rm k3d-lab` |
| Port 8080/8443/6445 in use | Another cluster or app is using it. `k3d cluster list`, then stop whatever is using the port. |
| `*.localhost` doesn't resolve | macOS and systemd-resolved Linux resolve any `*.localhost` to 127.0.0.1, so no `/etc/hosts` entries are needed. Elsewhere, add `127.0.0.1 <name>.localhost` to `/etc/hosts`, or use `curl -H 'Host: sample.localhost' http://127.0.0.1:8080` |
| `sample-app` is `Unknown` / "repository not found" | The fork is private or the `repoURL` has a typo. |
| Pushed but nothing changed | Click **Refresh** (polling is about every 3 min) and check `targetRevision` is your branch. |
| Containers restart after a laptop reboot | `make stop-k3d` before stopping Docker; `make start-k3d` after. Recovery: `make fix-k3d-nodes`. |

## Where this goes next

- GitOps deeper: sync waves, hooks, ApplicationSets, projects/RBAC
- Deployment lifecycle: Argo Rollouts blue/green and canary (`experiments/argo-rollouts`, `experiments/blue-green`), promotion with Kargo (`experiments/kargo`)
- Istio: sidecar/ambient mesh on `sample-app`, traffic splitting, mTLS
- The same app with Flux (`make init-k3d-istio-flux`, `clusters/lab/flux-system/`)
- Terraform through a TFE-style platform: Terrapod + LocalStack, CLI- and PR-driven runs, Terrapod configured as code. Start at [infra/terrapod/README.md](infra/terrapod/README.md#start-here)
