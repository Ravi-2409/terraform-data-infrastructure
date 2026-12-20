# Backend settings for `terraform init -backend-config=backend.hcl`.
# Prod state lives in the PROD account's state bucket (created by bootstrap
# in that account), so dev credentials can never read or lock prod state.
bucket         = "fernwood-tfstate-222222222222-eu-west-1"
key            = "data-platform/prod/terraform.tfstate"
region         = "eu-west-1"
dynamodb_table = "fernwood-tfstate-locks"
encrypt        = true
kms_key_id     = "alias/fernwood-tfstate"
