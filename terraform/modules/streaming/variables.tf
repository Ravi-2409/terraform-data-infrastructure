variable "name_prefix" {
  description = "Prefix for resource names, e.g. fernwood-dev."
  type        = string
}

variable "iam_path" {
  description = "IAM path for the Firehose role."
  type        = string
  default     = "/data-platform/"
}

variable "raw_bucket_arn" {
  description = "ARN of the raw zone bucket that receives events."
  type        = string
}

variable "kms_key_arn" {
  description = "Platform KMS key (stream encryption, S3 objects, log group)."
  type        = string
}

variable "s3_prefix" {
  description = "Prefix for delivered objects. Must end with '/'."
  type        = string
  default     = "events/transactions/"

  validation {
    condition     = endswith(var.s3_prefix, "/") && !startswith(var.s3_prefix, "/")
    error_message = "s3_prefix must end with '/' and must not start with '/'."
  }
}

variable "buffering_size_mb" {
  description = "Firehose flushes when this many MB are buffered (1-128). Bigger = fewer, larger files."
  type        = number
  default     = 64

  validation {
    condition     = var.buffering_size_mb >= 1 && var.buffering_size_mb <= 128
    error_message = "buffering_size_mb must be between 1 and 128."
  }
}

variable "buffering_interval_seconds" {
  description = "Firehose flushes at least this often (0-900 s). This bounds data freshness."
  type        = number
  default     = 300

  validation {
    condition     = var.buffering_interval_seconds >= 0 && var.buffering_interval_seconds <= 900
    error_message = "buffering_interval_seconds must be between 0 and 900."
  }
}

variable "log_retention_days" {
  description = "Retention of the Firehose error log group."
  type        = number
  default     = 30
}

variable "enable_msk_serverless" {
  description = "Feature flag: also create an MSK Serverless (Kafka) cluster with IAM auth."
  type        = bool
  default     = false
}

variable "vpc_id" {
  description = "VPC for the MSK cluster (only used when enable_msk_serverless = true)."
  type        = string
  default     = null
}

variable "subnet_ids" {
  description = "Private subnets for MSK (at least 2)."
  type        = list(string)
  default     = []
}

variable "msk_client_cidrs" {
  description = "CIDRs allowed to reach Kafka on 9098 (IAM auth port)."
  type        = list(string)
  default     = []
}

variable "tags" {
  description = "Extra tags. Common tags come from the provider default_tags."
  type        = map(string)
  default     = {}
}
