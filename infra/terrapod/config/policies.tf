resource "terrapod_policy_set" "standards" {
  name              = "standards"
  enforcement_level = "mandatory"
  allow_names       = ["localstack-vcs", "floci-vcs"]
  vcs_connection_id = "" # provider 2.0.1 bug: must be "" for inline sets, not unset
}

resource "terrapod_policy" "required_tags" {
  policy_set_id = terrapod_policy_set.standards.id
  name          = "required-tags"
  rego          = file("${path.module}/policies/required_tags.rego")
}
