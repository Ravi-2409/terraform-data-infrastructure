output "namespace_name" {
  description = "Redshift Serverless namespace name."
  value       = aws_redshiftserverless_namespace.this.namespace_name
}

output "workgroup_name" {
  description = "Redshift Serverless workgroup name."
  value       = aws_redshiftserverless_workgroup.this.workgroup_name
}

output "workgroup_arn" {
  description = "Workgroup ARN (scope redshift-serverless:GetCredentials to it)."
  value       = aws_redshiftserverless_workgroup.this.arn
}

output "endpoint_address" {
  description = "Private DNS name of the workgroup endpoint."
  value       = try(aws_redshiftserverless_workgroup.this.endpoint[0].address, null)
}

output "admin_password_secret_arn" {
  description = "ARN of the AWS-managed Secrets Manager secret holding the admin password (not the password)."
  value       = aws_redshiftserverless_namespace.this.admin_password_secret_arn
}

output "redshift_role_arn" {
  description = "ARN of the role Redshift uses for COPY/UNLOAD/Spectrum."
  value       = aws_iam_role.redshift.arn
}

output "security_group_id" {
  description = "Security group of the workgroup."
  value       = aws_security_group.workgroup.id
}
