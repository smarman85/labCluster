package terrapod

import rego.v1

required := {"owner", "env"}

deny contains msg if {
        some rc in input.resource_changes
        rc.mode == "managed"
        some action in rc.change.actions
        action in {"create", "update"}

        # only resource types that support tags
        is_object(rc.change.after)
        "tags_all" in object.keys(rc.change.after)

        tags := object.get(rc.change.after, "tags_all", {})
        present := {k | some k, _ in tags}
        missing := required - present
        count(missing) > 0

        msg := sprintf("%s is missing tags: %s. Fix: add them to default_tags in the aws provider block.", [rc.address, concat(", ", sort(missing))])
}
