# Read-only access to every workspace (current and future) except terrapod-config, whose state
# holds this configuration (including the GitHub App key after a from-scratch apply). Pair with
# api.config.rbac.owner_grants_admin: false (../values.yaml) so a workspace an engineer creates
# gives them nothing beyond read either. Assign it via terrapod_role_assignment (or OIDC groups in
# a real deployment). Check it with ../scripts/rbac_check.py.
resource "terrapod_role" "engineer_readonly" {
  name                 = "engineer-readonly"
  description          = "See all workspaces except terrapod-config, change nothing"
  workspace_permission = "read"
  allow_all            = true
  deny_names           = ["terrapod-config"]
}
