# Optional, gitignored: personal settings such as ARC_GITHUB_CONFIG_URL (see arc-scale-set-config).
-include config.local.mk

## Notes on variables and how they load
## := is eager loading and vars get interpreted on each make call
## = is lazy loading and only get called when used by a make subcommand
DATE := $(shell date +%FT%T%Z)
EXPECTED_CONTEXT := k3d-lab
CLUSTER_NAME := lab
ADMIN_PASSWORD = $$2a$$10$$fHMjO5gJhVg1fSU/lUwubO96tr4OiaKp9TdHTAjYm4z8eIfLNJOgK # admin
WEBHOOK_POD = $(shell kubectl -n argo-events get pod -l eventsource-name=webhook -o name)
WEBHOOK_MULTI = $(shell kubectl -n argo-events get pod -l eventsource-name=test-api-eventsource -o name)
CI_POD = $(shell kubectl -n ci get pod -l eventsource-name=webhook-deps-es -o name)
CI_POD_CACHE = $(shell kubectl -n ci-cache get pod -l eventsource-name=workflow-cache-es -o name)

#### CONTEXT GUARD ####
check-context:
	@[ "$$(kubectl config current-context)" = "$(EXPECTED_CONTEXT)" ] || \
	  (echo "ERROR: wrong context. Expected $(EXPECTED_CONTEXT), got $$(kubectl config current-context)" && exit 1)
	@echo "✓ Context verified: $$(kubectl config current-context)"

#### CLUSTER ####
build-cluster:
	kind create cluster --name $(CLUSTER_NAME) --config ./config/kind-cluster.yaml

# Pre-create check (build-k3d* only). Fails if a leftover k3d network exists: k3d would silently reuse it and ignore `subnet:` (no static IPs)
check-k3d-network:
	@if docker network inspect k3d-$(CLUSTER_NAME) >/dev/null 2>&1; then \
	  echo "ERROR: docker network k3d-$(CLUSTER_NAME) already exists; k3d would reuse it and ignore subnet:. Pre-create check only - if a cluster is running this is expected. Otherwise remove the leftover: docker network rm k3d-$(CLUSTER_NAME)"; exit 1; fi

build-k3d: check-k3d-network
	k3d cluster create $(CLUSTER_NAME) --config ./config/k3d-cluster.yaml

build-k3d-no-traefik: check-k3d-network
	k3d cluster create $(CLUSTER_NAME) --config ./config/k3d-cluster-no-traefik.yaml

build-cluster-self-signed:
	kind create cluster --name $(CLUSTER_NAME) --config ./config/kind-cluster-self-signed.yaml

build-k3d-self-signed: check-k3d-network
	k3d cluster create $(CLUSTER_NAME) --config ./config/k3d-cluster-self-signed.yaml

delete-cluster: check-context
	@read -p "Delete cluster $(CLUSTER_NAME)? [y/N] " confirm && [ "$$confirm" = "y" ]
	kind delete cluster -n $(CLUSTER_NAME)

delete-k3d: check-context
	@read -p "Delete k3d cluster $(CLUSTER_NAME)? [y/N] " confirm && [ "$$confirm" = "y" ]
	k3d cluster delete $(CLUSTER_NAME)
	-docker network rm k3d-$(CLUSTER_NAME) 2>/dev/null || true

# Stop k3d cleanly BEFORE `colima stop` / reboot so docker doesn't auto-restart nodes in random order
stop-k3d:
	k3d cluster stop $(CLUSTER_NAME)

start-k3d:
	k3d cluster start $(CLUSTER_NAME)
	@echo "Waiting for API server..."
	@until kubectl cluster-info > /dev/null 2>&1; do sleep 2; done
	kubectl wait --for=condition=ready node --all --timeout=120s

# Recovery after an unclean colima/docker restart (forgot `make stop-k3d`).
# Docker re-assigns agent/lb IPs on restart; k3s's network policy controller then crashloops with
# "failed to find interface with specified node ip" because the Node object still holds the old IP.
# This rewrites each Node's stored InternalIP to its container's current IP. Pods are not touched.
K3D_NET = k3d-$(CLUSTER_NAME)
fix-k3d-nodes: check-context
	@# Server can't start if another container took its pinned IP; k3d start brings it up first
	@if [ "$$(docker inspect -f '{{.State.Running}}' $(K3D_NET)-server-0)" != "true" ]; then \
	  echo "Server not running, restarting cluster in order..."; \
	  k3d cluster stop $(CLUSTER_NAME) && k3d cluster start $(CLUSTER_NAME); \
	fi
	@echo "Waiting for API server..."
	@i=0; until kubectl get --raw=/readyz > /dev/null 2>&1; do \
	  i=$$((i+1)); [ $$i -ge 60 ] && { echo "ERROR: API server not ready after 2m"; exit 1; }; sleep 2; done
	@for node in $$(docker ps -a --filter label=k3d.cluster=$(CLUSTER_NAME) --filter label=k3d.role=server --format '{{.Names}}') \
	             $$(docker ps -a --filter label=k3d.cluster=$(CLUSTER_NAME) --filter label=k3d.role=agent --format '{{.Names}}'); do \
	  i=0; ip=""; \
	  until echo "$$ip" | grep -qE '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$$'; do \
	    ip=$$(docker inspect -f '{{(index .NetworkSettings.Networks "$(K3D_NET)").IPAddress}}' $$node 2>/dev/null); \
	    i=$$((i+1)); [ $$i -ge 30 ] && { echo "ERROR: no IP for $$node (container not running?)"; exit 1; }; \
	    echo "$$ip" | grep -qE '^[0-9]+\.' || sleep 2; \
	  done; \
	  if ! kubectl get node $$node > /dev/null 2>&1; then echo "• $$node not registered yet, it will self-register"; continue; fi; \
	  old=$$(kubectl get node $$node -o jsonpath='{.status.addresses[?(@.type=="InternalIP")].address}'); \
	  if [ "$$old" = "$$ip" ]; then echo "✓ $$node $$ip"; continue; fi; \
	  echo "→ $$node: $$old -> $$ip"; \
	  kubectl annotate node $$node k3s.io/internal-ip=$$ip --overwrite > /dev/null && \
	  kubectl patch node $$node --subresource=status \
	    -p "{\"status\":{\"addresses\":[{\"type\":\"InternalIP\",\"address\":\"$$ip\"}]}}" > /dev/null || exit 1; \
	done
	kubectl wait --for=condition=ready node --all --timeout=180s

#### TRUST CA ####
trust-ca:
	docker exec lab-control-plane bash -c "chmod 644 /usr/local/share/ca-certificates/corporate.crt && update-ca-certificates"
	docker exec lab-worker bash -c "chmod 644 /usr/local/share/ca-certificates/corporate.crt && update-ca-certificates"
	docker exec lab-worker2 bash -c "chmod 644 /usr/local/share/ca-certificates/corporate.crt && update-ca-certificates"

trust-ca-k3d:
	for node in k3d-lab-server-0 k3d-lab-agent-0 k3d-lab-agent-1; do \
		docker exec $$node sh -c "cat /usr/local/share/ca-certificates/corporate.crt >> /etc/ssl/certs/ca-certificates.crt"; \
	done
	@echo "Waiting for API server..."
	@until kubectl cluster-info > /dev/null 2>&1; do sleep 2; done
	kubectl wait --for=condition=ready node --all --timeout=120s

trust-ca-podman:
	podman exec lab-control-plane bash -c "chmod 644 /usr/local/share/ca-certificates/corporate.crt && update-ca-certificates"
	podman exec lab-worker bash -c "chmod 644 /usr/local/share/ca-certificates/corporate.crt && update-ca-certificates"
	podman exec lab-worker2 bash -c "chmod 644 /usr/local/share/ca-certificates/corporate.crt && update-ca-certificates"

trust-ca-k3d-podman:
	for node in k3d-lab-server-0 k3d-lab-agent-0 k3d-lab-agent-1; do \
		podman exec $$node sh -c "cat /usr/local/share/ca-certificates/corporate.crt >> /etc/ssl/certs/ca-certificates.crt"; \
	done

# Install mkcerts
install-mkcert-ca:
	sudo mkdir -p /etc/docker/certs.d/gitea.localhost:8443
	sudo cp $$(mkcert -CAROOT)/rootCA.pem /etc/docker/certs.d/gitea.localhost:8443/ca.crt
	sudo cp $$(mkcert -CAROOT)/rootCA.pem /usr/local/share/ca-certificates/mkcert-ca.crt
	sudo update-ca-certificates


