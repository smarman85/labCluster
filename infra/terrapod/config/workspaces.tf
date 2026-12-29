# Created by the chart's bootstrap job (with its join token), so read rather than managed.
data "terrapod_agent_pool" "lab" {
  name = "lab-pool"
}

locals {
  # Workspaces labelled target=localstack pick up the "localstack" variable set (localstack.tf).
  localstack = { target = "localstack" }
  # The same for Floci (floci.tf).
  floci = { target = "floci" }

  # VCS-driven workspaces: each watches its own directory of your fork, so a commit to one demo
  # never queues a run on another.
  vcs_workspaces = local.github_enabled ? {
    "basic-demo"     = { dir = "infra/terrapod/demo/basic", labels = {} }
    "localstack-vcs" = { dir = "infra/terrapod/demo/localstack", labels = local.localstack }
    "floci-vcs"      = { dir = "infra/terrapod/demo/floci", labels = local.floci }
  } : {}
}

# CLI-driven: `terraform plan` from infra/terrapod/demo/localstack-cli; runs on lab-pool.
resource "terrapod_workspace" "localstack_cli" {
  name              = "localstack-cli"
  execution_mode    = "agent"
  execution_backend = "terraform"
  engine_version    = var.terraform_version
  auto_apply_mode   = "never"
  agent_pool_id     = data.terrapod_agent_pool.lab.id
  labels            = local.localstack
}

# CLI-driven: `terraform plan` from infra/terrapod/demo/floci-cli; runs on lab-pool.
resource "terrapod_workspace" "floci_cli" {
  name              = "floci-cli"
  execution_mode    = "agent"
  execution_backend = "terraform"
  engine_version    = var.terraform_version
  auto_apply_mode   = "never"
  agent_pool_id     = data.terrapod_agent_pool.lab.id
  labels            = local.floci
}

resource "terrapod_workspace" "vcs" {
  for_each = local.vcs_workspaces

  name              = each.key
  execution_mode    = "agent"
  execution_backend = "terraform"
  engine_version    = var.terraform_version
  # auto_apply_mode   = "never" # always wait for manual apply
  # auto_apply_mode = "create" # only create new resources automatically, approval for change/destroy
  auto_apply_mode = "create_update" # waits for approval if anything is destroyed
  # auto_apply_mode   = "always" # never wait for approval
  agent_pool_id = data.terrapod_agent_pool.lab.id
  labels        = each.value.labels

  security_scan_enforcement        = "enforced"      # off || advisory || enforced
  security_scan_engine             = "both"          # checkov || trivy
  security_scan_severity_threshold = "high"          # critical || high || medium || low
  security_scan_skip_rules         = ["CKV_AWS_337"] # Checkov CKV_* / Trivy AVD-*

  vcs_connection_id = terrapod_vcs_connection.github[0].id
  vcs_repo_url      = var.repo_url
  vcs_branch        = var.repo_branch
  vcs_workflow      = "merge_then_apply"
  working_directory = each.value.dir
}
