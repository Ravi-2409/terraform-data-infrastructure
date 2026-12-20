# -----------------------------------------------------------------------------
# Root module for one environment. It only WIRES modules together; all logic
# lives in ../../modules. Dependencies flow left to right:
#
#   kms --> networking --> data_lake --> iam --> glue_catalog --> monitoring
#                  \             \                    ^
#                   +--> warehouse ---(workgroup arn)-+   streaming, orchestration
# -----------------------------------------------------------------------------

module "kms" {
  source = "../../modules/kms"

  name                    = "${local.name_prefix}-data"
  description             = "Platform data key for ${local.name_prefix}"
  deletion_window_in_days = var.kms_deletion_window_days
  service_principals      = local.kms_service_principals
  key_administrator_arns  = var.kms_key_administrator_arns
}

module "networking" {
  source = "../../modules/networking"

  name_prefix              = local.name_prefix
  vpc_cidr                 = var.vpc_cidr
  availability_zones       = var.availability_zones
  enable_nat_gateway       = var.enable_nat_gateway
  single_nat_gateway       = var.single_nat_gateway
  interface_endpoints      = var.interface_endpoints
  flow_logs_kms_key_arn    = module.kms.key_arn
  flow_logs_retention_days = var.log_retention_days
}

module "data_lake" {
  source = "../../modules/data_lake"

  bucket_prefix = local.lake_bucket_prefix
  kms_key_arn   = module.kms.key_arn
  zones         = local.lake_zones
}

module "warehouse" {
  source = "../../modules/warehouse"

  name_prefix               = local.name_prefix
  kms_key_arn               = module.kms.key_arn
  vpc_id                    = module.networking.vpc_id
  subnet_ids                = module.networking.private_subnet_ids
  s3_prefix_list_id         = module.networking.s3_prefix_list_id
  allowed_cidr_blocks       = [var.vpc_cidr]
  base_capacity             = var.redshift_base_capacity
  usage_limit_rpu_hours     = var.redshift_usage_limit_rpu_hours
  usage_limit_breach_action = var.redshift_usage_limit_breach_action
  readable_bucket_arns      = [module.data_lake.bucket_arns["curated"], module.data_lake.bucket_arns["analytics"]]
  glue_database_names       = keys(local.glue_databases)
}

module "iam" {
  source = "../../modules/iam"

  name_prefix                    = local.name_prefix
  bucket_arns                    = module.data_lake.bucket_arns
  kms_key_arn                    = module.kms.key_arn
  glue_database_names            = keys(local.glue_databases)
  athena_workgroup_name          = local.athena_workgroup_name
  redshift_workgroup_arn         = module.warehouse.workgroup_arn
  analyst_trusted_principal_arns = var.analyst_trusted_principal_arns
}

module "glue_catalog" {
  source = "../../modules/glue_catalog"

  name_prefix   = local.name_prefix
  glue_role_arn = module.iam.glue_role_arn
  kms_key_arn   = module.kms.key_arn
  script_bucket = module.data_lake.bucket_names["artifacts"]
  databases     = local.glue_databases

  crawlers = {
    raw-transactions = {
      database = "${local.db_prefix}_raw"
      s3_paths = ["s3://${module.data_lake.bucket_names["raw"]}/events/transactions/"]
      schedule = "cron(15 * * * ? *)" # hourly, 15 minutes past
    }
  }

  jobs = {
    curate-transactions = {
      description       = "Raw JSON transactions -> deduplicated, typed Parquet in the curated zone"
      script_local_path = "${local.repo_root}/glue/jobs/curate_transactions.py"
      number_of_workers = 2
      arguments = {
        "--SOURCE_DATABASE" = "${local.db_prefix}_raw"
        "--SOURCE_TABLE"    = "transactions"
        "--TARGET_PATH"     = "s3://${module.data_lake.bucket_names["curated"]}/transactions/"
        "--TARGET_DATABASE" = "${local.db_prefix}_curated"
      }
    }
  }

  athena_workgroup_name = local.athena_workgroup_name
  athena_results_bucket = module.data_lake.bucket_names["analytics"]
}

module "streaming" {
  source = "../../modules/streaming"

  name_prefix                = local.name_prefix
  raw_bucket_arn             = module.data_lake.bucket_arns["raw"]
  kms_key_arn                = module.kms.key_arn
  buffering_interval_seconds = var.firehose_buffering_interval_seconds
  log_retention_days         = var.log_retention_days

  enable_msk_serverless = var.enable_msk_serverless
  vpc_id                = module.networking.vpc_id
  subnet_ids            = module.networking.private_subnet_ids
  msk_client_cidrs      = [var.vpc_cidr]
}

module "orchestration" {
  source = "../../modules/orchestration"

  enabled            = var.enable_mwaa
  name_prefix        = local.name_prefix
  environment_class  = var.mwaa_environment_class
  source_bucket_arn  = module.data_lake.bucket_arns["artifacts"]
  source_bucket_name = module.data_lake.bucket_names["artifacts"]
  dags_local_dir     = "${local.repo_root}/dags"
  vpc_id             = module.networking.vpc_id
  vpc_cidr           = module.networking.vpc_cidr
  private_subnet_ids = module.networking.private_subnet_ids
  s3_prefix_list_id  = module.networking.s3_prefix_list_id
  kms_key_arn        = module.kms.key_arn
  glue_job_arns      = values(module.glue_catalog.job_arns)
  glue_crawler_names = values(module.glue_catalog.crawler_names)
}

module "monitoring" {
  source = "../../modules/monitoring"

  name_prefix           = local.name_prefix
  environment           = var.environment
  kms_key_arn           = module.kms.key_arn
  alarm_email_endpoints = var.alarm_email_endpoints
  glue_job_names        = values(module.glue_catalog.job_names)
  monthly_budget_usd    = var.monthly_budget_usd

  metric_alarms = {
    firehose-data-freshness = {
      description         = "Oldest buffered record is older than 15 minutes: delivery to S3 is lagging."
      namespace           = "AWS/Firehose"
      metric_name         = "DeliveryToS3.DataFreshness"
      dimensions          = { DeliveryStreamName = module.streaming.firehose_name }
      statistic           = "Maximum"
      comparison_operator = "GreaterThanThreshold"
      threshold           = 900
    }
    firehose-delivery-success = {
      description         = "Some records failed to reach S3 (check the errors/ prefix)."
      namespace           = "AWS/Firehose"
      metric_name         = "DeliveryToS3.Success"
      dimensions          = { DeliveryStreamName = module.streaming.firehose_name }
      statistic           = "Minimum"
      comparison_operator = "LessThanThreshold"
      threshold           = 1
    }
  }
}