install-certs:
	mkcert -install
	mkdir -p sensitive/mkcert
	cd sensitive/mkcert && mkcert "*.localhost" "localhost" "127.0.0.1"
	kubectl create secret tls traefik-default-cert \
		--cert=sensitive/mkcert/_wildcard.localhost+2.pem \
		--key=sensitive/mkcert/_wildcard.localhost+2-key.pem \
		-n traefik \
		--dry-run=client -o yaml | kubectl apply -f -
	$(MAKE) install-mkcert-ca

#### LAB TLS (shared Istio gateway) ####
# A lab CA + one server cert with explicit SANs (no *.localhost wildcard: many clients reject a
# wildcard directly under a TLD). Everything lands in sensitive/tls (gitignored). The gateway serves
# it on its HTTPS listener: https://<name>.localhost:8443 (k3d maps 8443 -> 443).
# Add a name: TLS_HOSTS="terrapod.localhost foo.localhost" make lab-tls   (re-issues the server cert; the CA is kept)
TLS_DIR := sensitive/tls
TLS_HOSTS ?= terrapod.localhost argocd.localhost localhost

lab-tls: check-context
	@mkdir -p $(TLS_DIR)
	@[ -f $(TLS_DIR)/lab-ca.key ] || { \
	  printf '[req]\ndistinguished_name=dn\n[dn]\n[v3_ca]\nbasicConstraints=critical,CA:TRUE\nkeyUsage=critical,keyCertSign,cRLSign\nsubjectKeyIdentifier=hash\n' > $(TLS_DIR)/ca.cnf && \
	  openssl req -x509 -newkey rsa:2048 -nodes -sha256 -days 3650 -subj "/CN=labCluster local CA" \
	    -config $(TLS_DIR)/ca.cnf -extensions v3_ca -keyout $(TLS_DIR)/lab-ca.key -out $(TLS_DIR)/lab-ca.pem && \
	  echo "created CA $(TLS_DIR)/lab-ca.pem (trust it once: make lab-tls-trust)"; }
	@sans=$$(for h in $(TLS_HOSTS); do printf 'DNS:%s,' $$h; done)IP:127.0.0.1; \
	  printf "basicConstraints=CA:FALSE\nkeyUsage=critical,digitalSignature,keyEncipherment\nextendedKeyUsage=serverAuth\nsubjectAltName=$$sans\n" > $(TLS_DIR)/server.ext && \
	  openssl req -newkey rsa:2048 -nodes -sha256 -subj "/CN=$(firstword $(TLS_HOSTS))" \
	    -keyout $(TLS_DIR)/lab-gateway.key -out $(TLS_DIR)/lab-gateway.csr && \
	  openssl x509 -req -sha256 -days 397 -in $(TLS_DIR)/lab-gateway.csr -extfile $(TLS_DIR)/server.ext \
	    -CA $(TLS_DIR)/lab-ca.pem -CAkey $(TLS_DIR)/lab-ca.key -CAcreateserial -out $(TLS_DIR)/lab-gateway.pem
	kubectl -n istio-system create secret tls lab-gateway-tls \
	  --cert=$(TLS_DIR)/lab-gateway.pem --key=$(TLS_DIR)/lab-gateway.key --dry-run=client -o yaml | kubectl apply -f -
	kubectl apply -f config/istio/shared-gateway.yaml
	kubectl -n istio-system wait --for=condition=Programmed gateway/shared-gateway --timeout=120s

# Trust the lab CA in your login keychain (macOS prompts for your password). Needed by the
# terraform/tofu CLI on macOS, which only trusts the keychain (SSL_CERT_FILE is ignored there).
lab-tls-trust:
	security add-trusted-cert -r trustRoot -p ssl -k $$HOME/Library/Keychains/login.keychain-db $(TLS_DIR)/lab-ca.pem

#### NAMESPACES ####
create-namespaces:
	kubectl create namespace argo
	kubectl create namespace argocd
	kubectl create namespace argo-events
	kubectl create namespace monitoring
	kubectl create namespace traefik
	kubectl create namespace flux-system
	kubectl create namespace cluster-config

create-namespace-istio:
	kubectl create namespace istio-system

create-namespaces-argo:
	kubectl create namespace argocd

argocd-repo-ssh:
	kubectl create secret generic labcluster-repo \
		--from-literal=type=git \
		--from-literal=url=git@github.com:smarman85/labCluster.git \
		--from-literal=insecureIgnoreHostKey=true \
		--from-file=sshPrivateKey=$(HOME)/.ssh/id_ed25519_per \
		-n argocd \
		--dry-run=client -o yaml | kubectl apply -f -
	kubectl label secret labcluster-repo \
		argocd.argoproj.io/secret-type=repository \
		-n argocd \
		--overwrite
	kubectl create secret generic kindsamplecluster-repo \
		--from-literal=type=git \
		--from-literal=url=git@github.com:smarman85/kindSampleCluster.git \
		--from-literal=insecureIgnoreHostKey=true \
		--from-file=sshPrivateKey=$(HOME)/.ssh/id_ed25519_per \
		-n argocd \
		--dry-run=client -o yaml | kubectl apply -f -
	kubectl label secret kindsamplecluster-repo \
		argocd.argoproj.io/secret-type=repository \
		-n argocd \
		--overwrite

# bootstrap-argo = Argo CD + gateway-api CRDs + Traefik (the Traefik-based clusters).
# Istio clusters use bootstrap-argo-core only: Traefik would fight the Istio gateway for port 80.
bootstrap-argo: bootstrap-argo-core bootstrap-argo-traefik

bootstrap-argo-core: argocd-upgrade-3
	@echo "Waiting for ArgoCD to be ready..."
	kubectl wait --for=condition=available --timeout=300s \
		deployment/argocd-server \
		deployment/argocd-repo-server \
		-n argocd
	kubectl wait --for=condition=ready pod \
		-l app.kubernetes.io/name=argocd-application-controller \
		--timeout=300s \
		-n argocd

	@echo "Applying SSH repo credentials..."
		$(MAKE) argocd-repo-ssh

	@echo "Applying gateway-api Application..."
	kubectl apply -f ./experiments/gateway-api/gateway-api.yaml

	@echo "Waiting for gateway-api to sync..."
	kubectl wait --for=jsonpath='{.status.sync.status}'=Synced \
		application/gateway-api \
		--timeout=120s \
		-n argocd
	kubectl wait --for=jsonpath='{.status.health.status}'=Healthy \
		application/gateway-api \
		--timeout=120s \
		-n argocd

	@echo "Waiting for gateway-api CRDs to establish..."
	kubectl wait --for=condition=established --timeout=120s \
		crd/gateways.gateway.networking.k8s.io \
		crd/httproutes.gateway.networking.k8s.io \
		crd/referencegrants.gateway.networking.k8s.io

bootstrap-argo-traefik: bootstrap-argo-core
	@echo "Applying traefik Application..."
	kubectl apply -f ./experiments/traefik/traefik.yaml

	@echo "Waiting for traefik to sync..."
	kubectl wait --for=jsonpath='{.status.sync.status}'=Synced \
		application/traefik \
		--timeout=120s \
		-n argocd
	kubectl wait --for=jsonpath='{.status.health.status}'=Healthy \
		application/traefik \
		--timeout=120s \
		-n argocd

	@echo "Waiting for Traefik CRDs to establish..."
	kubectl wait --for=condition=established --timeout=120s \
		crd/ingressroutes.traefik.io \
		crd/ingressroutetcps.traefik.io \
		crd/middlewares.traefik.io

	@echo "Done — check ArgoCD UI for sync status"

#### FLUX ####
flux-up: create-namespace-flux install-flux install-flux-instance flux-ui

create-namespace-flux:
	kubectl create namespace flux-system

install-flux: upgrade-flux-55 upgrade-flux-instance-55
	#kubectl apply -f ./bootstrap/flux-operator/0.49.0/install.yaml -n flux-system

install-flux-instance: upgrade-flux-55
	kubectl apply -f ./bootstrap/flux-operator/0.49.0/flux-instance.yaml -n flux-system

install-flux-git-repo:
	kubectl apply -f ./infra/sources/github-helm-source.yaml -n flux-system

