# The bootstrap stack creates the remote state backend itself, so it cannot
# store ITS state there on the first run (chicken-and-egg). It starts with
# local state; after the first apply you may migrate it:
#   1. uncomment the backend block below and fill bootstrap.backend.hcl
#   2. terraform init -migrate-state -backend-config=bootstrap.backend.hcl
terraform {
  required_version = ">= 1.7.0, < 2.0.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.70"
    }
  }

  # backend "s3" {}
}
