variable "name" {
  description = "Logical name of the key. The alias becomes alias/<name>."
  type        = string

  validation {
    condition     = can(regex("^[a-zA-Z0-9/_-]{3,200}$", var.name)) && !startswith(var.name, "aws/")
    error_message = "name must be 3-200 characters of [a-zA-Z0-9/_-] and must not start with 'aws/' (reserved)."
  }
}

variable "description" {
  description = "Human readable description shown in the KMS console."
  type        = string
  default     = "Customer managed key for the data platform"
}

variable "deletion_window_in_days" {
  description = "Waiting period before a scheduled key deletion completes (7-30 days)."
  type        = number
  default     = 30

  validation {
    condition     = var.deletion_window_in_days >= 7 && var.deletion_window_in_days <= 30
    error_message = "deletion_window_in_days must be between 7 and 30."
  }
}

variable "key_administrator_arns" {
  description = "IAM principals that may administer (but not use) the key."
  type        = list(string)
  default     = []
}

variable "key_user_arns" {
  description = "IAM principals that may use the key for encrypt/decrypt."
  type        = list(string)
  default     = []
}

variable "service_principals" {
  description = "AWS service principals allowed to use the key, e.g. logs.eu-west-1.amazonaws.com."
  type        = list(string)
  default     = []

  validation {
    condition     = alltrue([for p in var.service_principals : endswith(p, ".amazonaws.com")])
    error_message = "Every service principal must end with .amazonaws.com."
  }
}

variable "restrict_services_to_source_account" {
  description = "Add an aws:SourceAccount condition to the service-principal statement (confused-deputy protection). Set false only for a service that does not send the key."
  type        = bool
  default     = true
}

variable "tags" {
  description = "Extra tags for the key. Common tags come from the provider default_tags."
  type        = map(string)
  default     = {}
}