flux-down: check-context
	@echo "Current context: $$(kubectl config current-context)"
	@read -p "Delete flux? [y/N] " confirm && [ "$$confirm" = "y" ]
	kubectl delete -f ./bootstrap/flux-operator/flux-instance.yaml -n flux-system || true
	kubectl delete -f ./bootstrap/flux-operator/install.yaml -n flux-system || true
	kubectl delete namespace flux-system || true

flux-ui:
	kubectl apply -f ./infra/flux-ui/ingressroute.yaml

# Istio equivalent of flux-up: Flux Operator 0.55.0 + FluxInstance, UI at http://flux-web.localhost:8080/
# (flux-up's install-flux-instance re-applies the 0.49.0 instance after 0.55.0; this target doesn't.)
FLUX_OPERATOR_VERSION := 0.55.0
flux-up-istio:
	kubectl create namespace flux-system --dry-run=client -o yaml | kubectl apply -f -
	kubectl apply -f ./bootstrap/flux-operator/$(FLUX_OPERATOR_VERSION)/install.yaml -n flux-system
	kubectl wait --for=condition=established --timeout=120s crd/fluxinstances.fluxcd.controlplane.io
	kubectl -n flux-system rollout status deployment/release-name-flux-operator --timeout=180s
	kubectl apply -f ./bootstrap/flux-operator/$(FLUX_OPERATOR_VERSION)/flux-instance.yaml -n flux-system
	kubectl -n flux-system wait --for=condition=Ready fluxinstance/flux --timeout=600s
	kubectl apply -f config/istio/flux-web-httproute.yaml

# Flat rendered manifest for an app onboarded in clusters/lab/flux-system/apps-resourceset.yaml.
# No Namespace in the output: the ResourceSet creates it.
render-app:
	mkdir -p ./clusters/lab/apps/rendered-app
	helm template rendered-app ./charts/helm-deploy --namespace rendered-app --no-hooks \
		--set replicaCount=1 > ./clusters/lab/apps/rendered-app/manifest.yaml

upgrade-flux:
	kubectl apply -f ./bootstrap/flux-operator/0.50.0/install.yaml -n flux-system

upgrade-flux-instance:
	kubectl apply -f ./bootstrap/flux-operator/0.50.0/flux-instance.yaml -n flux-system

upgrade-flux-55:
	kubectl apply -f ./bootstrap/flux-operator/0.55.0/install.yaml -n flux-system

upgrade-flux-instance-55:
	kubectl apply -f ./bootstrap/flux-operator/0.55.0/flux-instance.yaml -n flux-system

upgrade-flux-bad:
	kubectl apply -f ./bootstrap/flux-operator/bad/install.yaml -n flux-system

upgrade-flux-instance-bad:
	kubectl apply -f ./bootstrap/flux-operator/bad/flux-instance.yaml -n flux-system

# Flux argo r-ollouts:
flux-rollouts:
	kubectl apply -f ./experiments/fluxcd/rollouts-bg/blue-green.yaml

flux-rollouts-ui:
	kubectl apply -f ./config/traefik-ingress-route/argo-rollouts.yaml

#### ARGOCD ####
argocd-core: argocd-core-defaults
	kubectl apply -f bootstrap/argo-core/core-install.yaml -n argocd --server-side

argocd-core-defaults:
	kubectl apply -f bootstrap/argocd/AppProject-default.yaml

argocd-2-10:
	kubectl apply -f ./bootstrap/argocd/install-2.10.yaml -n argocd

argocd-2-11:
	kubectl apply -f ./bootstrap/argocd/install-2.11.yaml -n argocd

argocd-patch-secret:
	kubectl patch secret argocd-secret -n argocd -p '{"stringData": {"admin.password": "$(ADMIN_PASSWORD)", "admin.passwordMtime": "$(DATE)"}}'

argocd-ui:
	kubectl wait --for=condition=available deployment/argocd-server -n argocd --timeout=60s
	open /Applications/Google\ Chrome.app/ "https://0.0.0.0:30080/applications"

argocd-exec:
	kubectl patch configmap argocd-cm -n argocd --type merge -p '{"data": {"exec.enabled": "true"}}'
	kubectl rollout restart deployment/argocd-repo-server -n argocd

# Argo CD 3.x. The install manifest is vendored under bootstrap/argocd/<version>/ and downloaded
# on first use (commit it so forks don't need to fetch it). 3.x CRDs are too large for client-side
# apply's last-applied annotation, so it must be server-side.
ARGOCD_VERSION ?= v3.6.4
ARGOCD_MANIFEST := bootstrap/argocd/$(ARGOCD_VERSION)/install.yaml

$(ARGOCD_MANIFEST):
	mkdir -p $(@D)
	curl -fsSL -o $@ https://raw.githubusercontent.com/argoproj/argo-cd/$(ARGOCD_VERSION)/manifests/install.yaml

argocd-3: check-context $(ARGOCD_MANIFEST)
	kubectl create namespace argocd --dry-run=client -o yaml | kubectl apply -f -
	kubectl apply -n argocd --server-side --force-conflicts -f $(ARGOCD_MANIFEST)
	kubectl wait --for=condition=established --timeout=120s \
		crd/applications.argoproj.io crd/appprojects.argoproj.io

argocd-upgrade-3: argocd-3 argocd-patch-secret
argocd-upgrade-2-10: argocd-2-10 argocd-patch-secret
argocd-upgrade-2-11: argocd-2-11 argocd-patch-secret

#### Traefik manual install ####
traefik-manual:
	kubectl apply --server-side -f $(GATEWAY_API_CRDS)
	# hack to get around race condition
	# TODO: apply crds first
	kubectl apply -f ./charts/rendered/traefik/manifest.yaml -n traefik || true
	kubectl wait --for=condition=established --timeout=60s \
		crd/ingressroutes.traefik.io \
		crd/ingressroutetcps.traefik.io \
		crd/middlewares.traefik.io
	kubectl apply -f ./charts/rendered/traefik/manifest.yaml -n traefik

traefik-template:
	helm template ./charts/traefik --include-crds --namespace traefik -f ./charts/overrides/traefik/values.yaml > ./charts/rendered/traefik/manifest.yaml

traefik-argocd: traefik-dashboard
	kubectl wait --for=condition=available --timeout=300s deployment/argocd-server -n argocd
	kubectl patch configmap argocd-cmd-params-cm -n argocd \
		--patch '{"data":{"server.insecure":"true"}}'
	kubectl rollout restart deployment argocd-server -n argocd
	kubectl rollout status deployment argocd-server -n argocd
	kubectl apply -f config/traefik-ingress-route/argocd.yaml
	# kubectl apply -f config/traefik-ingress-route/uptime-kuma.yaml

traefik-argo-workflows: argo-workflows
	kubectl apply -f config/traefik-ingress-route/argo-workflows.yaml -n argo

traefik-dashboard:
	kubectl apply -f config/traefik-ingress-route/traefik-dashboard.yaml

## FLAGGER
flagger:
	kubectl apply -f bootstrap/flagger/crd.yaml
	### The following forwards traffic to the default installed prometheus
	kubectl apply -f bootstrap/flagger/flagger.yaml -n kube-system
	kubectl wait --for=condition=available --timeout=60s deployment/flagger -n kube-system
	kubectl create namespace test
	kubectl apply -f experiments/flagger/podinfo-hpa.yaml -n test
	kubectl wait --for=condition=available --timeout=60s deployment/podinfo -n test
	kubectl apply -f experiments/flagger/tester.yaml -n test
	kubectl wait --for=condition=available --timeout=60s deployment/flagger-loadtester -n test
	kubectl apply -f experiments/flagger/podinfo-canary.yaml -n test
	kubectl apply -f experiments/flagger/metrics-template.yaml -n test
	kubectl apply -f experiments/flagger/ingress-route.yaml

flagger-test:
	# trigger a canary by updating the image
	kubectl -n test set image deployment/podinfo podinfod=stefanprodan/podinfo:6.0.0
	# watch the canary progress
	kubectl -n test get canary/podinfo -w

# run outside of coder
flagger-traffic:
	while true; do \
	  curl -s -H "Host: podinfo.localhost" http://localhost:8888/ > /dev/null; \
		sleep 0.1; \
	done

