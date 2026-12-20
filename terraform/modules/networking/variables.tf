variable "name_prefix" {
  description = "Prefix for resource names, e.g. fernwood-dev."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{2,30}$", var.name_prefix))
    error_message = "name_prefix must be 3-31 lowercase letters, digits or hyphens."
  }
}

variable "vpc_cidr" {
  description = "IPv4 CIDR of the VPC. Must be between /16 and /20 so subnets fit."
  type        = string

  validation {
    condition = (
      can(cidrhost(var.vpc_cidr, 0)) &&
      tonumber(split("/", var.vpc_cidr)[1]) >= 16 &&
      tonumber(split("/", var.vpc_cidr)[1]) <= 20
    )
    error_message = "vpc_cidr must be a valid IPv4 CIDR with a prefix length between /16 and /20."
  }
}

variable "availability_zones" {
  description = "AZs to spread private subnets across (2 or 3). Passed explicitly so plans are deterministic."
  type        = list(string)

  validation {
    condition     = length(var.availability_zones) >= 2 && length(var.availability_zones) <= 3
    error_message = "Provide 2 or 3 availability zones."
  }
}

variable "enable_nat_gateway" {
  description = "Create public subnets + NAT so private workloads reach the internet. Costs money per hour."
  type        = bool
  default     = false
}

variable "single_nat_gateway" {
  description = "One shared NAT (cheap, dev) vs one NAT per AZ (highly available, prod)."
  type        = bool
  default     = true
}

variable "interface_endpoints" {
  description = "AWS services reached privately through interface VPC endpoints (PrivateLink)."
  type        = set(string)
  default     = ["sts", "logs", "glue", "kms", "secretsmanager"]
}

variable "enable_flow_logs" {
  description = "Send VPC flow logs to CloudWatch Logs (network audit trail)."
  type        = bool
  default     = true
}

variable "flow_logs_kms_key_arn" {
  description = "KMS key ARN used to encrypt the flow log group."
  type        = string
  default     = null
}

variable "flow_logs_retention_days" {
  description = "Retention of the flow log group in days."
  type        = number
  default     = 90

  validation {
    condition     = contains([1, 3, 5, 7, 14, 30, 60, 90, 120, 150, 180, 365, 400, 545, 731, 1827, 3653], var.flow_logs_retention_days)
    error_message = "flow_logs_retention_days must be a value CloudWatch Logs accepts (e.g. 30, 90, 365)."
  }
}

variable "iam_path" {
  description = "IAM path for roles created by this module."
  type        = string
  default     = "/data-platform/"
}

variable "tags" {
  description = "Extra tags. Common tags come from the provider default_tags."
  type        = map(string)
  default     = {}
}
