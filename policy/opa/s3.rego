# S3 guard rails: every bucket is private, SSE-KMS encrypted, versioned and has
# a bucket policy (the TLS-only policy lives in modules/data_lake).
package main

import rego.v1

required_s3_companions := {
	"aws_s3_bucket_public_access_block",
	"aws_s3_bucket_server_side_encryption_configuration",
	"aws_s3_bucket_versioning",
	"aws_s3_bucket_policy",
}

public_access_flags := ["block_public_acls", "block_public_policy", "ignore_public_acls", "restrict_public_buckets"]

deny contains msg if {
	some rc in managed_resources
	rc.type == "aws_s3_bucket"
	some companion in required_s3_companions
	not has_companion(rc, companion)
	msg := sprintf("S3-001 %s: bucket has no %s", [rc.address, companion])
}

deny contains msg if {
	some rc in managed_resources
	rc.type == "aws_s3_bucket_server_side_encryption_configuration"
	some rule in rc.change.after.rule
	some enc in rule.apply_server_side_encryption_by_default
	enc.sse_algorithm != "aws:kms"
	msg := sprintf("S3-002 %s: default encryption must be aws:kms, got %s", [rc.address, enc.sse_algorithm])
}

deny contains msg if {
	some rc in managed_resources
	rc.type == "aws_s3_bucket_public_access_block"
	some flag in public_access_flags
	rc.change.after[flag] != true
	msg := sprintf("S3-003 %s: %s must be true", [rc.address, flag])
}

warn contains msg if {
	some rc in managed_resources
	rc.type == "aws_s3_bucket_versioning"
	some cfg in rc.change.after.versioning_configuration
	cfg.status != "Enabled"
	msg := sprintf("S3-004 %s: versioning is %s (recovery from bad writes is impossible)", [rc.address, cfg.status])
}

deny contains msg if {
	some rc in managed_resources
	rc.type == "aws_s3_bucket"
	rc.change.after.force_destroy == true
	tags := object.get(rc.change.after, "tags_all", {})
	tags.Environment == "prod"
	msg := sprintf("S3-005 %s: force_destroy must be false in prod", [rc.address])
}
