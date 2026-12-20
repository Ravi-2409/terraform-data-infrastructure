variable "name_prefix" {
  description = "Prefix for resource names, e.g. fernwood-dev."
  type        = string
}

variable "environment" {
  description = "Environment name, used in the budget cost filter (Environment tag)."
  type        = string
}

variable "kms_key_arn" {
  description = "KMS key used to encrypt the SNS topic."
  type        = string
}

variable "alarm_email_endpoints" {
  description = "Email addresses subscribed to alerts (each must confirm the subscription)."
  type        = list(string)
  default     = []

  validation {
    condition     = alltrue([for e in var.alarm_email_endpoints : can(regex("^[^@\\s]+@[^@\\s]+\\.[^@\\s]+$", e))])
    error_message = "Every alarm endpoint must be an email address."
  }
}

variable "metric_alarms" {
  description = "Map of alarm key => CloudWatch metric alarm definition."
  type = map(object({
    description         = string
    namespace           = string
    metric_name         = string
    dimensions          = map(string)
    statistic           = optional(string, "Maximum")
    comparison_operator = string
    threshold           = number
    period              = optional(number, 300)
    evaluation_periods  = optional(number, 1)
    treat_missing_data  = optional(string, "notBreaching")
  }))
  default = {}

  validation {
    condition = alltrue([
      for a in values(var.metric_alarms) : contains(
        ["GreaterThanThreshold", "GreaterThanOrEqualToThreshold", "LessThanThreshold", "LessThanOrEqualToThreshold"],
        a.comparison_operator
      )
    ])
    error_message = "comparison_operator must be a static-threshold operator."
  }

  validation {
    condition     = alltrue([for a in values(var.metric_alarms) : contains(["SampleCount", "Average", "Sum", "Minimum", "Maximum"], a.statistic)])
    error_message = "statistic must be SampleCount, Average, Sum, Minimum or Maximum."
  }
}

variable "glue_job_names" {
  description = "Glue jobs whose FAILED/TIMEOUT/ERROR state changes are routed to SNS via EventBridge."
  type        = list(string)
  default     = []
}

variable "monthly_budget_usd" {
  description = "Monthly cost budget for resources tagged with this environment. null = no budget."
  type        = number
  default     = null
}

variable "tags" {
  description = "Extra tags. Common tags come from the provider default_tags."
  type        = map(string)
  default     = {}
}
