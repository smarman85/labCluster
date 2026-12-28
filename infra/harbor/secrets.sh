#!/usr/bin/env bash
# Create Harbor's Secrets once, with random values. Existing ones are kept: replacing them would
# break a running Harbor (secretKey encrypts data in its database).
set -euo pipefail
umask 077
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

if ! kubectl get secret harbor-secrets -n harbor >/dev/null 2>&1; then
  mkdir "$tmp/s"
  random() { openssl rand -hex "$(($1 / 2))" | tr -d '\n'; }
  random 24 > "$tmp/s/HARBOR_ADMIN_PASSWORD"
  random 16 > "$tmp/s/secretKey" # Harbor requires exactly 16 characters
  random 16 > "$tmp/s/secret"    # and here
  random 32 > "$tmp/s/CSRF_KEY"  # and exactly 32 here
  random 16 > "$tmp/s/JOBSERVICE_SECRET"
  random 16 > "$tmp/s/REGISTRY_HTTP_SECRET"
  random 32 > "$tmp/s/REGISTRY_PASSWD"
  htpasswd -niB harbor_registry_user < "$tmp/s/REGISTRY_PASSWD" > "$tmp/s/REGISTRY_HTPASSWD"
  kubectl create secret generic harbor-secrets -n harbor --from-file="$tmp/s"
fi

if ! kubectl get secret harbor-token -n harbor >/dev/null 2>&1; then
  openssl req -x509 -newkey rsa:4096 -nodes -sha256 -days 3650 -subj "/CN=harbor-token" \
    -keyout "$tmp/pkcs8.key" -out "$tmp/tls.crt" 2>/dev/null
  # Harbor only reads PKCS#1 ("BEGIN RSA PRIVATE KEY"). OpenSSL 3 needs -traditional for that;
  # LibreSSL writes it by default and doesn't have the flag.
  openssl rsa -in "$tmp/pkcs8.key" -out "$tmp/tls.key" -traditional 2>/dev/null ||
    openssl rsa -in "$tmp/pkcs8.key" -out "$tmp/tls.key" 2>/dev/null
  grep -q 'BEGIN RSA PRIVATE KEY' "$tmp/tls.key" || { echo "ERROR: couldn't write a PKCS#1 key" >&2; exit 1; }
  kubectl create secret tls harbor-token -n harbor --key="$tmp/tls.key" --cert="$tmp/tls.crt"
fi