# run outside of coder
flagger-api-tail:
	 while true; do \
			curl -s -H "Host: podinfo.localhost" http://localhost:8888/ | jq .version; \
			sleep 0.5; \
	 done

flagger-test-fail:
	# trigger a canary then generate errors to test rollback
	kubectl -n test set image deployment/podinfo podinfod=stefanprodan/podinfo:6.1.0
	@echo "Waiting for canary to start..."
	kubectl wait --for=jsonpath='{.status.phase}'=Progressing canary/podinfo -n test --timeout=60s
	@echo "Generating 500 errors to trigger rollback..."
	kubectl -n test exec -it deploy/flagger-loadtester -- \
		hey -z 1m -c 5 -q 5 http://podinfo-canary.test:9898/status/500

flagger-test-imageupdateautomation:
	# trigger a canary then simulate ImageUpdateAutomation pushing mid-rollout
	kubectl -n test set image deployment/podinfo podinfod=stefanprodan/podinfo:6.2.0
	@echo "Waiting for canary to start progressing..."
	kubectl wait --for=jsonpath='{.status.phase}'=Progressing canary/podinfo -n test --timeout=60s
	@echo "Simulating ImageUpdateAutomation pushing a new image mid-rollout..."
	kubectl -n test set image deployment/podinfo podinfod=stefanprodan/podinfo:6.3.0
	@echo "Watch Flagger restart the analysis from 0..."
	kubectl -n test get canary/podinfo -w

flagger-status:
	kubectl -n test describe canary/podinfo

flagger-logs:
	kubectl -n kube-system logs deploy/flagger -f | jq .msg

flagger-clean:
	kubectl delete namespace test

chrome-tabs:
	/mnt/c/Program\ Files\ \(x86\)/Google/Chrome/Application/chrome.exe http://dashboard.localhost:8888
	/mnt/c/Program\ Files\ \(x86\)/Google/Chrome/Application/chrome.exe http://argocd.localhost:8888
	/mnt/c/Program\ Files\ \(x86\)/Google/Chrome/Application/chrome.exe http://prometheus.localhost:8888
	/mnt/c/Program\ Files\ \(x86\)/Google/Chrome/Application/chrome.exe http://podinfo.localhost:8888

chrome-tabs-mac:
	open /Applications/Google\ Chrome.app/ "http://dashboard.localhost:8080/"
	open /Applications/Google\ Chrome.app/ "http://argocd.localhost:8080/"

# run where traefik is port forwarded to:
hosts:
	grep -qF "argocd.localhost" /etc/hosts || echo "127.0.0.1 argocd.localhost" | sudo tee -a /etc/hosts
	grep -qF "dashboard.localhost" /etc/hosts || echo "127.0.0.1 dashboard.localhost" | sudo tee -a /etc/hosts
	grep -qF "uptime.localhost" /etc/hosts || echo "127.0.0.1 uptime.localhost" | sudo tee -a /etc/hosts
	grep -qF "podinfo.localhost" /etc/hosts || echo "127.0.0.1 podinfo.localhost" | sudo tee -a /etc/hosts
	grep -qF "argo-workflows.localhost" /etc/hosts || echo "127.0.0.1 argo-workflows.localhost" | sudo tee -a /etc/hosts

tunnel-stop:
	pkill -f "ssh -NfL 8080"

#### ARGO WORKFLOWS ####
argo-workflows:
	kubectl apply -f ./bootstrap/argo-workflows/install.yaml -n argo
	kubectl patch deployment argo-server --namespace argo --type='json' -p='[{"op": "replace", "path": "/spec/template/spec/containers/0/args", "value": [ "server", "--auth-mode=server", "--secure=false"]},{"op":"replace","path":"/spec/template/spec/containers/0/readinessProbe/httpGet/scheme","value":"HTTP"}]'

argo-workflows-app:
	kubectl apply -f ./experiments/argo-workflows/argo-workflows.yaml

	@echo "Waiting for argo-workflows to sync..."
	kubectl wait --for=jsonpath='{.status.sync.status}'=Synced \
		application/argo-workflows \
		--timeout=120s \
		-n argocd

	@echo "Waiting for argo namespace..."
	kubectl wait --for=jsonpath='{.status.phase}'=Active \
		namespace/argo \
		--timeout=60s

	@echo "Waiting for argo-server deployment..."
	kubectl wait --for=condition=available --timeout=120s \
		deployment/argo-server \
		-n argo

	kubectl patch deployment argo-server \
		--namespace argo \
		--type='json' \
		-p='[{"op": "replace", "path": "/spec/template/spec/containers/0/args", "value": ["server", "--auth-mode=server", "--secure=false"]},{"op": "replace", "path": "/spec/template/spec/containers/0/readinessProbe/httpGet/scheme", "value": "HTTP"}]'

argo-workflows-ui:
	kubectl wait --for=condition=available deployment/argo-server -n argo --timeout=60s
	open /Applications/Google\ Chrome.app/ "https://0.0.0.0:32746/workflows/undefined?&limit=50"

#### ARGO EVENTS ####
argo-events-app:
	kubectl apply -f ./experiments/argo-events-app/argo-events.yaml

argo-events:
	kubectl apply -f ./bootstrap/argo-events/install.yaml -n argo-events
	kubectl apply -n argo-events -f ./bootstrap/argo-events/native.yaml
	kubectl apply -n argo-events -f ./bootstrap/argo-events/sensor-rbac.yaml
	kubectl apply -n argo-events -f ./bootstrap/argo-events/workflow-rbac.yaml

argocd-notifications:
	kubectl apply -n argocd -f ./bootstrap/argocd/notifications.yaml
	kubectl apply -n argocd -f ./bootstrap/argocd/triggers.yaml

argo-extras: argo-workflows-app argo-events-app argo-rollouts-app 

kargo:
	@echo "Applying kargo Application..."
	kubectl apply -f ./experiments/kargo/manifest.yaml

	@echo "Waiting for kargo to sync..."
	kubectl wait --for=jsonpath='{.status.sync.status}'=Synced \
		application/kargo \
		--timeout=120s \
		-n argocd

	@echo "Waiting for kargo namespace..."
	kubectl wait --for=jsonpath='{.status.phase}'=Active \
		namespace/kargo \
		--timeout=60s

	@echo "Waiting for kargo to be healthy..."
	kubectl wait --for=jsonpath='{.status.health.status}'=Healthy \
		application/kargo \
		--timeout=120s \
		-n argocd

	@echo "Applying kargo IngressRoute..."
	kubectl apply -f experiments/kargo/ingressRoute.yaml

	@echo "Kargo ready ✓"

kargo-ingress:
	kubectl apply -f experiments/kargo/ingressRoute.yaml

#### INGRESS ####
ingress:
	kubectl apply -f ./bootstrap/ingress-nginx/deploy.yaml
	kubectl wait --namespace ingress-nginx \
	--for=condition=ready pod \
	--selector=app.kubernetes.io/component=controller \
	--timeout=90s

#### INFRA ####
metrics-server:
	kubectl apply -f ./infra/metrics-server/metrics-server.yaml

keda-install:
	kubectl apply -f ./infra/keda/keda.yaml

prometheus:
	kubectl apply -f ./infra/prometheus/prometheus.yaml
	kubectl wait --for=condition=available deployment/prometheus-server -n monitoring --timeout=60s
	kubectl port-forward -n monitoring svc/prometheus-server 9090:80 &

grafana:
	kubectl apply -f ./infra/grafana/grafana.yaml
	kubectl wait --for=condition=available deployment/grafana -n monitoring --timeout=60s
	kubectl port-forward -n monitoring svc/grafana 3000:80 &

sealed-secrets:
	kubectl apply -f ./infra/sealed-secrets/sealed-secrets.yaml
	kubectl apply -f ./infra/sealed-secrets/sealed-secrets-web.yaml

eso-install:
	kubectl apply -f ./infra/eso/eso.yaml

eso-demo:
	kubectl apply -f ./infra/eso/eso-app.yaml

csi-driver:
	kubectl apply -f ./infra/csi-driver/csi-driver.yaml

csi-driver-aws:
	kubectl apply -f ./infra/csi-driver/aws-addon.yaml

# Committed Applications point at the upstream repo; apply them pointed at YOUR fork instead
# (GIT_REPO_URL, from the origin remote; see onboarding.mk). Upstream itself is unaffected.
UPSTREAM_REPO_URL := https://github.com/smarman85/labCluster
TO_FORK = sed 's|$(UPSTREAM_REPO_URL)|$(GIT_REPO_URL)|g'

