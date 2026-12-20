# Shared helpers for the Conftest policies.
#
# Input: the JSON plan produced by
#   terraform plan -out=tfplan && terraform show -json tfplan > plan.json
# Run:
#   conftest test plan.json --policy policy/opa
#
# Every file uses `package main` (Conftest's default namespace) and Rego v1
# syntax (`import rego.v1`, `contains`, `if`), which works on OPA 0.59+ and 1.x.
package main

import rego.v1

# Managed resources that will exist after the apply (create, update, no-op).
managed_resources contains rc if {
	some rc in input.resource_changes
	rc.mode == "managed"
	not is_delete(rc)
}

is_delete(rc) if {
	rc.change.actions == ["delete"]
}

# Identity of a resource instance without its type: module path, name, key.
# Companion resources (bucket + its encryption config...) share this identity
# by convention, e.g. module.data_lake.aws_s3_bucket.this["raw"] and
# module.data_lake.aws_s3_bucket_policy.this["raw"].
instance_key(rc) := [object.get(rc, "module_address", ""), rc.name, object.get(rc, "index", null)]

has_companion(rc, companion_type) if {
	some other in managed_resources
	other.type == companion_type
	instance_key(other) == instance_key(rc)
}

# IAM JSON allows a string or a list for Action / Resource.
as_array(x) := x if is_array(x)

as_array(x) := [x] if not is_array(x)
