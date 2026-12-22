# Terrapod API scripts (reference)

Small stdlib-only helpers used while building the lab. **Terrapod's objects are managed by
`../config` (Terraform), not by these.** Use the scripts for poking and verification, not as a second
source of truth.

| Script | What it's for |
|---|---|
| `tp.py` | Import-able helper: local login (PKCE) + JSON:API requests over the lab CA. Env: `TERRAPOD_URL`, `TERRAPOD_CA`, `TERRAPOD_EMAIL`, `TERRAPOD_PASSWORD`. |
| `mint_token.py [hours]` | Prints an API token for `TERRAPOD_TOKEN` / a CLI config. |
| `watch_runs.py <ws> [timeout] [--message-contains SHA]` | Follows a workspace's latest run until it settles. |
| `new_join_token.py [pool] [max-uses]` | Issues a fresh agent-pool join token, printed without a newline. Used by `make terrapod-listener-rejoin`. |
| `rbac_check.py [role]` | Acts as a throwaway user holding only `role`, shows what's allowed (200) and refused (403), and cleans up. |
| `github_app_check.sh [installation-id]` | Asks GitHub which installations/repos the Terrapod App can see (uses `sensitive/github-app.pem`). |

Run from this directory with plain `python3`, e.g. `python3 rbac_check.py`. Not `python3 -I`: isolated mode drops the script's directory from the import path, so `tp.py` isn't found.

The API calls these replaced (creating the VCS connection, variable set and workspaces) are recorded
in `../README.md`. The HCL in `../config` is what to change.
