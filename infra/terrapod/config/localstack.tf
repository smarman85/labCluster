# Points the AWS provider at the in-cluster LocalStack. Attach to a workspace and its (unchanged)
# AWS code talks to LocalStack instead of AWS.
resource "terrapod_variable_set" "localstack" {
  name        = "localstack"
  description = "Point the AWS provider at the in-cluster LocalStack"
  global      = false
  priority    = false
}

locals {
  localstack_env = {
    AWS_ENDPOINT_URL      = { value = "http://localstack.localstack.svc.cluster.local:4566", sensitive = false }
    AWS_REGION            = { value = "us-east-1", sensitive = false }
    AWS_ACCESS_KEY_ID     = { value = "test", sensitive = false }
    AWS_SECRET_ACCESS_KEY = { value = "test", sensitive = true } # LocalStack accepts anything; sensitive to show masking
  }
}

resource "terrapod_variable_set_variable" "localstack" {
  for_each = local.localstack_env

  varset_id = terrapod_variable_set.localstack.id
  key       = each.key
  value     = each.value.value
  category  = "env"
  sensitive = each.value.sensitive
}

resource "terrapod_variable_set_workspace" "localstack_demo" {
  varset_id    = terrapod_variable_set.localstack.id
  workspace_id = terrapod_workspace.localstack_demo.id
}