floci-start:
	kubectl -n argocd apply -f ./clusters/lab/argocd/floci.yaml


#### TERRAPOD (infra/terrapod/README.md) ####
TERRAPOD_HOST := terrapod.localhost:8443
TERRAPOD_PROVIDER_VERSION := 2.0.1
TERRAPOD_MIRROR := $(CURDIR)/sensitive/terraform-plugins
TERRAPOD_TOKEN_FILE := $(CURDIR)/sensitive/terrapod-token
TERRAPOD_TFVARS := $(CURDIR)/sensitive/terrapod.tfvars
TF_APPLY_FLAGS ?=

# Both Applications (datastores + chart), pointed at your fork. The chart's migrations PreSync hook
# retries until Postgres is up. UI/API: https://terrapod.localhost:8443 (admin / terrapod).
# The listener's join-token Secret is created here, once, rather than by the chart: rotating it
# (terrapod-listener-rejoin) must not be undone by Argo CD. Its first value is bootstrap.poolToken
# from values.yaml (the lab's committed, single-use join token).
TERRAPOD_JOIN_SECRET := terrapod-listener-join
TERRAPOD_BOOTSTRAP_JOIN_TOKEN := lab-join-token-not-for-real-use

terrapod-apply: check-context
	kubectl create namespace terrapod --dry-run=client -o yaml | kubectl apply -f -
	kubectl label namespace terrapod zarf.dev/agent=ignore --overwrite
	@kubectl -n terrapod get secret $(TERRAPOD_JOIN_SECRET) >/dev/null 2>&1 || \
	  kubectl -n terrapod create secret generic $(TERRAPOD_JOIN_SECRET) --from-literal=join_token=$(TERRAPOD_BOOTSTRAP_JOIN_TOKEN)
	$(TO_FORK) ./infra/terrapod/terrapod.yaml | kubectl apply -f -
	@echo "Argo CD syncs Terrapod from $(GIT_REPO_URL)"

# Recover a listener that can't renew or re-join ("Certificate expired", "Invalid or expired join
# token" in its logs; runs stuck queued): issue a fresh join token, store it, drop the stale
# identity, restart, and wait for the join.
terrapod-listener-rejoin: check-context
	@set -e; tok=$$(cd infra/terrapod/scripts && python3 new_join_token.py lab-pool 2); \
	kubectl -n terrapod create secret generic $(TERRAPOD_JOIN_SECRET) --from-literal=join_token="$$tok" \
	  --dry-run=client -o yaml | kubectl apply -f - >/dev/null; echo "join token: replaced"
	kubectl -n terrapod delete secret terrapod-listener-credentials --ignore-not-found
	kubectl -n terrapod rollout restart deploy/terrapod-listener
	kubectl -n terrapod rollout status deploy/terrapod-listener --timeout=180s
	@kubectl -n terrapod logs deploy/terrapod-listener --since=5m | grep -q '"Joined' && echo "listener: joined lab-pool" || \
	  { echo "listener: no join yet; check: kubectl -n terrapod logs deploy/terrapod-listener"; exit 1; }

# First install takes several minutes (image pulls, then the bootstrap hook).
terrapod-wait: check-context
	kubectl -n argocd wait --for=jsonpath='{.status.health.status}'=Healthy \
	  application/terrapod-datastores application/terrapod --timeout=20m

# The whole Terrapod side, from an empty lab to a configured Terrapod. Trusting the CA stays a
# separate, one-time step (macOS asks for your password): make lab-tls-trust.
terrapod-up: check-context
	$(MAKE) terrapod-apply
	$(MAKE) terrapod-wait
	@kubectl -n istio-system get secret lab-gateway-tls >/dev/null 2>&1 || $(MAKE) lab-tls
	@fp=$$(openssl x509 -noout -fingerprint -sha1 -in sensitive/tls/lab-ca.pem | cut -d= -f2 | tr -d :); \
	security find-certificate -a -Z -c "labCluster local CA" $$HOME/Library/Keychains/login.keychain-db 2>/dev/null | grep -q "SHA-1 hash: $$fp" || \
	  { echo "ERROR: this lab CA (sensitive/tls/lab-ca.pem) isn't in your keychain yet; run: make lab-tls-trust (then re-run make terrapod-up)"; exit 1; }
	$(MAKE) terrapod-config

