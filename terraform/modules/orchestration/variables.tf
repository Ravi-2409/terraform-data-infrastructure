variable "enabled" {
  description = "Feature flag. MWAA costs money every hour it exists, so dev keeps it off by default."
  type        = bool
  default     = false
}

variable "name_prefix" {
  description = "Prefix for resource names, e.g. fernwood-dev."
  type        = string
}

variable "iam_path" {
  description = "IAM path for the MWAA execution role."
  type        = string
  default     = "/data-platform/"
}

variable "airflow_version" {
  description = "Apache Airflow version supported by MWAA."
  type        = string
  default     = "2.10.3"

  validation {
    condition     = can(regex("^2\\.[0-9]+\\.[0-9]+$", var.airflow_version))
    error_message = "airflow_version must look like 2.x.y."
  }
}

variable "environment_class" {
  description = "MWAA environment size."
  type        = string
  default     = "mw1.small"

  validation {
    condition     = contains(["mw1.micro", "mw1.small", "mw1.medium", "mw1.large", "mw1.xlarge", "mw1.2xlarge"], var.environment_class)
    error_message = "environment_class must be a valid MWAA class (mw1.micro ... mw1.2xlarge)."
  }
}

variable "min_workers" {
  description = "Minimum Celery workers."
  type        = number
  default     = 1
}

variable "max_workers" {
  description = "Maximum Celery workers (autoscaling upper bound)."
  type        = number
  default     = 5

  validation {
    condition     = var.max_workers >= 1 && var.max_workers <= 25
    error_message = "max_workers must be between 1 and 25."
  }
}

variable "source_bucket_arn" {
  description = "Versioned bucket (ARN) holding DAGs and requirements (the artifacts zone)."
  type        = string
}

variable "source_bucket_name" {
  description = "Name of the same bucket."
  type        = string
}

variable "dags_local_dir" {
  description = "Local folder whose *.py files are uploaded to airflow/dags/."
  type        = string
}

variable "requirements_local_path" {
  description = "Optional local requirements.txt for extra Airflow providers."
  type        = string
  default     = null
}

variable "vpc_id" {
  description = "VPC of the environment."
  type        = string
}

variable "vpc_cidr" {
  description = "CIDR of the VPC (egress to interface endpoints)."
  type        = string
}

variable "private_subnet_ids" {
  description = "Private subnets; MWAA uses exactly two of them."
  type        = list(string)

  validation {
    condition     = length(var.private_subnet_ids) >= 2
    error_message = "MWAA needs at least two private subnets."
  }
}

variable "s3_prefix_list_id" {
  description = "S3 managed prefix list ID for egress."
  type        = string
}

variable "kms_key_arn" {
  description = "Platform KMS key for the environment, DAG objects and logs."
  type        = string
}

variable "glue_job_arns" {
  description = "Glue jobs DAGs may start."
  type        = list(string)
  default     = []
}

variable "glue_crawler_names" {
  description = "Glue crawlers DAGs may start."
  type        = list(string)
  default     = []
}

variable "log_level" {
  description = "Log level for all MWAA log types."
  type        = string
  default     = "INFO"

  validation {
    condition     = contains(["CRITICAL", "ERROR", "WARNING", "INFO", "DEBUG"], var.log_level)
    error_message = "log_level must be CRITICAL, ERROR, WARNING, INFO or DEBUG."
  }
}

variable "webserver_access_mode" {
  description = "PRIVATE_ONLY (VPC only, recommended) or PUBLIC_ONLY (internet, still IAM-authenticated)."
  type        = string
  default     = "PRIVATE_ONLY"

  validation {
    condition     = contains(["PRIVATE_ONLY", "PUBLIC_ONLY"], var.webserver_access_mode)
    error_message = "webserver_access_mode must be PRIVATE_ONLY or PUBLIC_ONLY."
  }
}

variable "tags" {
  description = "Extra tags. Common tags come from the provider default_tags."
  type        = map(string)
  default     = {}
}
