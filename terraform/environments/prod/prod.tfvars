# Non-secret settings for the prod environment. Secrets never go in tfvars.
# Placeholder account IDs: replace 222222222222 with your prod account.

project             = "fernwood"
environment         = "prod"
aws_region          = "eu-west-1"
account_id          = "222222222222"
owner               = "data-platform-team"
cost_center         = "CC-1042"
data_classification = "restricted"
repository          = "github.com/ravi-2409/terraform-data-infrastructure"

vpc_cidr           = "10.20.0.0/16" # never overlaps dev (10.10.0.0/16)
availability_zones = ["eu-west-1a", "eu-west-1b", "eu-west-1c"]
enable_nat_gateway = true
single_nat_gateway = false # one NAT per AZ: an AZ outage does not cut egress

kms_deletion_window_days = 30

# Principals must EXIST or KMS rejects the key policy. Example:
# ["arn:aws:iam::222222222222:role/aws-reserved/sso.amazonaws.com/eu-west-1/AWSReservedSSO_PlatformAdmin_<id>"]
kms_key_administrator_arns = []

# 7 years: typical retention for financial records. Old data moves to Glacier IR.
raw_retention_days = 2555
log_retention_days = 365

firehose_buffering_interval_seconds = 120

enable_msk_serverless  = false
enable_mwaa            = true
mwaa_environment_class = "mw1.medium"

redshift_base_capacity             = 32
redshift_usage_limit_rpu_hours     = 400
redshift_usage_limit_breach_action = "emit-metric" # never cut prod off; alert instead

# Example: ["arn:aws:iam::222222222222:role/aws-reserved/sso.amazonaws.com/eu-west-1/AWSReservedSSO_Analyst_<id>"]
analyst_trusted_principal_arns = []

# Left empty on purpose: the check block in checks.tf warns about it on every
# plan until you add a real address, e.g. ["data-platform-alerts@example.com"].
alarm_email_endpoints = []
monthly_budget_usd    = 6000

legacy_log_group_imports = {}
