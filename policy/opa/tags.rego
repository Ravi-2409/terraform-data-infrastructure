# Tagging: every taggable resource carries the tags used for cost allocation,
# ownership and data classification. tags_all = default_tags + resource tags.
package main

import rego.v1

required_tags := {"Project", "Environment", "Owner", "CostCenter", "DataClassification", "ManagedBy"}

allowed_environments := {"dev", "prod"}

deny contains msg if {
	some rc in managed_resources
	tags := object.get(rc.change.after, "tags_all", null)
	is_object(tags)
	present := {k | some k, v in tags; v != ""}
	missing := required_tags - present
	count(missing) > 0
	msg := sprintf("TAG-001 %s: missing required tags %v", [rc.address, sort(missing)])
}

deny contains msg if {
	some rc in managed_resources
	tags := object.get(rc.change.after, "tags_all", null)
	is_object(tags)
	env := object.get(tags, "Environment", "")
	env != ""
	not env in allowed_environments
	msg := sprintf("TAG-002 %s: Environment tag %q is not one of %v", [rc.address, env, sort(allowed_environments)])
}
