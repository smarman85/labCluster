# GitHub App connection, only when var.github is set. The App is created and installed by hand
# (../README.md "Optional: the GitHub path"). No owner_email / labels: only platform admins may
# point workspaces at it.
locals {
  github_enabled = var.github != null
}

resource "terrapod_vcs_connection" "github" {
  count = local.github_enabled ? 1 : 0

  name                   = "github-${var.github.account_login}"
  vcs_provider           = "github"
  github_app_id          = var.github.app_id
  github_installation_id = var.github.installation_id
  private_key            = file(var.github_app_private_key_path)

  lifecycle {
    # The key is write-only (never read back) and changing it forces a new connection, so without
    # this every plan after an import would replace it. To rotate the key:
    #   terraform apply -replace='terrapod_vcs_connection.github[0]'
    ignore_changes = [private_key]
  }
}
