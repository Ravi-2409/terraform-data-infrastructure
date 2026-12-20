variable "name_prefix" {
  description = "Prefix for resource names, e.g. fernwood-dev."
  type        = string
}

variable "databases" {
  description = "Map of Glue database name => settings. Names must be lowercase with underscores."
  type = map(object({
    description  = string
    location_uri = optional(string)
  }))

  validation {
    condition     = alltrue([for name in keys(var.databases) : can(regex("^[a-z][a-z0-9_]{1,254}$", name))])
    error_message = "Glue database names must be lowercase letters, digits and underscores."
  }
}

variable "crawlers" {
  description = "Map of crawler key => target database and S3 paths to crawl."
  type = map(object({
    database     = string
    s3_paths     = list(string)
    schedule     = optional(string) # cron(...) in UTC, null = on demand
    table_prefix = optional(string, "")
  }))
  default = {}

  validation {
    condition     = alltrue(flatten([for c in values(var.crawlers) : [for p in c.s3_paths : startswith(p, "s3://")]]))
    error_message = "Crawler paths must start with s3://."
  }
}

variable "jobs" {
  description = "Map of Glue Spark job key => settings. The script is uploaded from script_local_path."
  type = map(object({
    description       = string
    script_local_path = string
    worker_type       = optional(string, "G.1X")
    number_of_workers = optional(number, 2)
    timeout_minutes   = optional(number, 60)
    max_retries       = optional(number, 1)
    schedule          = optional(string)
    arguments         = optional(map(string), {})
  }))
  default = {}

  validation {
    condition     = alltrue([for j in values(var.jobs) : contains(["G.1X", "G.2X", "G.4X", "G.8X", "G.025X"], j.worker_type)])
    error_message = "worker_type must be one of G.025X, G.1X, G.2X, G.4X, G.8X."
  }

  validation {
    condition     = alltrue([for j in values(var.jobs) : j.number_of_workers >= 2 && j.number_of_workers <= 100])
    error_message = "number_of_workers must be between 2 and 100 (raise the cap deliberately)."
  }
}

variable "glue_version" {
  description = "AWS Glue version (Spark runtime)."
  type        = string
  default     = "4.0"

  validation {
    condition     = contains(["4.0", "5.0"], var.glue_version)
    error_message = "glue_version must be 4.0 or 5.0."
  }
}

variable "glue_role_arn" {
  description = "IAM role assumed by crawlers and jobs (created by the iam module)."
  type        = string
}

variable "kms_key_arn" {
  description = "KMS key used for Glue security configuration and uploaded scripts."
  type        = string
}

variable "script_bucket" {
  description = "Bucket (name) that stores job scripts and Glue temp files."
  type        = string
}

variable "athena_workgroup_name" {
  description = "Name of the Athena workgroup for analysts. null = do not create one."
  type        = string
  default     = null
}

variable "athena_results_bucket" {
  description = "Bucket (name) for Athena query results. Required when a workgroup is created."
  type        = string
  default     = null
}

variable "athena_bytes_scanned_cutoff" {
  description = "Per-query scan limit in bytes (cost guard rail). Minimum 10 MB."
  type        = number
  default     = 107374182400 # 100 GiB

  validation {
    condition     = var.athena_bytes_scanned_cutoff >= 10485760
    error_message = "Athena requires a cutoff of at least 10485760 bytes (10 MB)."
  }
}

variable "tags" {
  description = "Extra tags. Common tags come from the provider default_tags."
  type        = map(string)
  default     = {}
}
