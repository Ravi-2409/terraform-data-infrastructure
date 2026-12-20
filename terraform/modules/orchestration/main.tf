# -----------------------------------------------------------------------------
# Orchestration module: Amazon MWAA (managed Apache Airflow) behind a feature
# flag. Every resource uses count = var.enabled ? 1 : 0 (or an empty for_each),
# so enabled = false produces an empty plan for this module.
#
# Note: MWAA in private subnets without NAT needs interface endpoints for the
# services it talks to (airflow.api, airflow.env, airflow.ops, sqs, logs,
# monitoring, ecr...). Prod enables NAT; see docs/05-the-data-platform-modules.md.
# -----------------------------------------------------------------------------

data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}
data "aws_region" "current" {}

locals {
  environment_name = "${var.name_prefix}-airflow"
  account_id       = data.aws_caller_identity.current.account_id
  partition        = data.aws_partition.current.partition
  region           = data.aws_region.current.name

  # fileset() is evaluated at plan time on the machine running Terraform.
  dag_files = var.enabled ? fileset(var.dags_local_dir, "**/*.py") : toset([])
}

# ---------------------------- DAG upload -------------------------------------

resource "aws_s3_object" "dags" {
  for_each = local.dag_files

  bucket                 = var.source_bucket_name
  key                    = "airflow/dags/${each.value}"
  source                 = "${var.dags_local_dir}/${each.value}"
  source_hash            = filemd5("${var.dags_local_dir}/${each.value}")
  server_side_encryption = "aws:kms"
  kms_key_id             = var.kms_key_arn
}

resource "aws_s3_object" "requirements" {
  count = var.enabled && var.requirements_local_path != null ? 1 : 0

  bucket                 = var.source_bucket_name
  key                    = "airflow/requirements.txt"
  source                 = var.requirements_local_path
  source_hash            = filemd5(var.requirements_local_path)
  server_side_encryption = "aws:kms"
  kms_key_id             = var.kms_key_arn
}

# ---------------------------- Execution role ---------------------------------

data "aws_iam_policy_document" "assume" {
  statement {
    sid     = "MwaaAssume"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["airflow.amazonaws.com", "airflow-env.amazonaws.com"]
    }
  }
}

data "aws_iam_policy_document" "execution" {
  statement {
    sid       = "PublishAirflowMetrics"
    actions   = ["airflow:PublishMetrics"]
    resources = ["arn:${local.partition}:airflow:${local.region}:${local.account_id}:environment/${local.environment_name}"]
  }

  statement {
    sid       = "ReadDagsAndRequirements"
    actions   = ["s3:GetObject*", "s3:GetBucket*", "s3:List*"]
    resources = [var.source_bucket_arn, "${var.source_bucket_arn}/airflow/*"]
  }

  statement {
    sid = "WriteAirflowLogs"
    actions = [
      "logs:CreateLogStream", "logs:CreateLogGroup", "logs:PutLogEvents",
      "logs:GetLogEvents", "logs:GetLogRecord", "logs:GetLogGroupFields",
      "logs:GetQueryResults",
    ]
    resources = ["arn:${local.partition}:logs:${local.region}:${local.account_id}:log-group:airflow-${local.environment_name}-*"]
  }

  statement {
    sid       = "DescribeLogGroups"
    actions   = ["logs:DescribeLogGroups"]
    resources = ["*"]
  }

  statement {
    sid       = "PutMetrics"
    actions   = ["cloudwatch:PutMetricData"]
    resources = ["*"]
  }

  # MWAA's Celery executor uses an AWS-owned SQS queue named airflow-celery-*.
  statement {
    sid = "CeleryQueue"
    actions = [
      "sqs:ChangeMessageVisibility", "sqs:DeleteMessage", "sqs:GetQueueAttributes",
      "sqs:GetQueueUrl", "sqs:ReceiveMessage", "sqs:SendMessage",
    ]
    resources = ["arn:${local.partition}:sqs:${local.region}:*:airflow-celery-*"]
  }

  statement {
    sid       = "UseKeyViaSqsAndS3"
    actions   = ["kms:Decrypt", "kms:DescribeKey", "kms:GenerateDataKey*", "kms:Encrypt"]
    resources = [var.kms_key_arn]

    condition {
      test     = "StringLike"
      variable = "kms:ViaService"
      values = [
        "sqs.${local.region}.amazonaws.com",
        "s3.${local.region}.amazonaws.com",
      ]
    }
  }

  dynamic "statement" {
    for_each = length(var.glue_job_arns) > 0 ? [1] : []

    content {
      sid       = "RunGlueJobs"
      actions   = ["glue:StartJobRun", "glue:GetJobRun", "glue:GetJobRuns", "glue:BatchStopJobRun"]
      resources = var.glue_job_arns
    }
  }

  dynamic "statement" {
    for_each = length(var.glue_crawler_names) > 0 ? [1] : []

    content {
      sid       = "RunGlueCrawlers"
      actions   = ["glue:StartCrawler", "glue:GetCrawler"]
      resources = [for c in var.glue_crawler_names : "arn:${local.partition}:glue:${local.region}:${local.account_id}:crawler/${c}"]
    }
  }
}

