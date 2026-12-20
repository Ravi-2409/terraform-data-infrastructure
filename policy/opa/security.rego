# Service-specific guard rails for the data platform.
package main

import rego.v1

deny contains msg if {
	some rc in managed_resources
	rc.type == "aws_kms_key"
	rc.change.after.enable_key_rotation != true
	msg := sprintf("SEC-001 %s: KMS key rotation must be enabled", [rc.address])
}

deny contains msg if {
	some rc in managed_resources
	rc.type == "aws_redshiftserverless_workgroup"
	rc.change.after.publicly_accessible == true
	msg := sprintf("SEC-002 %s: Redshift workgroup must not be publicly accessible", [rc.address])
}

deny contains msg if {
	some rc in managed_resources
	rc.type == "aws_redshiftserverless_namespace"
	object.get(rc.change.after, "admin_user_password", null) != null
	msg := sprintf("SEC-003 %s: plaintext admin password; use manage_admin_password = true", [rc.address])
}

deny contains msg if {
	some rc in managed_resources
	rc.type == "aws_kinesis_firehose_delivery_stream"
	some sse in rc.change.after.server_side_encryption
	sse.enabled != true
	msg := sprintf("SEC-004 %s: Firehose server-side encryption must be enabled", [rc.address])
}

deny contains msg if {
	some rc in managed_resources
	rc.type == "aws_vpc_security_group_ingress_rule"
	rc.change.after.cidr_ipv4 == "0.0.0.0/0"
	msg := sprintf("SEC-005 %s: ingress from the whole internet is not allowed", [rc.address])
}

warn contains msg if {
	some rc in managed_resources
	rc.type == "aws_cloudwatch_log_group"
	object.get(rc.change.after, "retention_in_days", 0) == 0
	msg := sprintf("SEC-006 %s: log group never expires (cost + data retention risk)", [rc.address])
}

warn contains msg if {
	some rc in managed_resources
	rc.type == "aws_mwaa_environment"
	rc.change.after.webserver_access_mode == "PUBLIC_ONLY"
	msg := sprintf("SEC-007 %s: Airflow UI is reachable from the internet", [rc.address])
}
