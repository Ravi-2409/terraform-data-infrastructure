# Run with:  cd terraform/modules/networking && terraform init -backend=false && terraform test

mock_provider "aws" {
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

  # The mock provider fills computed attributes with random strings, but
  # aws_flow_log validates log_destination and iam_role_arn as real ARNs.
  mock_resource "aws_cloudwatch_log_group" {
    defaults = {
      arn = "arn:aws:logs:eu-west-1:123456789012:log-group:/aws/vpc/unit-test-flow-logs"
    }
  }

  mock_resource "aws_iam_role" {
    defaults = {
      arn = "arn:aws:iam::123456789012:role/unit-test-vpc-flow-logs"
    }
  }
}

variables {
  name_prefix        = "unit-test"
  vpc_cidr           = "10.20.0.0/16"
  availability_zones = ["eu-west-1a", "eu-west-1b", "eu-west-1c"]
}

run "private_only_by_default" {
  command = apply

  assert {
    condition     = length(aws_subnet.private) == 3
    error_message = "Expected one private subnet per AZ."
  }

  assert {
    condition     = length(aws_nat_gateway.this) == 0 && length(aws_subnet.public) == 0
    error_message = "NAT and public subnets must be off by default (cost + attack surface)."
  }

  assert {
    condition     = aws_subnet.private["eu-west-1b"].cidr_block == "10.20.16.0/20"
    error_message = "Subnet CIDRs must be derived deterministically with cidrsubnet()."
  }

  assert {
    condition     = aws_vpc_endpoint.s3.vpc_endpoint_type == "Gateway"
    error_message = "S3 must be reached through the free gateway endpoint."
  }
}

run "single_nat_for_dev" {
  command = apply

  variables {
    enable_nat_gateway = true
    single_nat_gateway = true
  }

  assert {
    condition     = length(aws_nat_gateway.this) == 1
    error_message = "single_nat_gateway = true must create exactly one NAT gateway."
  }

  assert {
    condition     = length(aws_route.private_nat) == 3
    error_message = "Every private route table needs a default route to the NAT."
  }
}

run "nat_per_az_for_prod" {
  command = apply

  variables {
    enable_nat_gateway = true
    single_nat_gateway = false
  }

  assert {
    condition     = length(aws_nat_gateway.this) == 3
    error_message = "single_nat_gateway = false must create one NAT per AZ."
  }
}

run "rejects_tiny_vpc" {
  command = plan

  variables {
    vpc_cidr = "10.20.0.0/26"
  }

  expect_failures = [var.vpc_cidr]
}
