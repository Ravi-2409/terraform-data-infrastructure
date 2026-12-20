provider "aws" {
  region              = var.aws_region
  allowed_account_ids = [var.account_id]

  default_tags {
    tags = {
      Project            = var.project
      Environment        = var.environment
      Owner              = var.owner
      CostCenter         = var.cost_center
      DataClassification = "internal"
      ManagedBy          = "terraform"
      Repository         = var.github_repository
      Stack              = "bootstrap"
    }
  }
}
