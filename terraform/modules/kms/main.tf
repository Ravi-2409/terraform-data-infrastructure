# -----------------------------------------------------------------------------
# KMS module: one customer managed key (CMK) + alias.
#
# Why a CMK instead of the AWS managed key (aws/s3)?
#   * You control the key policy (who can decrypt), so an S3 permission alone is
#     not enough to read data: the reader ALSO needs kms:Decrypt on this key.
#   * CloudTrail logs every use of the key (audit trail for regulators).
#   * You can disable the key in an emergency ("crypto-shredding").
# -----------------------------------------------------------------------------

data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}

locals {
  account_root_arn = "arn:${data.aws_partition.current.partition}:iam::${data.aws_caller_identity.current.account_id}:root"

  # Actions a "user" of the key needs. Kept in one place so the policy stays readable.
  key_usage_actions = [
    "kms:Encrypt",
    "kms:Decrypt",
    "kms:ReEncrypt*",
    "kms:GenerateDataKey*",
    "kms:DescribeKey",
  ]
}

data "aws_iam_policy_document" "key" {
  # This document is a KMS *key policy*, not an identity policy: in a key policy
  # Resource "*" means "this key only", so these IAM wildcard checks do not apply.
  # checkov:skip=CKV_AWS_109:Key policy - Resource "*" is scoped to this key by AWS
  # checkov:skip=CKV_AWS_111:Key policy - Resource "*" is scoped to this key by AWS
  # checkov:skip=CKV_AWS_356:Key policy - Resource "*" is scoped to this key by AWS
  # Statement 1: delegate to IAM in this account. Without it a key can become
  # unmanageable (nobody can change its policy) - AWS calls this the
  # "default key policy" and strongly recommends keeping it.
  statement {
    sid       = "EnableIamPoliciesInThisAccount"
    effect    = "Allow"
    actions   = ["kms:*"]
    resources = ["*"]

    principals {
      type        = "AWS"
      identifiers = [local.account_root_arn]
    }
  }

  # Optional statements are generated with dynamic blocks: when the list is
  # empty, the statement simply does not exist in the rendered JSON.
  dynamic "statement" {
    for_each = length(var.key_administrator_arns) > 0 ? [1] : []

    content {
      sid    = "AllowKeyAdministration"
      effect = "Allow"
      actions = [
        "kms:Create*", "kms:Describe*", "kms:Enable*", "kms:List*", "kms:Put*",
        "kms:Update*", "kms:Revoke*", "kms:Disable*", "kms:Get*", "kms:Delete*",
        "kms:TagResource", "kms:UntagResource", "kms:ScheduleKeyDeletion",
        "kms:CancelKeyDeletion",
      ]
      resources = ["*"]

      principals {
        type        = "AWS"
        identifiers = var.key_administrator_arns
      }
    }
  }

  dynamic "statement" {
    for_each = length(var.key_user_arns) > 0 ? [1] : []

    content {
      sid       = "AllowKeyUsage"
      effect    = "Allow"
      actions   = local.key_usage_actions
      resources = ["*"]

      principals {
        type        = "AWS"
        identifiers = var.key_user_arns
      }
    }
  }

  # AWS services (CloudWatch Logs, Firehose, SNS publishers...) that encrypt on
  # our behalf. aws:SourceAccount protects against the "confused deputy"
  # problem: the service may only use the key for resources in THIS account.
  dynamic "statement" {
    for_each = length(var.service_principals) > 0 ? [1] : []

    content {
      sid       = "AllowAwsServicesInThisAccount"
      effect    = "Allow"
      actions   = concat(local.key_usage_actions, ["kms:CreateGrant"])
      resources = ["*"]

      principals {
        type        = "Service"
        identifiers = var.service_principals
      }

      dynamic "condition" {
        for_each = var.restrict_services_to_source_account ? [1] : []

        content {
          test     = "StringEquals"
          variable = "aws:SourceAccount"
          values   = [data.aws_caller_identity.current.account_id]
        }
      }
    }
  }
}

resource "aws_kms_key" "this" {
  description              = var.description
  key_usage                = "ENCRYPT_DECRYPT"
  customer_master_key_spec = "SYMMETRIC_DEFAULT"
  deletion_window_in_days  = var.deletion_window_in_days
  enable_key_rotation      = true # yearly automatic rotation of the key material
  multi_region             = false
  policy                   = data.aws_iam_policy_document.key.json

  tags = merge(var.tags, { Name = var.name })
}

resource "aws_kms_alias" "this" {
  name          = "alias/${var.name}"
  target_key_id = aws_kms_key.this.key_id
}
