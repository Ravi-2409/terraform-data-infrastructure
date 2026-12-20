locals {
  name_prefix = "${var.project}-${var.environment}"

  # One source of truth for tags. The policy-as-code checks (policy/opa/tags.rego
  # and src/tfguard) require Project, Environment, Owner, CostCenter,
  # DataClassification and ManagedBy on every taggable resource.
  common_tags = {
    Project            = var.project
    Environment        = var.environment
    Owner              = var.owner
    CostCenter         = var.cost_center
    DataClassification = var.data_classification
    ManagedBy          = "terraform"
    Repository         = var.repository
  }

  # Bucket names are global: the account ID makes them unique and predictable.
  lake_bucket_prefix = "${local.name_prefix}-${var.account_id}"

  lake_zones = {
    raw = {
      description     = "Immutable landing zone (Firehose + batch drops)."
      transitions     = [{ days = 30, storage_class = "STANDARD_IA" }, { days = 180, storage_class = "GLACIER_IR" }]
      expiration_days = var.raw_retention_days
    }
    curated = {
      description = "Cleaned, typed, deduplicated Parquet (Glue job output)."
      transitions = [{ days = 90, storage_class = "INTELLIGENT_TIERING" }]
    }
    analytics = {
      description = "Aggregates, marts and Athena query results."
    }
    artifacts = {
      description                = "Glue scripts, Glue temp files, Airflow DAGs."
      noncurrent_expiration_days = 30
    }
  }

  # Glue database names cannot contain hyphens.
  db_prefix = replace(local.name_prefix, "-", "_")

  glue_databases = {
    "${local.db_prefix}_raw" = {
      description  = "Tables discovered by the raw-zone crawler."
      location_uri = "s3://${local.lake_bucket_prefix}-raw/"
    }
    "${local.db_prefix}_curated" = {
      description  = "Curated tables written by Glue jobs."
      location_uri = "s3://${local.lake_bucket_prefix}-curated/"
    }
    "${local.db_prefix}_analytics" = {
      description  = "Marts for BI and ad-hoc analysis."
      location_uri = "s3://${local.lake_bucket_prefix}-analytics/"
    }
  }

  athena_workgroup_name = "${local.name_prefix}-analysts"

  # Services that encrypt with the platform key on our behalf.
  kms_service_principals = [
    "logs.${var.aws_region}.amazonaws.com",
    "firehose.amazonaws.com",
    "cloudwatch.amazonaws.com",
    "events.amazonaws.com",
    "budgets.amazonaws.com",
  ]

  # Path from this root module to the repo root (for scripts and DAGs).
  repo_root = "${path.root}/../../.."
}