# A lab API token for admin (30 days), kept in sensitive/terrapod-token: used by the provider
# (TERRAPOD_TOKEN), the cloud backend and the CLI demo, so no `terraform login` is needed.
# Re-mints when the file is missing or the token no longer works (e.g. after a lab rebuild).
terrapod-token: check-context
	@code=$$( [ -s "$(TERRAPOD_TOKEN_FILE)" ] && curl -s -o /dev/null -w '%{http_code}' --cacert sensitive/tls/lab-ca.pem \
	  -H "Authorization: Bearer $$(cat "$(TERRAPOD_TOKEN_FILE)")" https://$(TERRAPOD_HOST)/api/tfe/v2/account/details || echo none); \
	if [ "$$code" = "200" ]; then echo "token: sensitive/terrapod-token still valid"; else \
	  (umask 077; cd infra/terrapod/scripts && python3 mint_token.py 720 > "$(TERRAPOD_TOKEN_FILE)") && echo "token: minted sensitive/terrapod-token (30 days)"; fi

# Downloads the terrapod provider for this machine from the GitHub release and checks it against
# SHA256SUMS (and the GPG signature when gpg is installed). Why not the instance's own registry: in
# the lab its download links use the storage base_url (http://terrapod-api:8000), which runner Jobs
# need and your Mac can't resolve.
terrapod-provider-mirror:
	@set -e; v=$(TERRAPOD_PROVIDER_VERSION); \
	os=$$(uname -s | tr '[:upper:]' '[:lower:]'); arch=$$(uname -m | sed 's/x86_64/amd64/;s/aarch64/arm64/'); \
	zip=terraform-provider-terrapod_$${v}_$${os}_$${arch}.zip; dest="$(TERRAPOD_MIRROR)/$(TERRAPOD_HOST)/default/terrapod"; \
	if [ -f "$$dest/$$zip" ]; then echo "mirror: $$zip already present"; else \
	  base=https://github.com/mattrobinsonsre/terrapod/releases/download/v$$v; tmp=$$(mktemp -d); \
	  for f in $$zip terraform-provider-terrapod_$${v}_SHA256SUMS terraform-provider-terrapod_$${v}_SHA256SUMS.sig; do \
	    curl -fsSL -o "$$tmp/$$f" "$$base/$$f"; done; \
	  (cd "$$tmp" && grep " $$zip$$" terraform-provider-terrapod_$${v}_SHA256SUMS | shasum -a 256 -c -); \
	  if command -v gpg >/dev/null; then \
	    gpg -q --no-default-keyring --keyring "$$tmp/kr.gpg" --import infra/terrapod/config/terrapod-provider-signing-key.asc; \
	    gpg -q --no-default-keyring --keyring "$$tmp/kr.gpg" --verify "$$tmp/terraform-provider-terrapod_$${v}_SHA256SUMS.sig" "$$tmp/terraform-provider-terrapod_$${v}_SHA256SUMS"; \
	  else echo "WARNING: gpg not installed; checked SHA256 only (brew install gnupg to verify the signature)"; fi; \
	  mkdir -p "$$dest" && mv "$$tmp/$$zip" "$$dest/" && rm -rf "$$tmp"; echo "mirror: installed $$zip"; fi

# The Terraform CLI config everything Terrapod-related uses (gitignored): install the terrapod
# provider from the mirror, everything else from the public registry, and authenticate to Terrapod
# with the lab token. For your own shell: export TF_CLI_CONFIG_FILE=$(TERRAPOD_MIRROR)/terraform.rc
terrapod-cli-config: terrapod-provider-mirror terrapod-token
	@(umask 077; printf 'provider_installation {\n  filesystem_mirror {\n    path    = "%s"\n    include = ["%s/default/terrapod"]\n  }\n  direct {\n    exclude = ["%s/default/terrapod"]\n  }\n}\n\ncredentials "%s" {\n  token = "%s"\n}\n' \
	  "$(TERRAPOD_MIRROR)" "$(TERRAPOD_HOST)" "$(TERRAPOD_HOST)" "$(TERRAPOD_HOST)" "$$(cat "$(TERRAPOD_TOKEN_FILE)")" > "$(TERRAPOD_MIRROR)/terraform.rc")
	@echo "cli config: export TF_CLI_CONFIG_FILE=$(TERRAPOD_MIRROR)/terraform.rc"

# Terrapod's own objects (VCS connection, variable sets, workspaces, roles) from infra/terrapod/config.
# Per-person values come from sensitive/terrapod.tfvars (template: config/terraform.tfvars.example);
# the repo URL is your fork. TF_APPLY_FLAGS=-auto-approve to skip the prompt.
TERRAPOD_CONFIG_ENV = export TF_CLI_CONFIG_FILE="$(TERRAPOD_MIRROR)/terraform.rc" TERRAPOD_TOKEN="$$(cat "$(TERRAPOD_TOKEN_FILE)")"
TERRAPOD_CONFIG_VARS = -var 'repo_url=$(GIT_REPO_URL)' $(if $(wildcard $(TERRAPOD_TFVARS)),-var-file=$(TERRAPOD_TFVARS))

terrapod-config-plan: check-context terrapod-cli-config
	cd infra/terrapod/config && $(TERRAPOD_CONFIG_ENV) && terraform init -input=false && terraform plan $(TERRAPOD_CONFIG_VARS)

terrapod-config: check-context terrapod-cli-config
	cd infra/terrapod/config && $(TERRAPOD_CONFIG_ENV) && terraform init -input=false && terraform apply $(TERRAPOD_CONFIG_VARS) $(TF_APPLY_FLAGS)

ollama:
	kubectl apply -f ./infra/ollama/local-path.yaml
	kubectl patch storageclass local-path -p '{"metadata": {"annotations":{"storageclass.kubernetes.io/is-default-class":"true"}}}'
	kubectl apply -f ./infra/ollama/ollama.yaml

#### EXPERIMENTS ####
## Blue-Green Rollouts
argo-rollouts-app:
	kubectl apply -f ./experiments/argo-rollouts/argo-rollouts.yaml

rollout-infra:
	kubectl create ns argo-rollouts
	kubectl apply -f ./bootstrap/argo-rollouts/install.yaml

rollout-blue-green:
	kubectl apply -f ./experiments/blue-green/rollouts-blue-green.yaml

rollouts-watch:
	kubectl argo rollouts get rollout rollout-bluegreen -n blue-green --watch

rollout-deploy-yellow:
	kubectl argo rollouts set image rollout-bluegreen rollouts-demo=argoproj/rollouts-demo:yellow -n blue-green

rollout-deploy-green:
	kubectl argo rollouts set image rollout-bluegreen rollouts-demo=argoproj/rollouts-demo:green -n blue-green

rollout-deploy-blue:
	kubectl argo rollouts set image rollout-bluegreen rollouts-demo=argoproj/rollouts-demo:blue -n blue-green

rollout-svcs-active:
	kubectl port-forward svc/rollout-bluegreen-active -n blue-green 13001:80 &

rollout-svcs-preview:
	kubectl port-forward svc/rollout-bluegreen-preview -n blue-green 13002:80 &

rollouts-dashboard:
	kubectl argo rollouts dashboard -n blue-green
	open /Applications/Google\ Chrome.app/ "http://localhost:3100/rollouts"

rollout-promote:
	kubectl argo rollouts promote rollout-bluegreen -n blue-green

rollout-abort:
	kubectl argo rollouts abort rollout-bluegreen -n blue-green


## CI
ci:
	kubectl apply -f ./experiments/ci/ci.yaml
	kubectl wait -n ci --for=condition=ready pod -l eventsource-name=webhook-deps-es
	kubectl -n ci port-forward $(CI_POD) 12000:12000 &

ci-cache:
	kubectl apply -f ./experiments/ci/ci-cache.yaml
	kubectl wait -n ci-cache --for=condition=ready pod -l eventsource-name=workflow-cache-es
	kubectl -n ci-cache port-forward $(CI_POD_CACHE) 12000:12000 &

test-ci:
	curl -d '{"repo": "https://github.com/golang/example.git", "sha": "40afcb705d05179afce97d51b6677e46b5b48bf5", "filename": "/go/bin/hello"}' -H "Content-Type: application/json" -X POST http://localhost:12000/ci

## Webhooks
webhook-tf:
	kubectl apply -n argo-events -f ./config/webhook-cm.yaml
	kubectl apply -n argo-events -f ./experiments/webhooks/webhook-tf-install.yaml
	kubectl wait -n argo-events --for=condition=ready pod -l eventsource-name=webhook
	kubectl -n argo-events port-forward $(WEBHOOK_POD) 12000:12000 &

webhook-demo:
	curl -d '{"vControl":"bitbucket.org","repoOwner":"instadevelopers", "repo": "n1-iac","sha": "6051b943b22b04f7fe92b64e0c7694ea4832d0b1"}' -H "Content-Type: application/json" -X POST http://localhost:12000/tf

curl-runner:
	kubectl apply -f ./experiments/webhooks/curl-runner.yaml
	kubectl apply -f ./experiments/webhooks/curl-workflow.yaml
	kubectl port-forward svc/workflow-cache-es-eventsource-svc -n curl-workflow 12000:80 &

curl-runner-test:
	curl -X POST http://0.0.0.0:12000/api-call -H "Content-Type: application/json" -d '{"api_url": "localhost","pr_number": "testing-1234","payload": {"message": "hello_there","recipient": "you_there"}}'

## RabbitMQ
rabbitmq-ns:
	kubectl create namespace rabbitmq

rabbitmq:
	kubectl apply -f ./experiments/rabbitmq/rabbitmq.yaml
	kubectl wait --for=condition=available deployment/rmq -n rabbitmq --timeout=60s
	kubectl port-forward -n rabbitmq svc/rmq-svc 5672:5672 &

rabbitmq-ui:
	kubectl wait --for=condition=available deployment/rmq -n rabbitmq --timeout=60s
	kubectl port-forward -n rabbitmq svc/rmq-svc 15672:15672 &
	open /Applications/Google\ Chrome.app/ "http://0.0.0.0:15672"

rabbitmq-send:
	./demo/rabbitMQ/sender/sender

rabbitmq-receive:
	./demo/rabbitMQ/receiver/receiver

## Uptime
uptime-build:
	kubectl apply -f ./experiments/uptime/uptime-kuma.yaml
	kubectl apply -f ./experiments/uptime/uptimeApp.yaml
	kubectl apply -f ./experiments/uptime/statusReport.yaml

## Multi-sensor
multi-sensor:
	kubectl apply -n argo-events -f ./bootstrap/argo-events/workflow-rbac.yaml
	kubectl apply -f ./experiments/argo-events/multi-sensor.yaml

multi-sensor-portforward:
	kubectl wait -n argo-events --for=condition=ready pod -l eventsource-name=test-api-eventsource
	kubectl -n argo-events port-forward $(WEBHOOK_MULTI) 12000:12000 &
	kubectl -n argo-events port-forward $(WEBHOOK_MULTI) 13000:13000 &
	kubectl -n argo-events port-forward $(WEBHOOK_MULTI) 14000:14000 &

### GitHub Actions runners (ARC runner scale sets), with Flux or Argo CD
# Read experiments/arc-runners/README.md first. Push first: both tools deploy from github main.
#   make arc-scale-set-flux     Flux manages ARC          (experiments/arc-runners/flux)
#   make arc-scale-set-argocd   Argo CD manages ARC       (experiments/arc-runners/argocd)
#   make remove-arc-scale-set   removes it, whichever tool runs it (runner set first, then controller)
# One tool per cluster for ARC: both managing the same objects would fight over them.
#
#   ARC_GITHUB_CONFIG_URL  repo the runners register on. Required, no default: use a PRIVATE repo, since on a
#                          public one anyone can open a fork PR whose workflow runs on your machine.
#                          Set it in config.local.mk (gitignored), e.g.
#                            ARC_GITHUB_CONFIG_URL := https://github.com/<you>/<private-repo>
#   ARC_RUNNER_SET_NAME    what workflows put in runs-on
#   ARC_RUNNER_NODE        the node dedicated to CI jobs (labelled workload=ci, tainted ci=true:NoSchedule)
ARC_RUNNER_SET_NAME ?= labcluster-k3d
ARC_RUNNER_NODE ?= k3d-lab-agent-1
ARC_DIR := experiments/arc-runners

arc-scale-set-check:
	@[ -n "$(ARC_GITHUB_CONFIG_URL)" ] || { echo "ERROR: set ARC_GITHUB_CONFIG_URL (a private repo) in config.local.mk"; exit 1; }
	@case "$(ARC_GITHUB_CONFIG_URL)" in *smarman85/labCluster*) \
	  echo "ERROR: labCluster is public; register runners on a private repo (see $(ARC_DIR)/README.md)"; exit 1;; esac

