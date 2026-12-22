"""Check what a role really allows, by acting as a throwaway user that holds only that role.

  python3 rbac_check.py [role-name]        # default engineer-readonly

Creates user rbac-check@lab.local (random password), assigns the role, then tries: list
workspaces, list runs, queue a plan, write a variable, change settings, create a workspace and
manage it. Cleans up the workspace and the user afterwards.
Expected for engineer-readonly + owner_grants_admin=false: reads 200, everything else 403
except "create workspace" (201; any authenticated user can create one).
"""
import json, secrets, sys
from tp import login, req

role = sys.argv[1] if len(sys.argv) > 1 else "engineer-readonly"
email = "rbac-check@lab.local"


def show(label, s, b):
    detail = "" if s < 300 else (b if isinstance(b, str) else json.dumps(b.get("errors", b)))[:160]
    print(f"{label:<44} -> {s} {detail}")


admin = login()
pw = "Chk-" + secrets.token_urlsafe(18)
s, b = req("POST", "/api/v1/users", admin, {"data": {"type": "users", "attributes": {"email": email, "password": pw}}})
show("admin: create user", s, b)
uid = b["data"]["id"] if s == 201 else None
s, b = req("PUT", "/api/v1/role-assignments", admin, {"data": {"attributes": {"provider-name": "local", "email": email, "roles": [role]}}})
show(f"admin: assign {role}", s, b)

try:
    u = login(email, pw)
    s, b = req("GET", "/api/tfe/v2/organizations/default/workspaces", u)
    show("list workspaces", s, b)
    ws = (b or {}).get("data", []) if s == 200 else []
    print("   visible:", [w["attributes"]["name"] for w in ws])
    if ws:
        wid = ws[0]["id"]
        s, b = req("GET", f"/api/tfe/v2/workspaces/{wid}/runs", u); show(f"list runs ({ws[0]['attributes']['name']})", s, b)
        s, b = req("POST", "/api/tfe/v2/runs", u, {"data": {"type": "runs", "attributes": {"plan-only": True},
              "relationships": {"workspace": {"data": {"type": "workspaces", "id": wid}}}}}); show("queue plan-only run", s, b)
        s, b = req("POST", f"/api/tfe/v2/workspaces/{wid}/vars", u, {"data": {"type": "vars", "attributes": {"key": "x", "value": "y", "category": "terraform"}}}); show("create variable", s, b)
        s, b = req("PATCH", f"/api/tfe/v2/workspaces/{wid}", u, {"data": {"type": "workspaces", "attributes": {"description": "x"}}}); show("update settings", s, b)
    s, b = req("POST", "/api/tfe/v2/organizations/default/workspaces", u, {"data": {"type": "workspaces", "attributes": {"name": "rbac-check-made-this"}}})
    show("create workspace", s, b)
    if s in (200, 201):
        nid = b["data"]["id"]
        s, b = req("POST", f"/api/tfe/v2/workspaces/{nid}/vars", u, {"data": {"type": "vars", "attributes": {"key": "x", "value": "y", "category": "terraform"}}}); show("  own workspace: create variable", s, b)
        s, b = req("POST", "/api/tfe/v2/runs", u, {"data": {"type": "runs", "attributes": {"plan-only": True},
              "relationships": {"workspace": {"data": {"type": "workspaces", "id": nid}}}}}); show("  own workspace: queue plan", s, b)
        s, b = req("DELETE", f"/api/v1/workspaces/{nid}", u); show("  own workspace: delete", s, b)
        if s >= 300:
            s, b = req("DELETE", f"/api/v1/workspaces/{nid}", admin); show("admin: delete it (cleanup)", s, b)
finally:
    if uid:
        s, b = req("DELETE", f"/api/v1/users/{uid}", admin); show("admin: delete user (cleanup)", s, b)
