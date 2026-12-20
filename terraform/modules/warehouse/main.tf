# -----------------------------------------------------------------------------
# Warehouse module: Redshift Serverless (namespace = storage, workgroup = compute).
#
# Secrets handling: manage_admin_password = true makes AWS generate the admin
# password and keep it in Secrets Manager (encrypted with our CMK). The password
# never appears in .tf files, tfvars, CI logs or Terraform state - only the
# secret ARN does.
# -----------------------------------------------------------------------------

data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}
data "aws_region" "current" {}

locals {
  glue_arn_base = "arn:${data.aws_partition.current.partition}:glue:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}"
}

# ---------------------------- Role for COPY / Spectrum ----------------------

data "aws_iam_policy_document" "redshift_assume" {
  statement {
    sid     = "RedshiftAssume"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["redshift.amazonaws.com", "redshift-serverless.amazonaws.com"]
    }
  }
}

data "aws_iam_policy_document" "redshift" {
  statement {
    sid       = "ListLakeBuckets"
    actions   = ["s3:ListBucket", "s3:GetBucketLocation"]
    resources = var.readable_bucket_arns
  }

  statement {
    sid       = "ReadLakeObjects"
    actions   = ["s3:GetObject"]
    resources = [for b in var.readable_bucket_arns : "${b}/*"]
  }

  statement {
    sid       = "DecryptLakeObjects"
    actions   = ["kms:Decrypt", "kms:DescribeKey"]
    resources = [var.kms_key_arn]
  }

  dynamic "statement" {
    for_each = length(var.glue_database_names) > 0 ? [1] : []

    content {
      sid = "SpectrumCatalogRead"
      actions = [
        "glue:GetDatabase", "glue:GetDatabases", "glue:GetTable", "glue:GetTables",
        "glue:GetPartition", "glue:GetPartitions", "glue:BatchGetPartition",
      ]
      resources = concat(
        ["${local.glue_arn_base}:catalog"],
        [for db in var.glue_database_names : "${local.glue_arn_base}:database/${db}"],
        [for db in var.glue_database_names : "${local.glue_arn_base}:table/${db}/*"],
      )
    }
  }
}

resource "aws_iam_role" "redshift" {
  name               = "${var.name_prefix}-redshift"
  path               = var.iam_path
  assume_role_policy = data.aws_iam_policy_document.redshift_assume.json
  tags               = var.tags
}

resource "aws_iam_role_policy" "redshift" {
  name   = "lake-read"
  role   = aws_iam_role.redshift.id
  policy = data.aws_iam_policy_document.redshift.json
}

# ---------------------------- Network ----------------------------------------

resource "aws_security_group" "workgroup" {
  name_prefix = "${var.name_prefix}-redshift-"
  description = "Redshift Serverless workgroup"
  vpc_id      = var.vpc_id
  tags        = merge(var.tags, { Name = "${var.name_prefix}-redshift" })

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_vpc_security_group_ingress_rule" "sql_clients" {
  for_each = toset(var.allowed_cidr_blocks)

  security_group_id = aws_security_group.workgroup.id
  description       = "SQL clients from ${each.value}"
  cidr_ipv4         = each.value
  from_port         = 5439
  to_port           = 5439
  ip_protocol       = "tcp"
}

# With enhanced VPC routing, COPY/UNLOAD traffic must be allowed to reach S3
# through the gateway endpoint: egress to the S3 prefix list on 443.
resource "aws_vpc_security_group_egress_rule" "s3_https" {
  security_group_id = aws_security_group.workgroup.id
  description       = "HTTPS to S3 through the gateway endpoint"
  prefix_list_id    = var.s3_prefix_list_id
  from_port         = 443
  to_port           = 443
  ip_protocol       = "tcp"
}

# ---------------------------- Namespace + workgroup --------------------------

resource "aws_redshiftserverless_namespace" "this" {
  namespace_name = "${var.name_prefix}-ns"
  db_name        = var.db_name
  admin_username = var.admin_username

  # No admin_user_password anywhere: AWS generates and rotates it.
  manage_admin_password            = true
  admin_password_secret_kms_key_id = var.kms_key_arn

  kms_key_id           = var.kms_key_arn
  iam_roles            = [aws_iam_role.redshift.arn]
  default_iam_role_arn = aws_iam_role.redshift.arn
  log_exports          = var.log_exports

  tags = var.tags
}

resource "aws_redshiftserverless_workgroup" "this" {
  namespace_name       = aws_redshiftserverless_namespace.this.namespace_name
  workgroup_name       = "${var.name_prefix}-wg"
  base_capacity        = var.base_capacity
  publicly_accessible  = false
  enhanced_vpc_routing = true
  subnet_ids           = var.subnet_ids
  security_group_ids   = [aws_security_group.workgroup.id]

  dynamic "config_parameter" {
    for_each = var.config_parameters

    content {
      parameter_key   = config_parameter.key
      parameter_value = config_parameter.value
    }
  }

  tags = var.tags
}

resource "aws_redshiftserverless_usage_limit" "compute" {
  count = var.usage_limit_rpu_hours == null ? 0 : 1

  resource_arn  = aws_redshiftserverless_workgroup.this.arn
  usage_type    = "serverless-compute"
  amount        = var.usage_limit_rpu_hours
  period        = "daily"
  breach_action = var.usage_limit_breach_action
}
