output "database_names" {
  description = "Names of the Glue databases."
  value       = [for db in aws_glue_catalog_database.this : db.name]
}

output "crawler_names" {
  description = "Map of crawler key => crawler name."
  value       = { for k, c in aws_glue_crawler.this : k => c.name }
}

output "job_names" {
  description = "Map of job key => Glue job name."
  value       = { for k, j in aws_glue_job.this : k => j.name }
}

output "job_arns" {
  description = "Map of job key => Glue job ARN."
  value       = { for k, j in aws_glue_job.this : k => j.arn }
}

output "security_configuration_name" {
  description = "Name of the Glue security configuration."
  value       = aws_glue_security_configuration.this.name
}

output "athena_workgroup_name" {
  description = "Athena workgroup name (null when not created)."
  value       = one(aws_athena_workgroup.analysts[*].name)
}
