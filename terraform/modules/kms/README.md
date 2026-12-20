# Module: kms

Creates one customer managed KMS key (rotation always on) plus an alias.
The key policy is built with `data "aws_iam_policy_document"` and dynamic statements
for administrators, users and AWS service principals (scoped with `aws:SourceAccount`).

| Input | Purpose |
|---|---|
| `name` | Alias name (`alias/<name>`) |
| `service_principals` | Services allowed to use the key |
| `key_administrator_arns` | Principals that manage the key |
| `deletion_window_in_days` | 7-30, default 30 |

Outputs: `key_arn`, `key_id`, `alias_name`, `alias_arn`.
Tests: `tests/kms.tftest.hcl` (mock provider, no AWS account needed).
