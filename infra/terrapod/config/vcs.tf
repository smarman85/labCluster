# GitHub App connection (App created and installed by hand; see ../README.md "VCS-driven setup").
# No owner_email / labels: only platform admins may point workspaces at it.
resource "terrapod_vcs_connection" "github" {
  name                   = "github-smarman85"
  vcs_provider           = "github"
  github_app_id          = var.github_app_id
  github_installation_id = var.github_installation_id
  private_key            = file(var.github_app_private_key_path)

  lifecycle {
    # The key is write-only (never read back) and changing it forces a new connection, so without
    # this every plan after an import would replace it. To rotate the key:
    #   terraform apply -replace=terrapod_vcs_connection.github
    ignore_changes = [private_key]
  }
}
