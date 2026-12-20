output "glue_role_arn" {
  description = "ARN of the Glue role."
  value       = aws_iam_role.glue.arn
}

output "glue_role_name" {
  description = "Name of the Glue role."
  value       = aws_iam_role.glue.name
}

output "lambda_role_arn" {
  description = "ARN of the ingestion Lambda role (null when disabled)."
  value       = one(aws_iam_role.lambda[*].arn)
}

output "analyst_role_arn" {
  description = "ARN of the analyst role (null when no trusted principals are given)."
  value       = one(aws_iam_role.analyst[*].arn)
}
