#!/usr/bin/env bash
# Connected side: download every image and render every manifest into airgap/bundle/.
set -euo pipefail
cd "$(dirname "$0")/.."

PLATFORM=${PLATFORM:-linux/arm64}
REGISTRY=127.0.0.1:30500
OUT=airgap/bundle
ZOT=charts/rendered/zot/manifest.yaml
ARGOCD=bootstrap/argocd/v3.6.4/install.yaml
APP=charts/rendered/sample-app/manifest.yaml
ISTIO_VERSION=1.32.2
ISTIO_CHARTS=https://blob.istio.io/istio-release/charts

rm -rf "$OUT"
mkdir -p "$OUT/images" "$OUT/manifests" "$OUT/sample-app"

echo "==> Rendering manifests"
# HTTPRoutes are split out: they only work with ISTIO=1. The Zot image is preloaded by tag, so drop
# the digest.
yq 'select(.kind != "HTTPRoute")' "$ZOT" | sed -E 's/(image: .*)@sha256:[0-9a-f]+/\1/' > "$OUT/manifests/zot.yaml"
sed -E "s#(image: )(quay\.io|ghcr\.io|public\.ecr\.aws)/#\1$REGISTRY/#" "$ARGOCD" > "$OUT/manifests/argocd.yaml"
yq 'select(.kind == "HTTPRoute")' "$ZOT" > "$OUT/manifests/zot-route.yaml"
cp config/istio/argocd-httproute.yaml "$OUT/manifests/argocd-route.yaml"
cp infra/gateway-api/1-7-0/experimental-install.yaml "$OUT/manifests/gateway-api.yaml"

# sample-app 1.0.0 has no HTTPRoute; 1.1.0 does.
mkdir "$OUT/sample-app/1.0.0" "$OUT/sample-app/1.1.0"
# k3d-lab pulls podinfo from its Harbor; the airgapped cluster pulls it from Zot.
sed "s#image: localhost:8080/library/podinfo:#image: $REGISTRY/stefanprodan/podinfo:#" "$APP" > "$OUT/sample-app/1.1.0/manifest.yaml"
APP=$OUT/sample-app/1.1.0/manifest.yaml
yq 'select(.kind != "HTTPRoute")' "$APP" > "$OUT/sample-app/1.0.0/manifest.yaml"
for version in 1.0.0 1.1.0; do
  COPYFILE_DISABLE=1 tar -czf "$OUT/manifests/sample-app-$version.tgz" -C "$OUT/sample-app/$version" manifest.yaml
done

# The hub setting also covers the gateway proxy, which istiod creates at runtime.
{
  helm template istio-base base --repo "$ISTIO_CHARTS" --version "$ISTIO_VERSION" -n istio-system --include-crds
  helm template istiod istiod --repo "$ISTIO_CHARTS" --version "$ISTIO_VERSION" -n istio-system \
    --set global.hub="$REGISTRY/istio"
} > "$OUT/manifests/istio.yaml"

images() { grep -hE '^[[:space:]]*(- )?image: ' "$@" | sed -E 's/.*image: *//; s/"//g' | sort -u; }

if images "$OUT/manifests/argocd.yaml" "$APP" | grep -v "^$REGISTRY/"; then
  echo "ERROR: the images above don't point at $REGISTRY" >&2
  exit 1
fi

# Istio is checked separately: its injection templates hold placeholders, and an unused busybox.
if grep -n 'docker\.io/' "$OUT/manifests/istio.yaml"; then
  echo "ERROR: Istio still refers to Docker Hub in the lines above" >&2
  exit 1
fi

echo "==> Node images: needed before the registry exists (k3s 1.34.1 system images and Zot)"
# Not in any manifest: busybox (the local-path helper that creates volumes) and klipper-lb (what k3s
# runs for each LoadBalancer Service).
NODE_IMAGES="
rancher/mirrored-pause:3.6
rancher/mirrored-coredns-coredns:1.12.3
rancher/local-path-provisioner:v0.0.32
rancher/mirrored-library-busybox:1.36.1
rancher/klipper-lb:v0.4.13
$(images "$OUT/manifests/zot.yaml")"
for image in $NODE_IMAGES; do docker pull -q --platform "$PLATFORM" "$image"; done
# shellcheck disable=SC2086
docker save --platform "$PLATFORM" -o "$OUT/node-images.tar" $NODE_IMAGES

echo "==> Registry images"
# proxyv2 is only named in istiod's injection template, so list both by hand.
for image in $(images "$ARGOCD") $(images "$APP" | sed "s#^$REGISTRY/#ghcr.io/#") \
  "docker.io/istio/pilot:$ISTIO_VERSION" "docker.io/istio/proxyv2:$ISTIO_VERSION"; do
  oras cp --platform "$PLATFORM" --to-oci-layout "$image" "$OUT/images/${image#*/}"
done

(cd "$OUT" && find . -type f ! -name SHA256SUMS -print0 | sort -z | xargs -0 shasum -a 256 > SHA256SUMS)
du -sh "$OUT"
