output "state_bucket_name" {
  description = "Put this in environments/<env>/backend.hcl as bucket."
  value       = aws_s3_bucket.state.bucket
}

output "lock_table_name" {
  description = "Put this in environments/<env>/backend.hcl as dynamodb_table."
  value       = aws_dynamodb_table.locks.name
}

output "state_kms_alias" {
  description = "Put this in environments/<env>/backend.hcl as kms_key_id."
  value       = module.state_kms.alias_name
}

output "plan_role_arn" {
  description = "Store as the GitHub variable AWS_PLAN_ROLE_ARN_<ENV>."
  value       = aws_iam_role.plan.arn
}

output "apply_role_arn" {
  description = "Store as the GitHub environment variable AWS_APPLY_ROLE_ARN."
  value       = aws_iam_role.apply.arn
}
