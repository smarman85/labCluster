# Zarf: demo and why we chose not to use it

**Decision (2026-12-28):** not for now. Our targets are AWS and Azure, which already have a registry (ECR or ACR). Rendered manifests plus an image copy do the same job, and what's in Git is what runs. We'd look again for a cluster with no registry and nowhere else to host one.

## Demo

Zarf is installed in `k3d-lab` (`make init` if it isn't).

### 1. What it does well

One file installs the app and its images, with no internet needed at deploy time:

    make deploy
    make verify

### 2. The surprise

Ask for one image, get another. This is a dry run, so no pod is created:

    kubectl create ns zarf-oops
    kubectl run demo -n zarf-oops --image=ghcr.io/stefanprodan/podinfo:6.7.1 \
      --dry-run=server -o jsonpath='{.spec.containers[0].image}{"\n"}'

Result: `127.0.0.1:31999/stefanprodan/podinfo:6.7.1-zarf-2985051089`

Zarf's mutating webhook rewrites the image of every new pod, unless the pod or its namespace is labeled `zarf.dev/agent: ignore`.

### 3. The failure

    kubectl create deploy demo -n zarf-oops --image=ghcr.io/stefanprodan/podinfo:6.7.1
    kubectl get deploy,pods -n zarf-oops -o wide
    kubectl describe pod -n zarf-oops

The Deployment still says `ghcr.io`. The pod is in `ImagePullBackOff` on an address nobody wrote, with `no basic auth credentials`. Nothing in the error mentions Zarf. This is how it broke our Argo CD install.

### 4. The alternative

Open `sample-app-rendered` in Argo CD. The registry address is in `charts/rendered/sample-app/manifest.yaml`, and that's exactly what runs.

### Clean up

    kubectl delete ns zarf-oops
    make remove     # the podinfo demo
    make destroy    # Zarf itself, with its registry and Gitea data

## Why not

- **What runs isn't what's in Git.** You have to know Zarf is there to make sense of an error, in an environment that's already hard to debug.
- **It affects every new namespace.** Anything not deployed by Zarf needs the ignore label, or it breaks.
- **It solves a problem we don't have.** Its best feature is starting a registry in a cluster that has none.

## Where it does fit

- A bare cluster with no registry, and no VM to run one on.
- Handing a self-contained installer to someone else.
- As a packager only: `zarf package mirror-resources` pushes a package's images to an existing registry, without the webhook.

## What we do instead

1. Render the manifests with the target registry's address in them.
2. Copy the images to that registry with `oras` or `skopeo`.
3. Commit the manifests. Argo CD or Flux applies them.

What we take on: finding every image, checksums, SBOMs, signing, and the copy script. Scanning manifests isn't enough to find the images; a test with no internet access caught several that weren't in any manifest. See `airgap/` for a working example.
