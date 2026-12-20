# Run with:  cd terraform/modules/warehouse && terraform init -backend=false && terraform test

mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = {
      account_id = "123456789012"
    }
  }

  mock_data "aws_partition" {
    defaults = {
      partition = "aws"
    }
  }

  mock_data "aws_region" {
    defaults = {
      name = "eu-west-1"
    }
  }

  mock_data "aws_iam_policy_document" {
    defaults = {
      json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}"
    }
  }

  # The mock provider fills computed attributes with random strings, but the
  # Redshift namespace and usage limit validate these inputs as real ARNs.
  mock_resource "aws_iam_role" {
    defaults = {
      arn = "arn:aws:iam::123456789012:role/unit-test-redshift"
    }
  }

  mock_resource "aws_redshiftserverless_workgroup" {
    defaults = {
      arn = "arn:aws:redshift-serverless:eu-west-1:123456789012:workgroup/11111111-2222-3333-4444-555555555555"
    }
  }
}

variables {
  name_prefix          = "unit-test"
  kms_key_arn          = "arn:aws:kms:eu-west-1:123456789012:key/11111111-2222-3333-4444-555555555555"
  vpc_id               = "vpc-0123456789abcdef0"
  subnet_ids           = ["subnet-a", "subnet-b", "subnet-c"]
  s3_prefix_list_id    = "pl-6da54004"
  readable_bucket_arns = ["arn:aws:s3:::unit-test-curated"]
}

run "no_plaintext_password_and_private" {
  command = apply

  assert {
    condition     = aws_redshiftserverless_namespace.this.manage_admin_password == true
    error_message = "The admin password must be managed by AWS Secrets Manager."
  }

  assert {
    condition     = aws_redshiftserverless_namespace.this.admin_user_password == null
    error_message = "No plaintext admin password may be configured."
  }

  assert {
    condition     = aws_redshiftserverless_workgroup.this.publicly_accessible == false
    error_message = "The workgroup must not be publicly accessible."
  }

  assert {
    condition     = length(aws_redshiftserverless_usage_limit.compute) == 1
    error_message = "A daily usage limit must exist by default (cost guard rail)."
  }
}

run "usage_limit_can_be_disabled" {
  command = apply

  variables {
    usage_limit_rpu_hours = null
  }

  assert {
    condition     = length(aws_redshiftserverless_usage_limit.compute) == 0
    error_message = "usage_limit_rpu_hours = null must remove the usage limit."
  }
}

run "rejects_bad_capacity" {
  command = plan

  variables {
    base_capacity = 12
  }

  expect_failures = [var.base_capacity]
}
