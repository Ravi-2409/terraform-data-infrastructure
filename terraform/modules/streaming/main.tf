# -----------------------------------------------------------------------------
# Streaming module: near-real-time ingestion into the raw zone.
#
#   producers --PutRecordBatch--> Firehose --(buffer 64MB / 300s, gzip)--> S3 raw
#                                     |
#                                     +--> errors/ prefix + CloudWatch logs
#
# Firehose is fully managed (no shards, no consumers to run). When the team
# needs replay, many consumers or Kafka APIs, flip enable_msk_serverless.
# -----------------------------------------------------------------------------

data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

locals {
  stream_name = "${var.name_prefix}-transactions"
}

resource "aws_cloudwatch_log_group" "firehose" {
  name              = "/aws/kinesisfirehose/${local.stream_name}"
  retention_in_days = var.log_retention_days
  kms_key_id        = var.kms_key_arn
  tags              = var.tags
}

resource "aws_cloudwatch_log_stream" "firehose_s3" {
  name           = "S3Delivery"
  log_group_name = aws_cloudwatch_log_group.firehose.name
}

# ---------------------------- Firehose role ----------------------------------

data "aws_iam_policy_document" "firehose_assume" {
  statement {
    sid     = "FirehoseAssume"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["firehose.amazonaws.com"]
    }

    # AWS-recommended confused-deputy protection for Firehose.
    condition {
      test     = "StringEquals"
      variable = "sts:ExternalId"
      values   = [data.aws_caller_identity.current.account_id]
    }
  }
}

data "aws_iam_policy_document" "firehose" {
  statement {
    sid = "DeliverToRawBucket"
    actions = [
      "s3:AbortMultipartUpload", "s3:GetBucketLocation", "s3:GetObject",
      "s3:ListBucket", "s3:ListBucketMultipartUploads", "s3:PutObject",
    ]
    resources = [var.raw_bucket_arn, "${var.raw_bucket_arn}/*"]
  }

  statement {
    sid       = "EncryptObjectsViaS3"
    actions   = ["kms:Decrypt", "kms:GenerateDataKey"]
    resources = [var.kms_key_arn]

    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values   = ["s3.${data.aws_region.current.name}.amazonaws.com"]
    }
  }

  statement {
    sid       = "WriteDeliveryErrors"
    actions   = ["logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.firehose.arn}:*"]
  }
}

resource "aws_iam_role" "firehose" {
  name               = "${local.stream_name}-firehose"
  path               = var.iam_path
  assume_role_policy = data.aws_iam_policy_document.firehose_assume.json
  tags               = var.tags
}

resource "aws_iam_role_policy" "firehose" {
  name   = "deliver-to-raw"
  role   = aws_iam_role.firehose.id
  policy = data.aws_iam_policy_document.firehose.json
}

# ---------------------------- Delivery stream --------------------------------

resource "aws_kinesis_firehose_delivery_stream" "transactions" {
  name        = local.stream_name
  destination = "extended_s3"

  server_side_encryption {
    enabled  = true
    key_type = "CUSTOMER_MANAGED_CMK"
    key_arn  = var.kms_key_arn
  }

  extended_s3_configuration {
    role_arn   = aws_iam_role.firehose.arn
    bucket_arn = var.raw_bucket_arn

    # Hive-style partition folder so the Glue crawler creates an
    # "ingest_date" partition column automatically. !{...} is a Firehose
    # expression, not Terraform interpolation.
    prefix              = "${var.s3_prefix}ingest_date=!{timestamp:yyyy-MM-dd}/"
    error_output_prefix = "errors/transactions/!{firehose:error-output-type}/ingest_date=!{timestamp:yyyy-MM-dd}/"

    buffering_size     = var.buffering_size_mb
    buffering_interval = var.buffering_interval_seconds
    compression_format = "GZIP"
    kms_key_arn        = var.kms_key_arn

    cloudwatch_logging_options {
      enabled         = true
      log_group_name  = aws_cloudwatch_log_group.firehose.name
      log_stream_name = aws_cloudwatch_log_stream.firehose_s3.name
    }
  }

  tags = var.tags

  # The role policy must exist before Firehose validates access to the bucket.
  depends_on = [aws_iam_role_policy.firehose]
}

# ---------------------------- MSK Serverless (feature flag) ------------------

resource "aws_security_group" "msk" {
  # checkov:skip=CKV2_AWS_5:Attached to aws_msk_serverless_cluster.this, which the check does not recognise
  count = var.enable_msk_serverless ? 1 : 0

  name_prefix = "${var.name_prefix}-msk-"
  description = "Kafka clients to MSK Serverless (IAM auth on 9098)"
  vpc_id      = var.vpc_id
  tags        = merge(var.tags, { Name = "${var.name_prefix}-msk" })

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_vpc_security_group_ingress_rule" "msk_clients" {
  for_each = var.enable_msk_serverless ? toset(var.msk_client_cidrs) : toset([])

  security_group_id = aws_security_group.msk[0].id
  description       = "Kafka IAM auth from ${each.value}"
  cidr_ipv4         = each.value
  from_port         = 9098
  to_port           = 9098
  ip_protocol       = "tcp"
}

resource "aws_msk_serverless_cluster" "this" {
  count = var.enable_msk_serverless ? 1 : 0

  cluster_name = "${var.name_prefix}-events"

  vpc_config {
    subnet_ids         = var.subnet_ids
    security_group_ids = [aws_security_group.msk[0].id]
  }

  client_authentication {
    sasl {
      iam {
        enabled = true
      }
    }
  }

  tags = var.tags

  lifecycle {
    precondition {
      condition     = var.vpc_id != null && length(var.subnet_ids) >= 2
      error_message = "MSK Serverless needs vpc_id and at least two subnet_ids."
    }
  }
}
