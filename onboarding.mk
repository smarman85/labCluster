# Onboarding path: k3d + Istio (Gateway API) + Argo CD 3.x + a sample app synced from YOUR fork.
# Walkthrough: ONBOARDING.md. Included from the Makefile; reuses CLUSTER_NAME, check-context,
# build-k3d-no-traefik, istio-crd, istio-shared-gateway, istio-bookinfo, argocd-upgrade-3, istio-argocd.
#
#   make preflight         check tools, docker, ports, and that origin is your fork
#   make onboard-cluster   k3d (no traefik) + Istio + shared Gateway API gateway
#   make onboard-bookinfo  Istio sample app        -> http://bookinfo.localhost:8080/productpage
#   make onboard-argocd    Argo CD 3.x + root app  -> http://argocd.localhost:8080  (admin / admin)
#   make onboard-status    what's running and where
#   make onboard-down      delete the cluster

.PHONY: preflight onboard onboard-cluster onboard-istio onboard-bookinfo onboard-argocd \
	onboard-root-app onboard-check-fork onboard-status onboard-down

# Your fork, from the origin remote. SSH remotes are rewritten to HTTPS: the fork is public, so
# Argo CD needs no credentials. Override with `make ... GIT_REPO_URL=https://github.com/you/labCluster`.
GIT_REPO_URL ?= $(shell git remote get-url origin 2>/dev/null | sed -E -e 's|^git@github\.com[^:]*:|https://github.com/|' \
	-e 's|^ssh://git@github\.com[^/]*/|https://github.com/|' -e 's|\.git$$||')
GIT_BRANCH ?= main
UPSTREAM_REPO := smarman85/labCluster

# Optional pin, e.g. ISTIO_VERSION=1.28.0. Empty = latest chart in the istio helm repo.
ISTIO_VERSION ?=
ISTIO_HELM_REPO := https://istio-release.storage.googleapis.com/charts

ONBOARD_TOOLS := docker k3d kubectl helm git

onboard: onboard-cluster onboard-bookinfo onboard-argocd onboard-status

preflight:
	@for t in $(ONBOARD_TOOLS); do \
	  command -v $$t >/dev/null || { echo "✗ missing tool: $$t"; exit 1; }; echo "✓ $$t"; done
	@command -v argocd >/dev/null && echo "✓ argocd CLI" || echo "- argocd CLI not installed (optional: brew install argocd)"
	@docker info >/dev/null 2>&1 || { echo "✗ docker daemon not reachable (start Docker Desktop / colima)"; exit 1; }
	@echo "✓ docker daemon"
	@! k3d cluster get $(CLUSTER_NAME) >/dev/null 2>&1 || \
	  { echo "✗ k3d cluster '$(CLUSTER_NAME)' already exists (make onboard-down to remove it)"; exit 1; }
	@for p in 8080 8443 6445; do \
	  ! lsof -nP -iTCP:$$p -sTCP:LISTEN >/dev/null 2>&1 || { echo "✗ port $$p is in use"; exit 1; }; done
	@echo "✓ ports 8080 8443 6445 free"
	@case "$(GIT_REPO_URL)" in https://github.com/*) echo "✓ repo: $(GIT_REPO_URL)";; \
	  *) echo "✗ origin is not a GitHub repo: '$(GIT_REPO_URL)'"; exit 1;; esac
	@case "$(GIT_REPO_URL)" in *$(UPSTREAM_REPO)) \
	  echo "! origin is the upstream repo, not a fork: Argo CD will sync changes you can't push";; esac

#### CLUSTER + ISTIO ####
onboard-cluster: preflight build-k3d-no-traefik onboard-istio

onboard-istio: check-context
	kubectl create namespace istio-system --dry-run=client -o yaml | kubectl apply -f -
	@helm repo list 2>/dev/null | grep -q '^istio[[:space:]]' || helm repo add istio $(ISTIO_HELM_REPO)
	helm repo update istio
	$(MAKE) istio-crd
	helm upgrade --install istio-base istio/base -n istio-system --wait $(if $(ISTIO_VERSION),--version $(ISTIO_VERSION))
	helm upgrade --install istiod istio/istiod -n istio-system --wait $(if $(ISTIO_VERSION),--version $(ISTIO_VERSION))
	$(MAKE) istio-shared-gateway

onboard-bookinfo: check-context istio-bookinfo
	kubectl -n bookinfo wait --for=condition=available deployment --all --timeout=300s
	@echo "→ http://bookinfo.localhost:8080/productpage"

#### ARGO CD ####
onboard-argocd: check-context argocd-upgrade-3 istio-argocd onboard-root-app
	@echo "→ http://argocd.localhost:8080  (admin / admin)"
	@echo "→ http://sample.localhost:8080  (once sample-app is Synced/Healthy)"

# The root Application is the only thing applied by hand; it points at clusters/lab/argocd/ in your
# fork, and every Application in that directory is then managed from Git (app of apps).
onboard-root-app: check-context onboard-check-fork
	sed -e 's|__GIT_REPO_URL__|$(GIT_REPO_URL)|' -e 's|__GIT_BRANCH__|$(GIT_BRANCH)|' \
		bootstrap/argocd/root-app.yaml | kubectl apply -f -

# Applications under clusters/lab/argocd/ are committed files, so their repoURL is edited by hand
# (ONBOARDING.md step 2). Warn, don't fail: pointing at upstream still works, it just isn't yours.
onboard-check-fork:
	@bad=$$(grep -l 'repoURL:' clusters/lab/argocd/*.yaml | xargs grep -LE 'repoURL: $(GIT_REPO_URL)(\.git)?$$' || true); \
	if [ -n "$$bad" ]; then \
	  echo "! these Applications don't point at $(GIT_REPO_URL):"; echo "$$bad" | sed 's/^/    /'; \
	  echo "  edit their repoURL, commit, and push (ONBOARDING.md step 2)"; \
	else echo "✓ clusters/lab/argocd/ points at $(GIT_REPO_URL)"; fi

#### STATUS / TEARDOWN ####
onboard-status: check-context
	@echo "--- nodes"; kubectl get nodes
	@echo "--- gateway"; kubectl -n istio-system get gateway shared-gateway
	@echo "--- routes"; kubectl get httproute -A
	@echo "--- argo cd applications"; kubectl -n argocd get applications 2>/dev/null || echo "(argo cd not installed)"

onboard-down: delete-k3d
