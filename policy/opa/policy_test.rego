# Unit tests for the policies. Run with either:
#   conftest verify --policy policy/opa
#   opa test policy/opa -v
# The same scenarios are mirrored in Python (src/tfguard/plan_policy.py and
# tests/test_plan_policy.py) so they also run where OPA is not installed.
package main

import rego.v1

good_tags := {
	"Project": "fernwood",
	"Environment": "dev",
	"Owner": "data-platform-team",
	"CostCenter": "CC-1042",
	"DataClassification": "confidential",
	"ManagedBy": "terraform",
}

planned_change(rtype, after) := {
	"address": sprintf("module.data_lake.%s.this[\"raw\"]", [rtype]),
	"module_address": "module.data_lake",
	"mode": "managed",
	"type": rtype,
	"name": "this",
	"index": "raw",
	"change": {"actions": ["create"], "after": after},
}

compliant_bucket_plan := {"resource_changes": [
	planned_change("aws_s3_bucket", {"bucket": "fernwood-dev-raw", "force_destroy": false, "tags_all": good_tags}),
	planned_change("aws_s3_bucket_public_access_block", {
		"block_public_acls": true,
		"block_public_policy": true,
		"ignore_public_acls": true,
		"restrict_public_buckets": true,
	}),
	planned_change("aws_s3_bucket_versioning", {"versioning_configuration": [{"status": "Enabled"}]}),
	planned_change("aws_s3_bucket_server_side_encryption_configuration", {"rule": [{
		"apply_server_side_encryption_by_default": [{"sse_algorithm": "aws:kms"}],
		"bucket_key_enabled": true,
	}]}),
	planned_change("aws_s3_bucket_policy", {"policy": "{}"}),
]}

test_compliant_bucket_has_no_denies if {
	results := deny with input as compliant_bucket_plan
	count(results) == 0
}

test_bucket_without_companions_is_denied if {
	plan := {"resource_changes": [planned_change("aws_s3_bucket", {"bucket": "x", "tags_all": good_tags})]}
	results := deny with input as plan
	count(results) == 4
}

test_aes256_is_denied if {
	plan := {"resource_changes": [planned_change(
		"aws_s3_bucket_server_side_encryption_configuration",
		{"rule": [{"apply_server_side_encryption_by_default": [{"sse_algorithm": "AES256"}]}]},
	)]}
	results := deny with input as plan
	some msg in results
	startswith(msg, "S3-002")
}

test_public_access_flag_false_is_denied if {
	plan := {"resource_changes": [planned_change("aws_s3_bucket_public_access_block", {
		"block_public_acls": true,
		"block_public_policy": false,
		"ignore_public_acls": true,
		"restrict_public_buckets": true,
	})]}
	results := deny with input as plan
	some msg in results
	contains(msg, "block_public_policy")
}

test_missing_tags_are_denied if {
	plan := {"resource_changes": [planned_change("aws_sns_topic", {"tags_all": {"Project": "fernwood"}})]}
	results := deny with input as plan
	some msg in results
	startswith(msg, "TAG-001")
}

test_admin_policy_is_denied if {
	doc := json.marshal({"Version": "2012-10-17", "Statement": [{"Effect": "Allow", "Action": "*", "Resource": "*"}]})
	plan := {"resource_changes": [planned_change("aws_iam_policy", {"policy": doc, "tags_all": good_tags})]}
	results := deny with input as plan
	some msg in results
	startswith(msg, "IAM-001")
}

test_deleted_resources_are_ignored if {
	deleted := object.union(planned_change("aws_s3_bucket", {"bucket": "x"}), {"change": {"actions": ["delete"], "after": null}})
	results := deny with input as {"resource_changes": [deleted]}
	count(results) == 0
}

test_plaintext_redshift_password_is_denied if {
	plan := {"resource_changes": [planned_change("aws_redshiftserverless_namespace", {
		"admin_user_password": "changeme",
		"tags_all": good_tags,
	})]}
	results := deny with input as plan
	some msg in results
	startswith(msg, "SEC-003")
}
