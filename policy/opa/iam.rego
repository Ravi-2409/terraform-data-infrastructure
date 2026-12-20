# IAM: no administrator-equivalent policies created by this repository.
package main

import rego.v1

policy_attributes := {
	"aws_iam_policy": "policy",
	"aws_iam_role_policy": "policy",
	"aws_iam_role": "assume_role_policy",
}

policy_statements(rc) := stmts if {
	attr := policy_attributes[rc.type]
	raw := rc.change.after[attr]
	is_string(raw)
	doc := json.unmarshal(raw)
	stmts := as_array(doc.Statement)
}

deny contains msg if {
	some rc in managed_resources
	rc.type in {"aws_iam_policy", "aws_iam_role_policy"}
	some stmt in policy_statements(rc)
	stmt.Effect == "Allow"
	"*" in as_array(stmt.Action)
	"*" in as_array(object.get(stmt, "Resource", []))
	msg := sprintf("IAM-001 %s: Allow Action * on Resource * is administrator access", [rc.address])
}

deny contains msg if {
	some rc in managed_resources
	rc.type in {"aws_iam_policy", "aws_iam_role_policy"}
	some stmt in policy_statements(rc)
	stmt.Effect == "Allow"
	some action in as_array(stmt.Action)
	action in {"iam:*", "kms:*", "s3:*"}
	"*" in as_array(object.get(stmt, "Resource", []))
	msg := sprintf("IAM-002 %s: %s on Resource * is too broad", [rc.address, action])
}

deny contains msg if {
	some rc in managed_resources
	rc.type == "aws_iam_role"
	some stmt in policy_statements(rc)
	stmt.Effect == "Allow"
	principal := object.get(stmt, "Principal", {})
	"*" in as_array(object.get(principal, "AWS", []))
	not stmt.Condition
	msg := sprintf("IAM-003 %s: trust policy lets any AWS principal assume the role", [rc.address])
}

deny contains msg if {
	some rc in managed_resources
	rc.type == "aws_iam_user"
	msg := sprintf("IAM-004 %s: IAM users (long-lived keys) are not allowed; use roles", [rc.address])
}