resource "aws_iam_role" "execution" {
  count = var.enabled ? 1 : 0

  name               = "${local.environment_name}-execution"
  path               = var.iam_path
  assume_role_policy = data.aws_iam_policy_document.assume.json
  tags               = var.tags
}

resource "aws_iam_role_policy" "execution" {
  count = var.enabled ? 1 : 0

  name   = "mwaa-execution"
  role   = aws_iam_role.execution[0].id
  policy = data.aws_iam_policy_document.execution.json
}

# ---------------------------- Network ----------------------------------------

resource "aws_security_group" "mwaa" {
  count = var.enabled ? 1 : 0

  name_prefix = "${local.environment_name}-"
  description = "MWAA workers, scheduler and webserver"
  vpc_id      = var.vpc_id
  tags        = merge(var.tags, { Name = local.environment_name })

  lifecycle {
    create_before_destroy = true
  }
}

# MWAA requires a self-referencing rule: its components talk to each other.
resource "aws_vpc_security_group_ingress_rule" "self" {
  count = var.enabled ? 1 : 0

  security_group_id            = aws_security_group.mwaa[0].id
  description                  = "MWAA components talk to each other"
  referenced_security_group_id = aws_security_group.mwaa[0].id
  ip_protocol                  = "-1"
}

resource "aws_vpc_security_group_egress_rule" "vpc" {
  count = var.enabled ? 1 : 0

  security_group_id = aws_security_group.mwaa[0].id
  description       = "Inside the VPC (interface endpoints, metadata DB, peers)"
  cidr_ipv4         = var.vpc_cidr
  ip_protocol       = "-1"
}

resource "aws_vpc_security_group_egress_rule" "s3" {
  count = var.enabled ? 1 : 0

  security_group_id = aws_security_group.mwaa[0].id
  description       = "HTTPS to S3 through the gateway endpoint"
  prefix_list_id    = var.s3_prefix_list_id
  from_port         = 443
  to_port           = 443
  ip_protocol       = "tcp"
}

# ---------------------------- Environment ------------------------------------

resource "aws_mwaa_environment" "this" {
  count = var.enabled ? 1 : 0

  name               = local.environment_name
  airflow_version    = var.airflow_version
  environment_class  = var.environment_class
  min_workers        = var.min_workers
  max_workers        = var.max_workers
  execution_role_arn = aws_iam_role.execution[0].arn
  kms_key            = var.kms_key_arn

  source_bucket_arn              = var.source_bucket_arn
  dag_s3_path                    = "airflow/dags/"
  requirements_s3_path           = length(aws_s3_object.requirements) > 0 ? "airflow/requirements.txt" : null
  requirements_s3_object_version = one(aws_s3_object.requirements[*].version_id)

  webserver_access_mode           = var.webserver_access_mode
  weekly_maintenance_window_start = "SUN:03:00"

  airflow_configuration_options = {
    "core.default_timezone" = "utc"
    "core.load_examples"    = "false"
  }

  network_configuration {
    security_group_ids = [aws_security_group.mwaa[0].id]
    subnet_ids         = slice(var.private_subnet_ids, 0, 2)
  }

  logging_configuration {
    dag_processing_logs {
      enabled   = true
      log_level = var.log_level
    }

    scheduler_logs {
      enabled   = true
      log_level = var.log_level
    }

    task_logs {
      enabled   = true
      log_level = var.log_level
    }

    webserver_logs {
      enabled   = true
      log_level = var.log_level
    }

    worker_logs {
      enabled   = true
      log_level = var.log_level
    }
  }

  tags = var.tags

  # The role policy and the DAG files must exist before MWAA validates them.
  depends_on = [aws_iam_role_policy.execution, aws_s3_object.dags]
}
