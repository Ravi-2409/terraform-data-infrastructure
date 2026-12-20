output "environment_name" {
  description = "MWAA environment name (null when disabled)."
  value       = one(aws_mwaa_environment.this[*].name)
}

output "environment_arn" {
  description = "MWAA environment ARN (null when disabled)."
  value       = one(aws_mwaa_environment.this[*].arn)
}

output "webserver_url" {
  description = "Airflow UI hostname (null when disabled)."
  value       = one(aws_mwaa_environment.this[*].webserver_url)
}

output "execution_role_arn" {
  description = "MWAA execution role ARN (null when disabled)."
  value       = one(aws_iam_role.execution[*].arn)
}

output "uploaded_dags" {
  description = "S3 keys of uploaded DAG files."
  value       = [for o in aws_s3_object.dags : o.key]
}