# Flux only: values Flux substitutes into $(ARC_DIR)/flux/runner-set (postBuild).
arc-scale-set-config: check-context arc-scale-set-check
	kubectl -n flux-system create configmap arc-scale-set-config \
	  --from-literal=ARC_GITHUB_CONFIG_URL=$(ARC_GITHUB_CONFIG_URL) \
	  --from-literal=ARC_RUNNER_SET_NAME=$(ARC_RUNNER_SET_NAME) \
	  --dry-run=client -o yaml | kubectl apply -f -

# Dedicates one node to CI jobs. NoSchedule keeps new pods off it; pods already there stay until they
# are rescheduled. Listed below so you can move them (careful with local-path PVCs: those pods can't move).
arc-runner-node: check-context
	kubectl label node $(ARC_RUNNER_NODE) workload=ci --overwrite
	kubectl taint node $(ARC_RUNNER_NODE) ci=true:NoSchedule --overwrite
	@echo "Non-CI pods still on $(ARC_RUNNER_NODE):"
	@kubectl get pods -A --field-selector spec.nodeName=$(ARC_RUNNER_NODE) --no-headers 2>/dev/null | \
	  grep -v -E '^(arc-runners|kube-system) ' | awk '{print "  " $$1 "/" $$2}' || true

# Creates arc-runners with its Pod Security labels first, then the token secret in it.
# The PAT must have access to ARC_GITHUB_CONFIG_URL. Classic PAT: repo scope. Fine-grained: Administration
# read/write on that repo. Delete arc-runners/arc-github-secret to replace it.
# Token source, in order: the secret already on the cluster; ARC_TOKEN_FILE (a Secret manifest with
# github_token in stringData or data; sensitive/ is gitignored); otherwise a hidden prompt.
ARC_TOKEN_FILE ?= sensitive/arc-runner.yaml
set-arc-scale-set-secret: check-context
	kubectl apply -f $(ARC_DIR)/shared/namespace.yaml
	@if kubectl -n arc-runners get secret arc-github-secret >/dev/null 2>&1; then \
	  echo "arc-runners/arc-github-secret exists (delete it to replace the token)"; \
	elif [ -f "$(ARC_TOKEN_FILE)" ]; then \
	  command -v yq >/dev/null || { echo "ERROR: yq is needed to read $(ARC_TOKEN_FILE)"; exit 1; }; \
	  yq -r '.stringData.github_token // (.data.github_token | select(. != null) | @base64d) // ""' "$(ARC_TOKEN_FILE)" | tr -d '\n' | \
	    kubectl -n arc-runners create secret generic arc-github-secret --from-file=github_token=/dev/stdin && \
	  echo "token read from $(ARC_TOKEN_FILE)"; \
	  [ -n "$$(kubectl -n arc-runners get secret arc-github-secret -o jsonpath='{.data.github_token}')" ] || { \
	    echo "ERROR: no github_token in $(ARC_TOKEN_FILE)"; kubectl -n arc-runners delete secret arc-github-secret; exit 1; }; \
	else \
	  read -s -p "GitHub PAT for $(ARC_GITHUB_CONFIG_URL): " PAT && echo && \
	  kubectl -n arc-runners create secret generic arc-github-secret --from-literal=github_token="$$PAT"; \
	fi

arc-scale-set-flux: check-context arc-scale-set-check
	@if kubectl -n argocd get application arc-controller >/dev/null 2>&1; then \
	  echo "ERROR: Argo CD already manages ARC here. Run make remove-arc-scale-set first."; exit 1; fi
	$(MAKE) arc-scale-set-config arc-runner-node set-arc-scale-set-secret
	kubectl apply -f $(ARC_DIR)/flux/arc-scale-sets.yaml

