# Run with:  cd terraform/modules/data_lake && terraform init -backend=false && terraform test
#
# These tests prove the security guard rails exist for EVERY zone, without an
# AWS account. They complement policy/opa (which checks a real plan in CI).

mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = {
      json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}"
    }
  }
}

variables {
  bucket_prefix = "unit-test-123456789012"
  kms_key_arn   = "arn:aws:kms:eu-west-1:123456789012:key/11111111-2222-3333-4444-555555555555"
}

run "default_zones_are_created" {
  command = apply

  assert {
    condition     = toset(keys(aws_s3_bucket.this)) == toset(["raw", "curated", "analytics"])
    error_message = "Default zones must be raw, curated and analytics."
  }

  assert {
    condition     = aws_s3_bucket.this["raw"].bucket == "unit-test-123456789012-raw"
    error_message = "Bucket names must be <prefix>-<zone>."
  }
}

run "every_bucket_blocks_public_access" {
  command = apply

  assert {
    condition = alltrue([
      for pab in values(aws_s3_bucket_public_access_block.this) :
      pab.block_public_acls && pab.block_public_policy && pab.ignore_public_acls && pab.restrict_public_buckets
    ])
    error_message = "All four public access block flags must be true for every bucket."
  }

  assert {
    condition     = length(aws_s3_bucket_public_access_block.this) == length(aws_s3_bucket.this)
    error_message = "Every bucket needs a public access block."
  }
}

run "every_bucket_uses_sse_kms_with_our_key" {
  command = apply

  assert {
    condition = alltrue(flatten([
      for cfg in values(aws_s3_bucket_server_side_encryption_configuration.this) : [
        for r in cfg.rule : [
          for d in r.apply_server_side_encryption_by_default :
          d.sse_algorithm == "aws:kms" && d.kms_master_key_id == var.kms_key_arn
        ]
      ]
    ]))
    error_message = "Every bucket must default to SSE-KMS with the platform key."
  }
}

run "versioning_on_by_default" {
  command = apply

  assert {
    condition = alltrue(flatten([
      for v in values(aws_s3_bucket_versioning.this) : [
        for c in v.versioning_configuration : c.status == "Enabled"
      ]
    ]))
    error_message = "Versioning must be enabled unless a zone opts out."
  }
}

run "rejects_invalid_zone_name" {
  command = plan

  variables {
    zones = {
      "Raw_Zone" = { description = "bad name" }
    }
  }

  expect_failures = [var.zones]
}

run "rejects_too_early_ia_transition" {
  command = plan

  variables {
    zones = {
      raw = {
        description = "IA after 7 days is not allowed by S3"
        transitions = [{ days = 7, storage_class = "STANDARD_IA" }]
      }
    }
  }

  expect_failures = [var.zones]
}
