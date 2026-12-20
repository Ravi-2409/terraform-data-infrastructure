variable "name_prefix" {
  description = "Prefix for resource names, e.g. fernwood-dev. Lowercase letters, digits, hyphens."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{2,50}$", var.name_prefix))
    error_message = "name_prefix must be lowercase letters, digits and hyphens (Redshift naming rules)."
  }
}

variable "iam_path" {
  description = "IAM path for the Redshift role."
  type        = string
  default     = "/data-platform/"
}

variable "db_name" {
  description = "Name of the first database created in the namespace."
  type        = string
  default     = "analytics"

  validation {
    condition     = can(regex("^[a-z][a-z0-9_]{0,63}$", var.db_name))
    error_message = "db_name must start with a letter and contain lowercase letters, digits or underscores."
  }
}

variable "admin_username" {
  description = "Admin user name. The PASSWORD is generated and stored by AWS in Secrets Manager."
  type        = string
  default     = "platform_admin"

  validation {
    condition     = can(regex("^[a-z][a-z0-9_]{0,127}$", var.admin_username)) && var.admin_username != "admin"
    error_message = "admin_username must be lowercase alphanumeric/underscore and not the guessable 'admin'."
  }
}

variable "kms_key_arn" {
  description = "Platform KMS key (namespace data + admin secret)."
  type        = string
}

variable "vpc_id" {
  description = "VPC of the workgroup."
  type        = string
}

variable "subnet_ids" {
  description = "Private subnets for the workgroup (Redshift Serverless needs 3, in different AZs)."
  type        = list(string)

  validation {
    condition     = length(var.subnet_ids) >= 3
    error_message = "Redshift Serverless requires at least three subnets in different AZs."
  }
}

variable "s3_prefix_list_id" {
  description = "S3 managed prefix list ID (egress for COPY/UNLOAD over the gateway endpoint)."
  type        = string
}

variable "allowed_cidr_blocks" {
  description = "CIDRs allowed to connect on 5439 (e.g. the VPC CIDR or a BI tool subnet)."
  type        = list(string)
  default     = []
}

variable "base_capacity" {
  description = "Base RPUs (8-1024, step 8). Billing is per RPU-second while queries run."
  type        = number
  default     = 8

  validation {
    condition     = var.base_capacity >= 8 && var.base_capacity <= 1024 && var.base_capacity % 8 == 0
    error_message = "base_capacity must be a multiple of 8 between 8 and 1024."
  }
}

variable "usage_limit_rpu_hours" {
  description = "Daily RPU-hour usage limit (cost guard rail). null = no limit."
  type        = number
  default     = 24
}

variable "usage_limit_breach_action" {
  description = "What happens when the limit is hit: log, emit-metric or deactivate."
  type        = string
  default     = "log"

  validation {
    condition     = contains(["log", "emit-metric", "deactivate"], var.usage_limit_breach_action)
    error_message = "usage_limit_breach_action must be log, emit-metric or deactivate."
  }
}

variable "config_parameters" {
  description = "Workgroup configuration parameters (rendered with a dynamic block)."
  type        = map(string)
  default = {
    require_ssl                  = "true"
    enable_user_activity_logging = "true"
  }
}

variable "log_exports" {
  description = "Logs exported to CloudWatch."
  type        = list(string)
  default     = ["userlog", "connectionlog", "useractivitylog"]
}

variable "readable_bucket_arns" {
  description = "Buckets the warehouse may COPY from / query with Spectrum."
  type        = list(string)
}

variable "glue_database_names" {
  description = "Glue databases visible to Redshift Spectrum."
  type        = list(string)
  default     = []
}

variable "tags" {
  description = "Extra tags. Common tags come from the provider default_tags."
  type        = map(string)
  default     = {}
}
