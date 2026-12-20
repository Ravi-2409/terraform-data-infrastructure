# -----------------------------------------------------------------------------
# IAM module: shared, least-privilege roles for the data platform.
#
#  * glue      - crawlers + Spark jobs: read raw, write curated/analytics
#  * lambda    - small ingestion functions: write raw/landing only
#  * analysts  - humans via SSO: query curated/analytics with Athena/Redshift
#
# Roles that belong to ONE service (Firehose, MWAA, Redshift, flow logs) live in
# that service's module instead, so the module is self-contained.
#
# Every policy is rendered with data "aws_iam_policy_document": HCL is validated
# by Terraform, can use loops/conditions, and produces canonical JSON (no
# perpetual diffs from whitespace or key order like hand-written JSON).
# -----------------------------------------------------------------------------

data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}
data "aws_region" "current" {}

locals {
  account_id = data.aws_caller_identity.current.account_id
  partition  = data.aws_partition.current.partition
  region     = data.aws_region.current.name

  glue_arn_base = "arn:${local.partition}:glue:${local.region}:${local.account_id}"

  # Catalog -> database -> table ARNs: Glue authorizes on all three levels.
  glue_catalog_resources = concat(
    ["${local.glue_arn_base}:catalog"],
    [for db in var.glue_database_names : "${local.glue_arn_base}:database/${db}"],
    [for db in var.glue_database_names : "${local.glue_arn_base}:table/${db}/*"],
  )

  readable_by_analysts = [var.bucket_arns["curated"], var.bucket_arns["analytics"]]
}

# =============================== Glue role ===================================

data "aws_iam_policy_document" "glue_assume" {
  statement {
    sid     = "GlueServiceAssume"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["glue.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account_id]
    }
  }
}

data "aws_iam_policy_document" "glue" {
  statement {
    sid       = "ListLakeBuckets"
    actions   = ["s3:ListBucket", "s3:GetBucketLocation"]
    resources = values(var.bucket_arns)
  }

  statement {
    sid       = "ReadRawZone"
    actions   = ["s3:GetObject", "s3:GetObjectVersion"]
    resources = ["${var.bucket_arns["raw"]}/*"]
  }

  statement {
    sid       = "ReadWriteCuratedAndAnalytics"
    actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = [for z in ["curated", "analytics"] : "${var.bucket_arns[z]}/*"]
  }

  statement {
    sid       = "ScriptsAndTempFiles"
    actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = ["${var.bucket_arns["artifacts"]}/glue/*"]
  }

  statement {
    sid = "GlueCatalogReadWrite"
    actions = [
      "glue:GetDatabase", "glue:GetDatabases", "glue:GetTable", "glue:GetTables",
      "glue:CreateTable", "glue:UpdateTable", "glue:GetPartition", "glue:GetPartitions",
      "glue:BatchGetPartition", "glue:CreatePartition", "glue:BatchCreatePartition",
      "glue:UpdatePartition", "glue:GetUserDefinedFunctions",
    ]
    resources = local.glue_catalog_resources
  }

  statement {
    sid       = "UsePlatformKey"
    actions   = ["kms:Decrypt", "kms:Encrypt", "kms:GenerateDataKey", "kms:DescribeKey"]
    resources = [var.kms_key_arn]
  }

  statement {
    sid = "GlueLogs"
    actions = [
      "logs:CreateLogGroup", "logs:CreateLogStream", "logs:PutLogEvents",
      "logs:AssociateKmsKey",
    ]
    resources = ["arn:${local.partition}:logs:${local.region}:${local.account_id}:log-group:/aws-glue/*"]
  }

  # PutMetricData does not support resource-level permissions, so we scope it
  # with a condition on the metric namespace instead.
  statement {
    sid       = "GlueMetricsOnly"
    actions   = ["cloudwatch:PutMetricData"]
    resources = ["*"]

    condition {
      test     = "StringEquals"
      variable = "cloudwatch:namespace"
      values   = ["Glue"]
    }
  }
}

resource "aws_iam_role" "glue" {
  name                 = "${var.name_prefix}-glue"
  path                 = var.iam_path
  description          = "Glue crawlers and Spark jobs of the data platform"
  assume_role_policy   = data.aws_iam_policy_document.glue_assume.json
  permissions_boundary = var.permissions_boundary_arn
  max_session_duration = 3600
  tags                 = var.tags
}

resource "aws_iam_policy" "glue" {
  name        = "${var.name_prefix}-glue"
  path        = var.iam_path
  description = "Least-privilege access for Glue crawlers and jobs"
  policy      = data.aws_iam_policy_document.glue.json
  tags        = var.tags
}

resource "aws_iam_role_policy_attachment" "glue" {
  role       = aws_iam_role.glue.name
  policy_arn = aws_iam_policy.glue.arn
}

# =============================== Lambda role =================================

