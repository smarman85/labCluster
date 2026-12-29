# Zarf

Podinfo as a Zarf package, deployed to the `k3d-lab` cluster.

## From scratch

At the repo root (`CLUSTER_NAME` must be `lab`):

    make build-k3d-no-traefik

Install anything else you want in the cluster (Argo CD, Istio) before `make init`,
so Zarf labels those namespaces `ignore` and leaves them alone.

Then in `experiments/zarf`:

    make init      # install Zarf, once per cluster
    make lint      # validate zarf.yaml
    make package   # connected side: build build/*.tar.zst
    make deploy    # airgapped side: deploy the package
    make verify    # check rollout and image sources
    make open      # http://localhost:9898

After a change, bump `metadata.version` in `zarf.yaml` and repeat from `make lint`.
`make remove` removes podinfo and leaves Zarf installed. `make destroy` removes Zarf itself, including
everything in its registry and Gitea; `make init` installs it again.

For the team demo, and why we chose not to use Zarf, see `notes.md`.

## Files

- `zarf.yaml`: the package.
- `values/podinfo.yaml`: chart settings.
- `scripts/lab-zarf`: runs Zarf with a kubeconfig that only contains the lab.
  `make init`, `deploy` and `remove` need it.

Zarf CLI: v1.2.0. For amd64 nodes, add `ARCH=amd64` to `make lint`, `package` and `deploy`.
