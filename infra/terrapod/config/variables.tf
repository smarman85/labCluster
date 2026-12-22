variable "github_app_id" {
  description = "GitHub App ID (App settings page)."
  type        = number
}

variable "github_installation_id" {
  description = "Installation ID (github.com/settings/installations/<id>)."
  type        = number
}

variable "github_app_private_key_path" {
  description = "Path to the GitHub App private key (gitignored, never committed)."
  type        = string
  default     = "../../../sensitive/github-app.pem"
}

variable "demo_repo_url" {
  description = "Repository the demo workspaces watch."
  type        = string
}

variable "terraform_version" {
  description = "Terraform version for the agent-mode workspaces (matches the local CLI)."
  type        = string
  default     = "1.17.3"
}
