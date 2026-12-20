variable "project" {
  description = "Short project name."
  type        = string
  default     = "fernwood"
}

variable "environment" {
  description = "Environment whose account this bootstrap runs in (dev or prod)."
  type        = string

  validation {
    condition     = contains(["dev", "prod"], var.environment)
    error_message = "environment must be dev or prod."
  }
}

variable "aws_region" {
  description = "Region of the state bucket and lock table."
  type        = string
  default     = "eu-west-1"
}

variable "account_id" {
  description = "AWS account ID (guard against running in the wrong account)."
  type        = string

  validation {
    condition     = can(regex("^[0-9]{12}$", var.account_id))
    error_message = "account_id must be 12 digits."
  }
}

variable "owner" {
  description = "Owning team (tag)."
  type        = string
  default     = "data-platform-team"
}

variable "cost_center" {
  description = "Cost center (tag)."
  type        = string
  default     = "CC-1042"
}

variable "github_repository" {
  description = "GitHub repository allowed to assume the CI roles, as owner/name."
  type        = string
  default     = "your-org/terraform-data-infrastructure"

  validation {
    condition     = can(regex("^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$", var.github_repository))
    error_message = "github_repository must look like owner/name."
  }
}

variable "create_github_oidc_provider" {
  description = "Create the GitHub OIDC identity provider (only one may exist per account)."
  type        = bool
  default     = true
}

variable "apply_role_managed_policy_arns" {
  description = "Managed policies for the CI apply role. IAM changes are granted separately and limited to /data-platform/."
  type        = list(string)
  default     = ["arn:aws:iam::aws:policy/PowerUserAccess"]
}

variable "iam_path" {
  description = "IAM path the apply role may manage."
  type        = string
  default     = "/data-platform/"
}
