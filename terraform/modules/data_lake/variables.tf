variable "bucket_prefix" {
  description = "Globally unique prefix for bucket names, e.g. fernwood-dev-111111111111."
  type        = string

  validation {
    # S3 bucket names are max 63 chars; leave room for "-<zone>".
    condition     = can(regex("^[a-z0-9][a-z0-9-]{2,45}$", var.bucket_prefix))
    error_message = "bucket_prefix must be 3-46 chars of lowercase letters, digits and hyphens."
  }
}

variable "kms_key_arn" {
  description = "ARN of the customer managed KMS key used for SSE-KMS on every bucket."
  type        = string

  validation {
    condition     = startswith(var.kms_key_arn, "arn:")
    error_message = "kms_key_arn must be a full ARN (aliases are not accepted by the bucket policy)."
  }
}

variable "zones" {
  description = <<-EOT
    Map of lake zone name => settings. One bucket is created per zone.
    transitions: storage class changes as objects age.
    expiration_days: delete current objects after N days (null = keep forever).
    noncurrent_expiration_days: delete old versions after N days.
  EOT
  type = map(object({
    description                = string
    versioning_enabled         = optional(bool, true)
    transitions                = optional(list(object({ days = number, storage_class = string })), [])
    expiration_days            = optional(number)
    noncurrent_expiration_days = optional(number, 90)
  }))

  default = {
    raw = {
      description = "Immutable landing zone: data exactly as received."
      transitions = [{ days = 30, storage_class = "STANDARD_IA" }]
    }
    curated = {
      description = "Cleaned, typed, deduplicated Parquet."
    }
    analytics = {
      description = "Aggregates and marts for BI, plus Athena query results."
    }
  }

  validation {
    condition     = alltrue([for name in keys(var.zones) : can(regex("^[a-z][a-z0-9-]{1,15}$", name))])
    error_message = "Zone names must be 2-16 chars of lowercase letters, digits and hyphens."
  }

  validation {
    condition = alltrue(flatten([
      for z in values(var.zones) : [
        for t in z.transitions : contains(
          ["STANDARD_IA", "ONEZONE_IA", "INTELLIGENT_TIERING", "GLACIER_IR", "GLACIER", "DEEP_ARCHIVE"],
          t.storage_class
        )
      ]
    ]))
    error_message = "transition storage_class must be a valid S3 storage class."
  }

  validation {
    # S3 rejects transitions to the *_IA classes before 30 days.
    condition = alltrue(flatten([
      for z in values(var.zones) : [
        for t in z.transitions : !contains(["STANDARD_IA", "ONEZONE_IA"], t.storage_class) || t.days >= 30
      ]
    ]))
    error_message = "Transitions to STANDARD_IA / ONEZONE_IA require days >= 30."
  }
}

variable "force_destroy" {
  description = "Allow terraform destroy to delete non-empty buckets. Keep false outside sandboxes."
  type        = bool
  default     = false
}

variable "tags" {
  description = "Extra tags. Common tags come from the provider default_tags."
  type        = map(string)
  default     = {}
}
