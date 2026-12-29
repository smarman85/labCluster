#!/usr/bin/env bash
# Create the passwords once, with random values. The namespace must exist.
set -euo pipefail
kubectl get secret observability-passwords -n observability >/dev/null 2>&1 && exit 0
umask 077
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
for key in otel-writer grafana-reader grafana-admin; do
  openssl rand -hex 16 | tr -d '\n' > "$tmp/$key"
done
kubectl create secret generic observability-passwords -n observability --from-file="$tmp"
