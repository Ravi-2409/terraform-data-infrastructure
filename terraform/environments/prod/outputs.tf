output "kms_key_arn" {
  description = "Platform KMS key ARN."
  value       = module.kms.key_arn
}

output "vpc_id" {
  description = "VPC ID."
  value       = module.networking.vpc_id
}

output "lake_bucket_names" {
  description = "Map of lake zone => bucket name."
  value       = module.data_lake.bucket_names
}

output "glue_database_names" {
  description = "Glue databases."
  value       = module.glue_catalog.database_names
}

output "glue_job_names" {
  description = "Glue jobs."
  value       = module.glue_catalog.job_names
}

output "firehose_name" {
  description = "Delivery stream that producers write to."
  value       = module.streaming.firehose_name
}

output "redshift_workgroup_name" {
  description = "Redshift Serverless workgroup."
  value       = module.warehouse.workgroup_name
}

output "redshift_admin_secret_arn" {
  description = "Secrets Manager ARN of the AWS-managed admin password (the ARN, not the password)."
  value       = module.warehouse.admin_password_secret_arn
}

output "analyst_role_arn" {
  description = "Role analysts assume (null when no trusted principals are configured)."
  value       = module.iam.analyst_role_arn
}

output "alerts_topic_arn" {
  description = "SNS topic for platform alerts."
  value       = module.monitoring.alerts_topic_arn
}

output "mwaa_webserver_url" {
  description = "Airflow UI hostname (null when MWAA is disabled)."
  value       = module.orchestration.webserver_url
}
