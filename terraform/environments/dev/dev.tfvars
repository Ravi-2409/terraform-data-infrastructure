# Non-secret settings for the dev environment. Secrets never go in tfvars.
# Placeholder account IDs: replace 111111111111 with your dev account.

project             = "fernwood"
environment         = "dev"
aws_region          = "eu-west-1"
account_id          = "111111111111"
owner               = "data-platform-team"
cost_center         = "CC-1042"
data_classification = "confidential"
repository          = "github.com/ravi-2409/terraform-data-infrastructure"

vpc_cidr           = "10.10.0.0/16"
availability_zones = ["eu-west-1a", "eu-west-1b", "eu-west-1c"]
enable_nat_gateway = false # dev reaches AWS APIs through VPC endpoints only
single_nat_gateway = true

kms_deletion_window_days = 7 # dev keys can disappear faster
raw_retention_days       = 90
log_retention_days       = 30

firehose_buffering_interval_seconds = 300

enable_msk_serverless = false
enable_mwaa           = false # turn on when you need to test DAGs (~USD 0.50/hour)

redshift_base_capacity             = 8
redshift_usage_limit_rpu_hours     = 24
redshift_usage_limit_breach_action = "deactivate" # hard stop in dev

alarm_email_endpoints = []
monthly_budget_usd    = 500

legacy_log_group_imports = {}
