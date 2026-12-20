# Child modules declare the MINIMUM versions they need and an upper bound on the
# major version. Root modules (environments/*) pin tighter with "~>".
# Terraform >= 1.7 is required because the module tests use mock_provider.
terraform {
  required_version = ">= 1.7.0, < 2.0.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.40.0, < 6.0.0"
    }
  }
}
