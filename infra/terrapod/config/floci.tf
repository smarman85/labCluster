# Points the AWS provider at the in-cluster Floci (infra/floci, `make floci-start`). Reaches every
# workspace labelled target=floci (assignment rule, re-evaluated on every run), so a new Floci
# workspace only needs the label. Because the set holds a sensitive value, only a platform admin can
# add a label that pulls it in. Floci keeps everything in memory: a pod restart wipes what the
# workspaces created.
resource "terrapod_variable_set" "floci" {
  name        = "floci"
  description = "Point the AWS provider at the in-cluster Floci"
  priority    = false

  assignment_rule {
    labels = local.floci
  }
}

locals {
  floci_env = {
    AWS_ENDPOINT_URL      = { value = "http://floci.floci.svc.cluster.local:4566", sensitive = false }
    AWS_REGION            = { value = "us-east-1", sensitive = false }
    AWS_ACCESS_KEY_ID     = { value = "test", sensitive = false }
    AWS_SECRET_ACCESS_KEY = { value = "test", sensitive = true } # Floci accepts anything; sensitive to show masking
  }
}

resource "terrapod_variable_set_variable" "floci" {
  for_each = local.floci_env

  varset_id = terrapod_variable_set.floci.id
  key       = each.key
  value     = each.value.value
  category  = "env"
  sensitive = each.value.sensitive
}
