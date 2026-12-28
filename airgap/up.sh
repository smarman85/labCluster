#!/usr/bin/env bash
# "SCIF" side: build a cluster with no internet access, using only airgap/bundle/.
# Remove it with airgap/down.sh. ISTIO=1 adds Istio and a gateway on port 9080.
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG=config/k3d-cluster-airgap.yaml
NAME=$(yq .metadata.name "$CONFIG")
K3S=$(yq .image "$CONFIG")
REGISTRY=127.0.0.1:30500
BUNDLE=$PWD/airgap/bundle
STATE=$PWD/airgap/.state
ISTIO=${ISTIO:-}
export KUBECONFIG=$STATE/kubeconfig

echo "==> Checking prerequisites"
(cd "$BUNDLE" && shasum -a 256 --quiet -c SHA256SUMS)
# Two k3s clusters need more than the default 128; k3s fails with "too many open files".
instances=$(docker run --rm --entrypoint cat "$K3S" /proc/sys/fs/inotify/max_user_instances)
if [ "$instances" -lt 512 ]; then
  echo "ERROR: inotify limit is $instances. Run: colima ssh -- sudo sysctl -w fs.inotify.max_user_instances=512" >&2
  exit 1
fi

echo "==> Creating the cluster"
mkdir -p "$STATE" && chmod 700 "$STATE"
# No masquerading: nodes keep a default route (k3s needs one) and published ports still work, but
# replies from the internet can't get back.
docker network create "$NAME" --subnet 172.30.97.0/24 \
  -o com.docker.network.bridge.enable_ip_masquerade=false >/dev/null
k3d cluster create --config "$CONFIG"
(umask 077 && k3d kubeconfig get "$NAME" > "$KUBECONFIG")

echo "==> Checking the node has no internet access"
PROBE=http://detectportal.firefox.com/success.txt
docker run --rm --entrypoint wget "$K3S" -q -T 5 -O /dev/null "$PROBE" ||
  { echo "ERROR: the check itself failed: a normal container can't reach $PROBE either" >&2; exit 1; }
if docker exec "k3d-$NAME-server-0" wget -q -T 5 -O /dev/null "$PROBE"; then
  echo "ERROR: the node can reach the internet; this isn't an airgap test" >&2
  exit 1
fi

echo "==> Zot, from the preloaded image"
PASSWORD=$(openssl rand -hex 16)
(umask 077 && printf '%s' "$PASSWORD" > "$STATE/zot-password")
kubectl create namespace zot
printf '%s' "$PASSWORD" | htpasswd -niB admin |
  kubectl create secret generic zot-htpasswd -n zot --from-file=htpasswd=/dev/stdin
kubectl apply -f "$BUNDLE/manifests/zot.yaml"
kubectl rollout status statefulset/zot -n zot --timeout=180s

echo "==> Pushing the bundle to Zot"
AUTH=$STATE/oras.json
printf '%s' "$PASSWORD" |
  oras login --plain-http --registry-config "$AUTH" -u admin --password-stdin "$REGISTRY"
for index in $(cd "$BUNDLE/images" && find . -name index.json | sed 's#^\./##'); do
  repo=${index%/index.json}
  for tag in $(oras repo tags --oci-layout "$BUNDLE/images/$repo"); do
    oras cp --from-oci-layout "$BUNDLE/images/$repo:$tag" \
      --to-plain-http --to-registry-config "$AUTH" "$REGISTRY/$repo:$tag"
  done
done
for version in 1.0.0 1.1.0; do
  (cd "$BUNDLE/manifests" && oras push --plain-http --registry-config "$AUTH" \
    "$REGISTRY/manifests/sample-app:$version" "sample-app-$version.tgz:application/vnd.oci.image.layer.v1.tar+gzip")
done

if [ -n "$ISTIO" ]; then
  echo "==> Istio, from Zot"
  # Gateway API first: istiod only watches CRDs that exist when it starts.
  kubectl apply --server-side -f "$BUNDLE/manifests/gateway-api.yaml"
  kubectl wait --for=condition=Established crd/gateways.gateway.networking.k8s.io crd/httproutes.gateway.networking.k8s.io --timeout=60s
  kubectl create namespace istio-system
  kubectl apply --server-side -f "$BUNDLE/manifests/istio.yaml"
  kubectl rollout status deployment/istiod -n istio-system --timeout=180s
  kubectl apply -f airgap/gateway.yaml
  kubectl wait --for=condition=Programmed gateway/shared-gateway -n istio-system --timeout=180s
  kubectl apply -f "$BUNDLE/manifests/zot-route.yaml"
fi

echo "==> Argo CD, from Zot"
kubectl create namespace argocd
kubectl apply --server-side -n argocd -f "$BUNDLE/manifests/argocd.yaml"
if [ -n "$ISTIO" ]; then
  # The gateway is plain HTTP; otherwise Argo CD redirects every request to HTTPS.
  kubectl patch configmap argocd-cmd-params-cm -n argocd --type merge -p '{"data":{"server.insecure":"true"}}'
  kubectl rollout restart deployment/argocd-server -n argocd
  kubectl apply -f "$BUNDLE/manifests/argocd-route.yaml"
fi
kubectl wait --for=condition=Available deployment --all -n argocd --timeout=300s
kubectl rollout status statefulset/argocd-application-controller -n argocd --timeout=300s

echo "==> sample-app, by Argo CD, with its manifest and image from Zot"
VERSION=1.0.0
[ -z "$ISTIO" ] || VERSION=1.1.0
sed "s/targetRevision: .*/targetRevision: $VERSION/" airgap/sample-app.yaml | kubectl apply -f -
kubectl wait application/sample-app -n argocd --for=jsonpath='{.status.sync.status}'=Synced --timeout=180s
kubectl wait application/sample-app -n argocd --for=jsonpath='{.status.health.status}'=Healthy --timeout=180s

echo "==> Done. Running images:"
kubectl get pods -A -o jsonpath='{range .items[*]}{range .spec.containers[*]}{.image}{"\n"}{end}{end}' | sort | uniq -c
if [ -n "$ISTIO" ]; then
  echo "UIs: http://argocd.localhost:9080  http://zot.localhost:9080  http://sample-app.localhost:9080"
fi
echo "export KUBECONFIG=$KUBECONFIG"