arc-scale-set-argocd: check-context arc-scale-set-check
	@if kubectl -n flux-system get kustomization arc-controller >/dev/null 2>&1; then \
	  echo "ERROR: Flux already manages ARC here. Run make remove-arc-scale-set first."; exit 1; fi
	$(MAKE) arc-runner-node set-arc-scale-set-secret
	@for f in $(ARC_DIR)/argocd/*.yaml; do \
	  sed -e 's|__ARC_GITHUB_CONFIG_URL__|$(ARC_GITHUB_CONFIG_URL)|g' -e 's|__ARC_RUNNER_SET_NAME__|$(ARC_RUNNER_SET_NAME)|g' $$f | \
	  kubectl apply -f - || exit 1; done

# Order matters: the runner set's finalizers are cleared by the controller, so remove the runner set first
# and wait for it. Removing both at once can leave arc-runners stuck in Terminating.
remove-arc-scale-set: check-context
	-kubectl -n flux-system delete kustomization arc-runner-set --ignore-not-found 2>/dev/null
	-kubectl -n argocd delete application arc-runner-set --ignore-not-found 2>/dev/null
	@echo "Waiting for the runner set to be cleaned up..."
	-@kubectl wait --for=delete autoscalingrunnersets --all -n arc-runners --timeout=180s 2>/dev/null
	-kubectl -n flux-system delete kustomization arc-controller --ignore-not-found 2>/dev/null
	-kubectl -n argocd delete application arc-controller --ignore-not-found 2>/dev/null
	-kubectl -n argocd delete secret arc-charts --ignore-not-found 2>/dev/null
	@echo "Node $(ARC_RUNNER_NODE) keeps its CI taint; to undo: kubectl taint node $(ARC_RUNNER_NODE) ci-"

# GITEA
gitea:
	kubectl apply -f experiments/gitea/gitea.yaml

gitea-runner:
	kubectl apply -f experiments/gitea/cm.yaml
	kubectl apply -f experiments/gitea/runner.yaml

gitea-registry-secret:
	kubectl create secret docker-registry gitea-registry \
		--docker-server=gitea-http.gitea.svc.cluster.local:3000 \
		--docker-username=gitea-admin \
		--docker-password=admin1234 \
		-n default

gitea-dump:
	kubectl exec -it -n gitea \
		$$(kubectl get pod -n gitea -l app.kubernetes.io/name=gitea -o name | head -1) \
		-- gitea dump -c /data/gitea/conf/app.ini --type tar.gz -f /tmp/gitea-backup.tar.gz

gitea-cp-config:
	mkdir -p sensitive/gitea
	kubectl cp gitea/$$(kubectl get pod -n gitea \
		-l app.kubernetes.io/name=gitea \
		-o name | head -1 | cut -d/ -f2):/tmp/gitea-backup.tar.gz \
		./sensitive/gitea/gitea-backup.tar.gz

gitea-backup: gitea-dump gitea-cp-config

gitea-restore:
	@echo "Copying backup to Gitea pod..."
	kubectl cp ./sensitive/gitea/gitea-backup.tar.gz \
		gitea/$$(kubectl get pod -n gitea \
		-l app.kubernetes.io/name=gitea \
		-o name | head -1 | cut -d/ -f2):/tmp/gitea-backup.tar.gz

	@echo "Extracting backup..."
	kubectl exec -n gitea \
		$$(kubectl get pod -n gitea -l app.kubernetes.io/name=gitea -o name | head -1) -- \
		sh -c "mkdir -p /tmp/gitea-restore && tar -xzf /tmp/gitea-backup.tar.gz -C /tmp/gitea-restore"

	@echo "Copying SQL to PostgreSQL pod..."
	kubectl cp gitea/$$(kubectl get pod -n gitea \
		-l app.kubernetes.io/name=gitea \
		-o name | head -1 | cut -d/ -f2):/tmp/gitea-restore/gitea-db.sql \
		/tmp/gitea-db.sql
	kubectl cp /tmp/gitea-db.sql \
		gitea/$$(kubectl get pod -n gitea \
		-l app.kubernetes.io/name=postgresql-ha \
		-o name | head -1 | cut -d/ -f2):/tmp/gitea-db.sql

	@echo "Restoring database..."
	kubectl exec -it -n gitea \
		$$(kubectl get pod -n gitea -l app.kubernetes.io/name=postgresql-ha -o name | head -1) -- \
		psql -h gitea-postgresql-ha-pgpool.gitea.svc -U gitea -d gitea -f /tmp/gitea-db.sql

	@echo "Restoring repos..."
	kubectl exec -n gitea \
		$$(kubectl get pod -n gitea -l app.kubernetes.io/name=gitea -o name | head -1) -- \
		sh -c "mkdir -p /data/git/gitea-repositories && \
			cp -r /tmp/gitea-restore/repos/* /data/git/gitea-repositories/ 2>/dev/null || true"

	@echo "Restoring data..."
	kubectl exec -n gitea \
		$$(kubectl get pod -n gitea -l app.kubernetes.io/name=gitea -o name | head -1) -- \
		sh -c "cp -r /tmp/gitea-restore/data/* /data/ 2>/dev/null || true"

	@echo "Restarting Gitea..."
	kubectl rollout restart deployment gitea -n gitea
	kubectl wait --for=condition=available --timeout=120s \
		deployment/gitea -n gitea

	@echo "Gitea restore complete ✓"

istio-install: istio-crd k3d-istio-base k3d-istiod istio-shared-gateway

# Gateway API CRDs must exist before istiod starts so it watches them.
# Vendored copy; the argocd gateway-api Application syncs the same path, so keep them in lockstep.
# v1.5+ bundles ship the safe-upgrades ValidatingAdmissionPolicy, which blocks installing older CRDs.
GATEWAY_API_CRDS := ./infra/gateway-api/1-7-0/experimental-install.yaml
istio-crd:
	kubectl get crd gateways.gateway.networking.k8s.io >/dev/null 2>&1 || \
	  kubectl apply --server-side -f $(GATEWAY_API_CRDS)

k3d-istio-base:
	helm install istio-base istio/base -n istio-system --wait

k3d-istiod:
	helm install istiod istio/istiod -n istio-system --wait

# Shared Gateway API gateway; istio auto-provisions the gateway deployment/service. Goes through
# lab-tls: the HTTPS listener needs its cert Secret first, or the whole Gateway stays Programmed=False.
istio-shared-gateway:
	$(MAKE) lab-tls

istio-bookinfo:
	kubectl create namespace bookinfo --dry-run=client -o yaml | kubectl apply -f -
	kubectl apply -f apps/istio-bookstore/bookinfo.yaml -n bookinfo
	kubectl apply -f apps/istio-bookstore/bookinfo-versions.yaml -n bookinfo
	kubectl apply -f apps/istio-bookstore/bookinfo-gateway.yaml -n bookinfo

# Argo CD UI through the shared gateway at http://argocd.localhost:8080/
istio-argocd:
	kubectl wait --for=condition=available --timeout=300s deployment/argocd-server -n argocd
	kubectl patch configmap argocd-cmd-params-cm -n argocd \
		--patch '{"data":{"server.insecure":"true"}}'
	kubectl rollout restart deployment argocd-server -n argocd
	kubectl rollout status deployment argocd-server -n argocd
	kubectl apply -f config/istio/argocd-httproute.yaml
	kubectl -n argocd wait --for=jsonpath='{.status.parents[0].conditions[?(@.type=="Accepted")].status}'=True httproute/argocd --timeout=60s

# Istio equivalents of the traefik-ingress-route/ routes, all on http://<host>.localhost:8080/
istio-argo-workflows: argo-workflows
	kubectl apply -f config/istio/argo-workflows-httproute.yaml

istio-rollouts-ui:
	kubectl apply -f config/istio/argo-rollouts-httproute.yaml

istio-gitea:
	kubectl apply -f config/istio/gitea-httproute.yaml

istio-uptime-kuma:
	kubectl apply -f config/istio/uptime-kuma-httproute.yaml

#### INIT TARGETS ####
init: build-cluster create-namespaces argocd-2-10 argocd-patch-secret argo-workflows argo-events
init-basic: build-cluster create-namespaces argocd-2-10 argocd-patch-secret
init-self-signed-docker: build-cluster-self-signed trust-ca create-namespaces argocd-2-10 argocd-patch-secret argo-workflows argo-events
init-self-signed-podman: build-cluster-self-signed trust-ca-podman create-namespaces argocd-2-10 argocd-patch-secret argo-workflows argo-events
init-self-signed-k3d-podman: build-k3d-self-signed create-namespaces traefik-manual trust-ca-k3d-podman
init-self-signed-k3d-docker: build-k3d-self-signed create-namespaces traefik-manual trust-ca-k3d
init-self-signed-k3d-argo: build-k3d-self-signed create-namespaces-argo trust-ca-k3d bootstrap-argo argocd-repo-ssh traefik-argocd
init-k3d-podman: build-k3d # trust-ca-k3d-podman
init-k3d-docker: build-k3d # trust-ca-k3d
init-k3d-argocd: build-k3d create-namespaces traefik-manual bootstrap-argo argocd-repo-ssh traefik-argocd
init-flux: build-k3d trust-ca-k3d flux-up
init-k3d-istio: build-k3d-no-traefik create-namespaces create-namespace-istio istio-install
init-k3d-istio-argocd: init-k3d-istio bootstrap-argo-core istio-argocd
init-k3d-istio-flux: init-k3d-istio flux-up-istio

#### OBSERVABILITY (infra/observability/README.md) ####
# Same manifests either way: pick observability-argocd or observability-flux, not both.
observability-secrets: check-context
	kubectl apply -f ./infra/observability/manifests/namespace.yaml
	./infra/observability/secrets.sh

observability-argocd: observability-secrets
	@if kubectl -n flux-system get kustomization observability >/dev/null 2>&1; then echo "ERROR: Flux already manages this"; exit 1; fi
	$(TO_FORK) ./infra/observability/argocd.yaml | kubectl apply -f -

observability-flux: observability-secrets
	@if kubectl -n argocd get application observability >/dev/null 2>&1; then echo "ERROR: Argo CD already manages this"; exit 1; fi
	kubectl apply -f ./infra/observability/flux.yaml

# Optional: request traces from the Istio gateway. Upgrades istiod in place, same version.
ISTIO_VERSION ?= 1.32.2
observability-istio: check-context
	helm upgrade istiod istio/istiod -n istio-system --version $(ISTIO_VERSION) --reuse-values \
	  -f ./infra/observability/istio-values.yaml --wait

# Stops otel-tail for 7 minutes and checks that no logs were lost. Takes about 10 minutes.
observability-outage-test: check-context
	./infra/observability/outage-test.sh

# Same, but also restarts an agent mid-outage and starts a new pod while it's gone.
observability-agent-restart-test: check-context
	./infra/observability/outage-test.sh --restart-agent

# Compares the error rate from metrics with the one from sampled traces. Takes about 2 minutes.
observability-sampling-test: check-context
	./infra/observability/sampling-test.sh

observability-password: check-context
	@kubectl get secret observability-passwords -n observability -o jsonpath='{.data.grafana-admin}' | base64 -d; echo

#### HARBOR ####
harbor-apply: check-context
	kubectl create namespace harbor --dry-run=client -o yaml | kubectl apply -f -
	kubectl label namespace harbor zarf.dev/agent=ignore --overwrite
	./infra/harbor/secrets.sh
	$(TO_FORK) ./infra/harbor/harbor.yaml | kubectl apply -f -
	@echo "Argo CD syncs Harbor from $(GIT_REPO_URL). UI: http://harbor.localhost:8080"

harbor-password: check-context
	@kubectl get secret harbor-secrets -n harbor -o jsonpath='{.data.HARBOR_ADMIN_PASSWORD}' | base64 -d; echo

#### AIRGAP TEST ####
# A second cluster with no internet access, built only from airgap/bundle/. Runs alongside k3d-lab.
airgap-bundle:
	./airgap/bundle.sh

# `make airgap-up ISTIO=1` adds Istio: UIs on http://<argocd|zot|sample-app>.localhost:9080
airgap-up:
	./airgap/up.sh

airgap-down:
	./airgap/down.sh

# Onboarding path for new team members (see ONBOARDING.md)
include onboarding.mk
