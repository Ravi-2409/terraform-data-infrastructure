# ----------------------------- Identity & tagging -----------------------------

variable "project" {
  description = "Short project name used in every resource name."
  type        = string
  default     = "fernwood"

  validation {
    condition     = can(regex("^[a-z][a-z0-9]{2,11}$", var.project))
    error_message = "project must be 3-12 lowercase letters/digits."
  }
}

variable "environment" {
  description = "Deployment environment."
  type        = string

  validation {
    condition     = contains(["dev", "prod"], var.environment)
    error_message = "environment must be dev or prod."
  }
}

variable "aws_region" {
  description = "AWS region to deploy into."
  type        = string

  validation {
    condition     = can(regex("^[a-z]{2}(-gov)?-[a-z]+-[0-9]$", var.aws_region))
    error_message = "aws_region must look like eu-west-1."
  }
}

variable "account_id" {
  description = "AWS account ID this environment lives in (guards against applying to the wrong account)."
  type        = string

  validation {
    condition     = can(regex("^[0-9]{12}$", var.account_id))
    error_message = "account_id must be 12 digits."
  }
}

variable "owner" {
  description = "Owning team (tag)."
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9-]{3,40}$", var.owner))
    error_message = "owner must be a team slug like data-platform-team."
  }
}

variable "cost_center" {
  description = "Cost center for chargeback (tag)."
  type        = string

  validation {
    condition     = can(regex("^CC-[0-9]{4}$", var.cost_center))
    error_message = "cost_center must look like CC-1234."
  }
}

variable "data_classification" {
  description = "Highest data classification stored by this stack (tag)."
  type        = string
  default     = "confidential"

  validation {
    condition     = contains(["public", "internal", "confidential", "restricted"], var.data_classification)
    error_message = "data_classification must be public, internal, confidential or restricted."
  }
}

variable "repository" {
  description = "Repository that manages this stack (tag), so people can find the code from the console."
  type        = string
}

# ----------------------------- Networking ------------------------------------

variable "vpc_cidr" {
  description = "VPC CIDR. Must not overlap other environments if you ever peer them."
  type        = string
}

variable "availability_zones" {
  description = "Three AZs (Redshift Serverless needs three subnets)."
  type        = list(string)

  validation {
    condition     = length(var.availability_zones) == 3
    error_message = "Provide exactly three availability zones."
  }
}

variable "enable_nat_gateway" {
  description = "Create NAT gateways for outbound internet access."
  type        = bool
  default     = false
}

variable "single_nat_gateway" {
  description = "One NAT for all AZs (cheaper) instead of one per AZ (HA)."
  type        = bool
  default     = true
}

variable "interface_endpoints" {
  description = "Interface VPC endpoints to create."
  type        = set(string)
  default     = ["sts", "logs", "glue", "kms", "secretsmanager", "kinesis-firehose"]
}

# ----------------------------- Security --------------------------------------

variable "kms_deletion_window_days" {
  description = "Waiting period for KMS key deletion."
  type        = number
  default     = 30
}

variable "kms_key_administrator_arns" {
  description = "Principals that administer the platform KMS key."
  type        = list(string)
  default     = []
}

variable "analyst_trusted_principal_arns" {
  description = "Principals (e.g. SSO permission-set roles) allowed to assume the analyst role."
  type        = list(string)
  default     = []
}

# ----------------------------- Data lake & retention -------------------------

variable "raw_retention_days" {
  description = "Delete raw objects after N days (null = keep forever)."
  type        = number
  default     = null
}

variable "log_retention_days" {
  description = "Retention for platform log groups."
  type        = number
  default     = 30
}

variable "firehose_buffering_interval_seconds" {
  description = "Max seconds Firehose buffers before writing a file (freshness vs file count)."
  type        = number
  default     = 300
}

# ----------------------------- Feature flags & sizing ------------------------

variable "enable_msk_serverless" {
  description = "Feature flag: create an MSK Serverless cluster."
  type        = bool
  default     = false
}

variable "enable_mwaa" {
  description = "Feature flag: create the MWAA (Airflow) environment."
  type        = bool
  default     = false
}

variable "mwaa_environment_class" {
  description = "MWAA environment size."
  type        = string
  default     = "mw1.small"
}

variable "redshift_base_capacity" {
  description = "Redshift Serverless base RPUs."
  type        = number
  default     = 8
}

variable "redshift_usage_limit_rpu_hours" {
  description = "Daily RPU-hour limit for Redshift Serverless (null = none)."
  type        = number
  default     = 24
}

variable "redshift_usage_limit_breach_action" {
  description = "log, emit-metric or deactivate."
  type        = string
  default     = "log"
}

# ----------------------------- Alerting & cost -------------------------------

variable "alarm_email_endpoints" {
  description = "Emails subscribed to platform alerts."
  type        = list(string)
  default     = []
}

variable "monthly_budget_usd" {
  description = "Monthly budget for this environment (null = none)."
  type        = number
  default     = null
}

# ----------------------------- Imports ---------------------------------------

variable "legacy_log_group_imports" {
  description = "Existing (click-ops) log groups to adopt: map of key => log group name. Empty = no imports."
  type        = map(string)
  default     = {}
}
