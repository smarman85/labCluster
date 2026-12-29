export KUBE_CONTEXT ?= k3d-lab
ARCH    ?= arm64
VERSION := $(shell awk '/^  version:/{print $$2; exit}' zarf.yaml)
PACKAGE := build/zarf-package-podinfo-demo-$(ARCH)-$(VERSION).tar.zst
KUBECTL := kubectl --context $(KUBE_CONTEXT)

.PHONY: help lint images package deploy verify open remove init destroy
help:    ## List targets
	@grep -E '^[a-z]+: .*##' $(MAKEFILE_LIST) | sed 's/:.*##/\t/'
lint:    ## Validate zarf.yaml
	zarf dev lint . -a $(ARCH)
images:  ## Show the images the chart needs
	zarf dev find-images . -a $(ARCH)
package: ## Build the package (needs internet)
	mkdir -p build
	zarf package create . -a $(ARCH) -o build --confirm
deploy:  ## Deploy the built package to the lab
	scripts/lab-zarf package deploy $(PACKAGE) --confirm
verify:  ## Check rollout and that images come from the Zarf registry
	$(KUBECTL) -n zarf-demo rollout status deploy/podinfo --timeout=120s
	@images="$$($(KUBECTL) -n zarf-demo get pods -l app.kubernetes.io/name=podinfo -o jsonpath='{range .items[*].spec.containers[*]}{.image}{"\n"}{end}')"; \
	echo "$$images"; test -n "$$images"; \
	if echo "$$images" | grep -qv '^127\.0\.0\.1:31999/'; then echo "FAIL: image not from Zarf registry"; exit 1; fi; \
	echo "OK: all images come from the Zarf registry"
open:    ## Port-forward podinfo to http://localhost:9898
	$(KUBECTL) -n zarf-demo port-forward svc/podinfo 9898:9898
remove:  ## Remove the demo from the lab (leaves Zarf installed)
	scripts/lab-zarf package remove podinfo-demo --confirm
init:    ## Install Zarf in the lab
	scripts/lab-zarf init --components=git-server --confirm
destroy: ## Remove Zarf itself from the lab, with its registry and Gitea data
	@read -p "Permanently delete Zarf, its registry and its Gitea from $(KUBE_CONTEXT)? [y/N] " confirm && [ "$$confirm" = "y" ]
	scripts/lab-zarf destroy --confirm
	$(KUBECTL) delete namespace zarf-demo zarf-oops --ignore-not-found
	@if $(KUBECTL) get mutatingwebhookconfiguration zarf >/dev/null 2>&1; then echo "FAIL: Zarf's webhook is still installed"; exit 1; fi; \
	echo "OK: Zarf is gone. make init brings it back, empty."
