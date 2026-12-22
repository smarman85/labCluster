"""Mint an API token for the logged-in user and print it (stdout) and its id (stderr).

  python3 mint_token.py [hours]        # default 24

Use it as TERRAPOD_TOKEN, or in a CLI config `credentials "terrapod.localhost:8443" { token = "..." }`.
Revoke: DELETE /api/v1/authentication-tokens/<id> (or the UI).
"""
import sys
from tp import login, req

hours = int(sys.argv[1]) if len(sys.argv) > 1 else 24
t = login()
s, acct = req("GET", "/api/tfe/v2/account/details", t)
s, b = req("POST", f"/api/v1/users/{acct['data']['id']}/authentication-tokens", t, {"data": {
    "type": "authentication-tokens", "attributes": {"description": f"scripts/mint_token.py ({hours}h)", "lifespan_hours": hours}}})
if s >= 300:
    raise SystemExit(f"{s} {b}")
print(b["data"]["attributes"]["token"])
print(b["data"]["id"], file=sys.stderr)
