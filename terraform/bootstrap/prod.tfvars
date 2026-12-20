# terraform -chdir=terraform/bootstrap apply -var-file=prod.tfvars  (with prod credentials)
environment       = "prod"
account_id        = "222222222222"
aws_region        = "eu-west-1"
github_repository = "your-org/terraform-data-infrastructure"
