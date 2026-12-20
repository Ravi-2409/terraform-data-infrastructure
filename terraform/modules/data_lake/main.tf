# -----------------------------------------------------------------------------
# Data lake module: one S3 bucket per zone (raw / curated / analytics / ...).
#
# Since AWS provider v4, a bucket's settings are separate resources. Every
# bucket created here ALWAYS gets the same "companion" resources, all keyed by
# the zone name with for_each:
#
#   aws_s3_bucket.this[zone]
#     +-- aws_s3_bucket_ownership_controls.this[zone]   (ACLs disabled)
#     +-- aws_s3_bucket_public_access_block.this[zone]  (all four flags true)
#     +-- aws_s3_bucket_versioning.this[zone]
#     +-- aws_s3_bucket_server_side_encryption_configuration.this[zone] (SSE-KMS)
#     +-- aws_s3_bucket_lifecycle_configuration.this[zone]
#     +-- aws_s3_bucket_policy.this[zone]               (TLS-only, right key)
#
# The policy-as-code checks (policy/opa and src/tfguard) rely on this
# naming convention to prove that no bucket is missing a guard rail.
# -----------------------------------------------------------------------------

resource "aws_s3_bucket" "this" {
  for_each = var.zones

  bucket        = "${var.bucket_prefix}-${each.key}"
  force_destroy = var.force_destroy

  tags = merge(var.tags, {
    Name     = "${var.bucket_prefix}-${each.key}"
    LakeZone = each.key
  })
}

resource "aws_s3_bucket_ownership_controls" "this" {
  for_each = aws_s3_bucket.this

  bucket = each.value.id

  rule {
    object_ownership = "BucketOwnerEnforced" # disables ACLs entirely
  }
}

resource "aws_s3_bucket_public_access_block" "this" {
  for_each = aws_s3_bucket.this

  bucket                  = each.value.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_versioning" "this" {
  for_each = aws_s3_bucket.this

  bucket = each.value.id

  versioning_configuration {
    status = var.zones[each.key].versioning_enabled ? "Enabled" : "Suspended"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "this" {
  for_each = aws_s3_bucket.this

  bucket = each.value.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = "aws:kms"
      kms_master_key_id = var.kms_key_arn
    }

    # S3 Bucket Keys cut KMS request costs by up to 99% for busy buckets.
    bucket_key_enabled = true
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "this" {
  for_each = aws_s3_bucket.this

  bucket = each.value.id

  rule {
    id     = "${each.key}-tiering-and-retention"
    status = "Enabled"

    filter {} # applies to every object in the bucket

    dynamic "transition" {
      for_each = var.zones[each.key].transitions

      content {
        days          = transition.value.days
        storage_class = transition.value.storage_class
      }
    }

    dynamic "expiration" {
      for_each = var.zones[each.key].expiration_days == null ? [] : [var.zones[each.key].expiration_days]

      content {
        days = expiration.value
      }
    }

    noncurrent_version_expiration {
      noncurrent_days = var.zones[each.key].noncurrent_expiration_days
    }

    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }

  # Lifecycle rules on a versioned bucket must be created after versioning.
  depends_on = [aws_s3_bucket_versioning.this]
}

data "aws_iam_policy_document" "bucket" {
  for_each = aws_s3_bucket.this

  statement {
    sid       = "DenyInsecureTransport"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [each.value.arn, "${each.value.arn}/*"]

    principals {
      type        = "*"
      identifiers = ["*"]
    }

    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }

  statement {
    sid       = "DenyOutdatedTls"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [each.value.arn, "${each.value.arn}/*"]

    principals {
      type        = "*"
      identifiers = ["*"]
    }

    condition {
      test     = "NumericLessThan"
      variable = "s3:TlsVersion"
      values   = ["1.2"]
    }
  }

  # If a client explicitly asks for another encryption type (e.g. AES256),
  # refuse it. Requests without the header get the bucket default (SSE-KMS).
  statement {
    sid       = "DenyNonKmsEncryptionHeader"
    effect    = "Deny"
    actions   = ["s3:PutObject"]
    resources = ["${each.value.arn}/*"]

    principals {
      type        = "*"
      identifiers = ["*"]
    }

    condition {
      test     = "StringNotEqualsIfExists"
      variable = "s3:x-amz-server-side-encryption"
      values   = ["aws:kms"]
    }
  }

  statement {
    sid       = "DenyForeignKmsKey"
    effect    = "Deny"
    actions   = ["s3:PutObject"]
    resources = ["${each.value.arn}/*"]

    principals {
      type        = "*"
      identifiers = ["*"]
    }

    condition {
      test     = "StringNotEqualsIfExists"
      variable = "s3:x-amz-server-side-encryption-aws-kms-key-id"
      values   = [var.kms_key_arn]
    }
  }
}

resource "aws_s3_bucket_policy" "this" {
  for_each = aws_s3_bucket.this

  bucket = each.value.id
  policy = data.aws_iam_policy_document.bucket[each.key].json

  # PutBucketPolicy can race with the public access block on a new bucket.
  depends_on = [aws_s3_bucket_public_access_block.this]
}
