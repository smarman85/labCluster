# Created by the chart's bootstrap job (with its join token), so read rather than managed.
data "terrapod_agent_pool" "lab" {
  name = "lab-pool"
}

locals {
  # Shared by every workspace that runs in the cluster.
  agent_defaults = {
    execution_mode    = "agent"
    execution_backend = "terraform"
    engine_version    = var.terraform_version
    auto_apply_mode   = "never"
  }
}

# VCS-driven: repo root of terrapod-lab-demo (terraform_data only).
resource "terrapod_workspace" "github_demo" {
  name              = "github-demo"
  execution_mode    = local.agent_defaults.execution_mode
  execution_backend = local.agent_defaults.execution_backend
  engine_version    = local.agent_defaults.engine_version
  auto_apply_mode   = local.agent_defaults.auto_apply_mode
  agent_pool_id     = data.terrapod_agent_pool.lab.id

  vcs_connection_id = terrapod_vcs_connection.github.id
  vcs_repo_url      = var.demo_repo_url
  vcs_branch        = "main"
  vcs_workflow      = "merge_then_apply"
  working_directory = ""
}

# VCS-driven: localstack/ of terrapod-lab-demo, pointed at LocalStack by the variable set.
resource "terrapod_workspace" "localstack_demo" {
  name              = "localstack-demo"
  execution_mode    = local.agent_defaults.execution_mode
  execution_backend = local.agent_defaults.execution_backend
  engine_version    = local.agent_defaults.engine_version
  auto_apply_mode   = local.agent_defaults.auto_apply_mode
  agent_pool_id     = data.terrapod_agent_pool.lab.id

  vcs_connection_id = terrapod_vcs_connection.github.id
  vcs_repo_url      = var.demo_repo_url
  vcs_branch        = "main"
  vcs_workflow      = "merge_then_apply"
  working_directory = "localstack"
}

# CLI-driven: `cloud { workspaces { name = "cli-demo" } }` from your Mac, runs on lab-pool.
resource "terrapod_workspace" "cli_demo" {
  name              = "cli-demo"
  execution_mode    = local.agent_defaults.execution_mode
  execution_backend = local.agent_defaults.execution_backend
  engine_version    = local.agent_defaults.engine_version
  auto_apply_mode   = local.agent_defaults.auto_apply_mode
  agent_pool_id     = data.terrapod_agent_pool.lab.id
}
