# terraform -chdir=terraform/bootstrap apply -var-file=dev.tfvars
environment       = "dev"
account_id        = "111111111111"
aws_region        = "eu-west-1"
github_repository = "your-org/terraform-data-infrastructure"
