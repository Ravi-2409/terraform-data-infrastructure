# -----------------------------------------------------------------------------
# Glue catalog module: databases, crawlers, Spark jobs and the analyst Athena
# workgroup. Terraform owns the *containers* (databases, jobs, schedules);
# tables are discovered by crawlers or created by the jobs themselves.
# -----------------------------------------------------------------------------

resource "aws_glue_catalog_database" "this" {
  for_each = var.databases

  name         = each.key
  description  = each.value.description
  location_uri = each.value.location_uri
  tags         = var.tags
}

# Encrypts everything Glue writes on our behalf: S3 output, CloudWatch logs and
# job bookmarks (the "what have I already processed" state of incremental jobs).
resource "aws_glue_security_configuration" "this" {
  name = "${var.name_prefix}-glue-security"

  encryption_configuration {
    cloudwatch_encryption {
      cloudwatch_encryption_mode = "SSE-KMS"
      kms_key_arn                = var.kms_key_arn
    }

    job_bookmarks_encryption {
      job_bookmarks_encryption_mode = "CSE-KMS"
      kms_key_arn                   = var.kms_key_arn
    }

    s3_encryption {
      s3_encryption_mode = "SSE-KMS"
      kms_key_arn        = var.kms_key_arn
    }
  }
}

resource "aws_glue_crawler" "this" {
  for_each = var.crawlers

  name                   = "${var.name_prefix}-${each.key}"
  database_name          = aws_glue_catalog_database.this[each.value.database].name
  role                   = var.glue_role_arn
  schedule               = each.value.schedule
  table_prefix           = each.value.table_prefix
  security_configuration = aws_glue_security_configuration.this.name

  dynamic "s3_target" {
    for_each = each.value.s3_paths

    content {
      path       = s3_target.value
      exclusions = ["**/_SUCCESS", "**/*.tmp", "errors/**"]
    }
  }

  # Only crawl folders added since the last run (cheap + fast). AWS requires
  # LOG/LOG schema change behaviour in this mode.
  recrawl_policy {
    recrawl_behavior = "CRAWL_NEW_FOLDERS_ONLY"
  }

  schema_change_policy {
    update_behavior = "LOG"
    delete_behavior = "LOG"
  }

  configuration = jsonencode({
    Version = 1.0
    Grouping = {
      TableGroupingPolicy = "CombineCompatibleSchemas"
    }
    CrawlerOutput = {
      Partitions = { AddOrUpdateBehavior = "InheritFromTable" }
    }
  })

  tags = var.tags
}

# Upload each job script. source_hash (not etag) triggers re-uploads, because
# the ETag of an SSE-KMS object is NOT the MD5 of its content.
resource "aws_s3_object" "job_script" {
  for_each = var.jobs

  bucket                 = var.script_bucket
  key                    = "glue/scripts/${each.key}.py"
  source                 = each.value.script_local_path
  source_hash            = filemd5(each.value.script_local_path)
  content_type           = "text/x-python"
  server_side_encryption = "aws:kms"
  kms_key_id             = var.kms_key_arn
  tags                   = var.tags
}

resource "aws_glue_job" "this" {
  for_each = var.jobs

  name                   = "${var.name_prefix}-${each.key}"
  description            = each.value.description
  role_arn               = var.glue_role_arn
  glue_version           = var.glue_version
  worker_type            = each.value.worker_type
  number_of_workers      = each.value.number_of_workers
  timeout                = each.value.timeout_minutes
  max_retries            = each.value.max_retries
  security_configuration = aws_glue_security_configuration.this.name
  execution_class        = "STANDARD"

  command {
    name            = "glueetl"
    script_location = "s3://${var.script_bucket}/${aws_s3_object.job_script[each.key].key}"
    python_version  = "3"
  }

  execution_property {
    max_concurrent_runs = 1 # never let two runs fight over the same partitions
  }

  default_arguments = merge(
    {
      "--job-language"                     = "python"
      "--job-bookmark-option"              = "job-bookmark-enable"
      "--enable-metrics"                   = "true"
      "--enable-continuous-cloudwatch-log" = "true"
      "--enable-glue-datacatalog"          = "true"
      "--TempDir"                          = "s3://${var.script_bucket}/glue/tmp/"
    },
    each.value.arguments,
  )

  tags = var.tags
}

# Only jobs with a schedule get a trigger: a filtered for_each.
resource "aws_glue_trigger" "schedule" {
  for_each = { for key, job in var.jobs : key => job if job.schedule != null }

  name              = "${var.name_prefix}-${each.key}-schedule"
  type              = "SCHEDULED"
  schedule          = each.value.schedule
  start_on_creation = true

  actions {
    job_name = aws_glue_job.this[each.key].name
  }

  tags = var.tags
}

# ---------------------------- Athena (optional) ------------------------------

resource "aws_athena_workgroup" "analysts" {
  count = var.athena_workgroup_name == null ? 0 : 1

  name          = var.athena_workgroup_name
  description   = "Ad-hoc SQL for analysts with enforced encryption and scan limits"
  force_destroy = false

  configuration {
    enforce_workgroup_configuration    = true # users cannot override the settings below
    publish_cloudwatch_metrics_enabled = true
    bytes_scanned_cutoff_per_query     = var.athena_bytes_scanned_cutoff

    engine_version {
      selected_engine_version = "Athena engine version 3"
    }

    result_configuration {
      output_location = "s3://${var.athena_results_bucket}/athena-results/"

      encryption_configuration {
        encryption_option = "SSE_KMS"
        kms_key_arn       = var.kms_key_arn
      }
    }
  }

  tags = var.tags

  lifecycle {
    # Cross-variable rule checked at plan time (validation blocks can only
    # reference their own variable before Terraform 1.9).
    precondition {
      condition     = var.athena_results_bucket != null
      error_message = "athena_results_bucket must be set when athena_workgroup_name is set."
    }
  }
}
