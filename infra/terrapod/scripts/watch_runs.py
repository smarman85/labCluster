"""Follow the latest run of a workspace until it settles.

  python3 watch_runs.py <workspace-name> [timeout-seconds] [--message-contains SHA]
"""
import sys, time
from tp import login, req, workspace_id

name = sys.argv[1]
timeout = int(sys.argv[2]) if len(sys.argv) > 2 and sys.argv[2].isdigit() else 600
needle = sys.argv[sys.argv.index("--message-contains") + 1] if "--message-contains" in sys.argv else ""
DONE = {"planned", "errored", "applied", "canceled", "discarded", "planned_and_finished", "policy_override"}

t = login()
wid = workspace_id(t, name)
last, end = None, time.time() + timeout
while time.time() < end:
    s, b = req("GET", f"/api/tfe/v2/workspaces/{wid}/runs", t)
    runs = [r for r in (b or {}).get("data", []) if needle in (r["attributes"].get("message") or "")]
    if runs:
        r = runs[0]
        a = r["attributes"]
        cur = (r["id"], a["status"])
        if cur != last:
            print(time.strftime("%H:%M:%S"), r["id"], a["status"], "| source:", a.get("source"),
                  "| plan-only:", a.get("plan-only"), "| has-changes:", a.get("has-changes"),
                  "|", (a.get("message") or "")[:60], flush=True)
            last = cur
        if a["status"] in DONE:
            break
    time.sleep(5)
else:
    print("timed out; last:", last)
