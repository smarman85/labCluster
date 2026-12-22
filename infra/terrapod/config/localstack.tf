# Points the AWS provider at the in-cluster LocalStack. Reaches every workspace labelled
# target=localstack (assignment rule, re-evaluated on every run), so a new LocalStack workspace
# only needs the label. Because the set holds a sensitive value, only a platform admin can add a
# label that pulls it in.
resource "terrapod_variable_set" "localstack" {
  name        = "localstack"
  description = "Point the AWS provider at the in-cluster LocalStack"
  priority    = false

  assignment_rule {
    labels = local.localstack
  }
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
