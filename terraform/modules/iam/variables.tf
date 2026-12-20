variable "name_prefix" {
  description = "Prefix for role and policy names, e.g. fernwood-dev."
  type        = string
}

variable "iam_path" {
  description = "IAM path for every role/policy. The CI apply role may only manage this path."
  type        = string
  default     = "/data-platform/"

  validation {
    condition     = startswith(var.iam_path, "/") && endswith(var.iam_path, "/")
    error_message = "iam_path must start and end with '/'."
  }
}

variable "bucket_arns" {
  description = "Map of lake zone => bucket ARN (from the data_lake module)."
  type        = map(string)

  validation {
    condition     = alltrue([for z in ["raw", "curated", "analytics", "artifacts"] : contains(keys(var.bucket_arns), z)])
    error_message = "bucket_arns must contain raw, curated, analytics and artifacts."
  }
}

variable "kms_key_arn" {
  description = "ARN of the platform KMS key."
  type        = string
}

variable "glue_database_names" {
  description = "Glue databases the roles may use. Passed as names (not module outputs) to avoid dependency cycles."
  type        = list(string)
}

variable "athena_workgroup_name" {
  description = "Athena workgroup analysts may use (null = no Athena access)."
  type        = string
  default     = null
}

variable "redshift_workgroup_arn" {
  description = "Redshift Serverless workgroup analysts may get temporary credentials for (null = none)."
  type        = string
  default     = null
}

variable "analyst_trusted_principal_arns" {
  description = "Principals (e.g. an SSO permission-set role) allowed to assume the analyst role. Empty = no analyst role."
  type        = list(string)
  default     = []
}

variable "require_mfa_for_analysts" {
  description = "Require MFA in the analyst role trust policy."
  type        = bool
  default     = true
}

variable "create_lambda_role" {
  description = "Create the ingestion Lambda execution role."
  type        = bool
  default     = true
}

variable "raw_landing_prefix" {
  description = "Prefix in the raw bucket that the ingestion Lambda may write to."
  type        = string
  default     = "landing/"
}

variable "permissions_boundary_arn" {
  description = "Optional permissions boundary attached to every role."
  type        = string
  default     = null
}

variable "tags" {
  description = "Extra tags. Common tags come from the provider default_tags."
  type        = map(string)
  default     = {}
}
