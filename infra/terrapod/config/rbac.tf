# Read-only access to every workspace (current and future). Pair with
# api.config.rbac.owner_grants_admin: false (../values.yaml) so a workspace an engineer creates
# gives them nothing beyond read either. Assign it to people via OIDC groups or
# terrapod_role_assignment.
resource "terrapod_role" "engineer_readonly" {
  name                 = "engineer-readonly"
  description          = "See all workspaces, change nothing"
  workspace_permission = "read"
  allow_all            = true
}
