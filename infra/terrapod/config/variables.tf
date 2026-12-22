variable "repo_url" {
  description = "Your labCluster fork (HTTPS). `make terrapod-config` passes it from the origin remote (GIT_REPO_URL)."
  type        = string
}

variable "repo_branch" {
  description = "Branch the VCS-driven workspaces track."
  type        = string
  default     = "main"
}

variable "github" {
  description = <<-EOT
    Your GitHub App (see ../README.md "Optional: the GitHub path"). Leave null to skip the VCS
    connection and the VCS-driven workspaces; the CLI-driven path works without it.
  EOT
  type = object({
    app_id          = number
    installation_id = number
    account_login   = string
  })
  default = null
}

variable "github_app_private_key_path" {
  description = "Path to the GitHub App private key (gitignored, never committed)."
  type        = string
  default     = "../../../sensitive/github-app.pem"
}

variable "terraform_version" {
  description = "Terraform version for the agent-mode workspaces (match your local CLI for CLI-driven runs)."
  type        = string
  default     = "1.17.3"
}
