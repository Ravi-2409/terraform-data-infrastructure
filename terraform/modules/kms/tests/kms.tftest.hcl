# Run with:  cd terraform/modules/kms && terraform init -backend=false && terraform test
#
# mock_provider (Terraform >= 1.7) replaces the real AWS provider: no credentials,
# no API calls, no cost. Computed attributes get fake values; we override the ones
# the module reads so the rendered strings look realistic.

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

  mock_data "aws_iam_policy_document" {
    defaults = {
      json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}"
    }
  }
}

variables {
  name               = "unit-test-data"
  service_principals = ["logs.eu-west-1.amazonaws.com"]
}

run "key_has_rotation_and_alias" {
  command = apply

  assert {
    condition     = aws_kms_key.this.enable_key_rotation == true
    error_message = "Key rotation must always be enabled."
  }

  assert {
    condition     = aws_kms_alias.this.name == "alias/unit-test-data"
    error_message = "Alias must be alias/<name>."
  }

  assert {
    condition     = aws_kms_key.this.deletion_window_in_days == 30
    error_message = "Default deletion window should be the safest value (30 days)."
  }
}

run "rejects_short_deletion_window" {
  command = plan

  variables {
    deletion_window_in_days = 3
  }

  expect_failures = [var.deletion_window_in_days]
}

run "rejects_reserved_alias_prefix" {
  command = plan

  variables {
    name = "aws/s3"
  }

  expect_failures = [var.name]
}
