"""Issue a fresh join token for an agent pool and print the raw value (shown once, never again).

  python3 new_join_token.py [pool-name] [max-uses]      # defaults: lab-pool, 2

Used by `make terrapod-listener-rejoin` when a listener's certificate has expired (the lab slept
for more than half the cert lifetime) and its original single-use join token is already spent.
"""
import sys
from tp import login, req

pool, uses = (sys.argv[1] if len(sys.argv) > 1 else "lab-pool"), int(sys.argv[2]) if len(sys.argv) > 2 else 2
t = login()
s, b = req("GET", "/api/v1/agent-pools", t)
ids = [p["id"] for p in (b or {}).get("data", []) if p["attributes"]["name"] == pool]
if not ids:
    raise SystemExit(f"pool {pool!r} not found ({s})")
s, b = req("POST", f"/api/v1/agent-pools/{ids[0]}/tokens", t, {"data": {"type": "authentication-tokens", "attributes": {
    "description": "listener re-join (scripts/new_join_token.py)", "max-uses": uses}}})
if s >= 300:
    raise SystemExit(f"{s} {b}")
a = b["data"]["attributes"]
# No trailing newline: `kubectl --from-file` would store it, and the API rejects "token\n".
sys.stdout.write(a["token"])