data "aws_iam_policy_document" "lambda_assume" {
  statement {
    sid     = "LambdaServiceAssume"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

data "aws_iam_policy_document" "lambda" {
  statement {
    sid       = "WriteLandingOnly"
    actions   = ["s3:PutObject"]
    resources = ["${var.bucket_arns["raw"]}/${var.raw_landing_prefix}*"]
  }

  statement {
    sid       = "EncryptWithPlatformKey"
    actions   = ["kms:GenerateDataKey", "kms:Encrypt"]
    resources = [var.kms_key_arn]
  }

  statement {
    sid       = "OwnLogGroups"
    actions   = ["logs:CreateLogGroup", "logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["arn:${local.partition}:logs:${local.region}:${local.account_id}:log-group:/aws/lambda/${var.name_prefix}-*"]
  }
}

resource "aws_iam_role" "lambda" {
  count = var.create_lambda_role ? 1 : 0

  name                 = "${var.name_prefix}-ingest-lambda"
  path                 = var.iam_path
  description          = "Ingestion Lambda functions (write raw/landing only)"
  assume_role_policy   = data.aws_iam_policy_document.lambda_assume.json
  permissions_boundary = var.permissions_boundary_arn
  tags                 = var.tags
}

resource "aws_iam_role_policy" "lambda" {
  count = var.create_lambda_role ? 1 : 0

  name   = "ingest-least-privilege"
  role   = aws_iam_role.lambda[0].id
  policy = data.aws_iam_policy_document.lambda.json
}

# =============================== Analyst role ================================

data "aws_iam_policy_document" "analyst_assume" {
  statement {
    sid     = "TrustedHumansAssume"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "AWS"
      identifiers = length(var.analyst_trusted_principal_arns) > 0 ? var.analyst_trusted_principal_arns : ["arn:${local.partition}:iam::${local.account_id}:root"]
    }

    dynamic "condition" {
      for_each = var.require_mfa_for_analysts ? [1] : []

      content {
        test     = "Bool"
        variable = "aws:MultiFactorAuthPresent"
        values   = ["true"]
      }
    }
  }
}

data "aws_iam_policy_document" "analyst" {
  statement {
    sid       = "ListReadableBuckets"
    actions   = ["s3:ListBucket", "s3:GetBucketLocation"]
    resources = local.readable_by_analysts
  }

  statement {
    sid       = "ReadCuratedAndAnalytics"
    actions   = ["s3:GetObject"]
    resources = [for b in local.readable_by_analysts : "${b}/*"]
  }

  statement {
    sid       = "WriteAthenaResults"
    actions   = ["s3:PutObject", "s3:AbortMultipartUpload"]
    resources = ["${var.bucket_arns["analytics"]}/athena-results/*"]
  }

  statement {
    sid = "ReadCatalog"
    actions = [
      "glue:GetDatabase", "glue:GetDatabases", "glue:GetTable", "glue:GetTables",
      "glue:GetPartition", "glue:GetPartitions", "glue:BatchGetPartition",
    ]
    resources = local.glue_catalog_resources
  }

  statement {
    sid       = "DecryptLakeData"
    actions   = ["kms:Decrypt", "kms:GenerateDataKey", "kms:DescribeKey"]
    resources = [var.kms_key_arn]
  }

  dynamic "statement" {
    for_each = var.athena_workgroup_name == null ? [] : [var.athena_workgroup_name]

    content {
      sid = "QueryWithAthenaWorkgroup"
      actions = [
        "athena:StartQueryExecution", "athena:StopQueryExecution", "athena:GetQueryExecution",
        "athena:GetQueryResults", "athena:GetWorkGroup", "athena:ListQueryExecutions",
      ]
      resources = ["arn:${local.partition}:athena:${local.region}:${local.account_id}:workgroup/${statement.value}"]
    }
  }

  dynamic "statement" {
    for_each = var.redshift_workgroup_arn == null ? [] : [var.redshift_workgroup_arn]

    content {
      sid       = "RedshiftTemporaryCredentials"
      actions   = ["redshift-serverless:GetCredentials"]
      resources = [statement.value]
    }
  }
}

resource "aws_iam_role" "analyst" {
  count = length(var.analyst_trusted_principal_arns) > 0 ? 1 : 0

  name                 = "${var.name_prefix}-analyst"
  path                 = var.iam_path
  description          = "Read-only analytics access for humans"
  assume_role_policy   = data.aws_iam_policy_document.analyst_assume.json
  permissions_boundary = var.permissions_boundary_arn
  max_session_duration = 14400 # 4 hours
  tags                 = var.tags
}

resource "aws_iam_policy" "analyst" {
  count = length(var.analyst_trusted_principal_arns) > 0 ? 1 : 0

  name        = "${var.name_prefix}-analyst"
  path        = var.iam_path
  description = "Query curated and analytics zones"
  policy      = data.aws_iam_policy_document.analyst.json
  tags        = var.tags
}

resource "aws_iam_role_policy_attachment" "analyst" {
  count = length(var.analyst_trusted_principal_arns) > 0 ? 1 : 0

  role       = aws_iam_role.analyst[0].name
  policy_arn = aws_iam_policy.analyst[0].arn
}
