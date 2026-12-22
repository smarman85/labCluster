# VCS-driven demo, no cloud: watched by workspace `basic-demo` (infra/terrapod/config/workspaces.tf).
# terraform_data is built into Terraform, so there's nothing to download and no credentials.
# Change `greeting` in a PR to see a speculative plan, merge to get a real one.

terraform {
  required_version = ">= 1.6"
}

variable "greeting" {
  type    = string
  default = "hello from terrapod"
}

resource "terraform_data" "demo" {
  input = var.greeting
}

output "greeting" {
  value = terraform_data.demo.output
}
