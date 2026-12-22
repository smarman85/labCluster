#!/usr/bin/env bash
# Ask GitHub what the Terrapod GitHub App can see: installations (id, account, permissions) and,
# with an installation id, its repositories. Uses the App's own key; tokens are revoked afterwards.
#   ./github_app_check.sh                 # list installations
#   ./github_app_check.sh 195831829       # list that installation's repos
set -euo pipefail
REPO="$(cd "$(dirname "$0")/../../.." && pwd)"
KEY="${GITHUB_APP_KEY:-$REPO/sensitive/github-app.pem}"
# App ID: $GITHUB_APP_ID, else `app_id = ...` from sensitive/terrapod.tfvars (the file the README has you create).
APP_ID="${GITHUB_APP_ID:-$(awk -F'= *' '/^[[:space:]]*app_id[[:space:]]*=/{gsub(/[^0-9]/,"",$2); print $2; exit}' "$REPO/sensitive/terrapod.tfvars" 2>/dev/null)}"
[ -n "$APP_ID" ] || { echo "no App ID: set GITHUB_APP_ID or github.app_id in sensitive/terrapod.tfvars" >&2; exit 1; }
b64() { openssl base64 -A | tr '+/' '-_' | tr -d '='; }
now=$(date +%s)
hdr=$(printf '{"alg":"RS256","typ":"JWT"}' | b64)
pl=$(printf '{"iat":%d,"exp":%d,"iss":"%s"}' $((now-60)) $((now+540)) "$APP_ID" | b64)
jwt="$hdr.$pl.$(printf '%s.%s' "$hdr" "$pl" | openssl dgst -sha256 -sign "$KEY" | b64)"
gh() { curl -fsS -m 15 -H "Accept: application/vnd.github+json" "$@"; }
if [ $# -eq 0 ]; then
  gh -H "Authorization: Bearer $jwt" https://api.github.com/app/installations | python3 -c '
import json,sys
for i in json.load(sys.stdin): print(i["id"], i["account"]["login"], i["account"]["type"], i["repository_selection"], i["permissions"])'
else
  tok=$(gh -X POST -H "Authorization: Bearer $jwt" "https://api.github.com/app/installations/$1/access_tokens" | python3 -c 'import json,sys; print(json.load(sys.stdin)["token"])')
  gh -H "Authorization: Bearer $tok" https://api.github.com/installation/repositories | python3 -c '
import json,sys
for r in json.load(sys.stdin)["repositories"]: print(r["full_name"], "private" if r["private"] else "public", "default:", r["default_branch"])'
  curl -s -m 15 -X DELETE -H "Authorization: Bearer $tok" https://api.github.com/installation/token -o /dev/null
fi
