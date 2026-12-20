# Root module: pin Terraform and providers tightly. "~> 5.70" allows 5.70.x,
# 5.71, ... but never 6.0 (a major version may contain breaking changes).
# The exact provider build is recorded in .terraform.lock.hcl, which you
# generate with `terraform init` / `terraform providers lock` and COMMIT.
terraform {
  required_version = ">= 1.7.0, < 2.0.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.70"
    }
  }

  # Partial backend configuration: the values live in backend.hcl so the same
  # code can point at different state buckets per account.
  #   terraform init -backend-config=backend.hcl
  backend "s3" {}
}
