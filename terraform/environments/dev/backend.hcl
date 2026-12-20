# Backend settings for `terraform init -backend-config=backend.hcl`.
# Created once per AWS account by terraform/bootstrap. Replace the placeholders.
bucket         = "fernwood-tfstate-111111111111-eu-west-1"
key            = "data-platform/dev/terraform.tfstate"
region         = "eu-west-1"
dynamodb_table = "fernwood-tfstate-locks"
encrypt        = true
kms_key_id     = "alias/fernwood-tfstate"
