resource "terrapod_policy_set" "standards" {
  name              = "standards"
  enforcement_level = "mandatory"
  allow_names       = ["localstack-vcs"]
}

resource "terrapod_policy" "required_tags" {
  policy_set_id = terrapod_policy_set.standards.id
  name          = "required-tags"
  rego          = file("${path.module}/policies/required_tags.rego")
}
