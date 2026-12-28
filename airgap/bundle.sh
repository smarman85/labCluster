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

rm -rf "$OUT"
mkdir -p "$OUT/images" "$OUT/manifests" "$OUT/sample-app"

echo "==> Rendering manifests"
# No Gateway API in the airgapped cluster. The image is preloaded by tag, so drop the digest.
yq 'select(.kind != "HTTPRoute")' "$ZOT" | sed -E 's/(image: .*)@sha256:[0-9a-f]+/\1/' > "$OUT/manifests/zot.yaml"
sed -E "s#(image: )(quay\.io|ghcr\.io|public\.ecr\.aws)/#\1$REGISTRY/#" "$ARGOCD" > "$OUT/manifests/argocd.yaml"
yq 'select(.kind != "HTTPRoute")' "$APP" > "$OUT/sample-app/manifest.yaml"
COPYFILE_DISABLE=1 tar -czf "$OUT/manifests/sample-app.tgz" -C "$OUT/sample-app" manifest.yaml

images() { grep -hE '^[[:space:]]*(- )?image: ' "$@" | sed -E 's/.*image: *//; s/"//g' | sort -u; }

if images "$OUT/manifests/argocd.yaml" "$OUT/sample-app/manifest.yaml" | grep -v "^$REGISTRY/"; then
  echo "ERROR: the images above don't point at $REGISTRY" >&2
  exit 1
fi

echo "==> Node images: needed before the registry exists (k3s 1.34.1 system images and Zot)"
# busybox is the local-path helper that creates volumes; it's in a ConfigMap, not a pod spec.
NODE_IMAGES="
rancher/mirrored-pause:3.6
rancher/mirrored-coredns-coredns:1.12.3
rancher/local-path-provisioner:v0.0.32
rancher/mirrored-library-busybox:1.36.1
$(images "$OUT/manifests/zot.yaml")"
for image in $NODE_IMAGES; do docker pull -q --platform "$PLATFORM" "$image"; done
# shellcheck disable=SC2086
docker save --platform "$PLATFORM" -o "$OUT/node-images.tar" $NODE_IMAGES

echo "==> Registry images"
for image in $(images "$ARGOCD") $(images "$APP" | sed "s#^$REGISTRY/#ghcr.io/#"); do
  oras cp --platform "$PLATFORM" --to-oci-layout "$image" "$OUT/images/${image#*/}"
done

(cd "$OUT" && find . -type f ! -name SHA256SUMS -print0 | sort -z | xargs -0 shasum -a 256 > SHA256SUMS)
du -sh "$OUT"
