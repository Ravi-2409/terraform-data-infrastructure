# Bootstrap stack

Run once per AWS account (dev, prod) with admin credentials. It creates the remote
state backend (S3 bucket + DynamoDB lock table + KMS key) and the GitHub OIDC
plan/apply roles.

```
cd terraform/bootstrap
terraform init
terraform workspace select -or-create dev   # one local state per account
terraform apply -var-file=dev.tfvars        # with dev-account credentials
terraform output                            # values for environments/dev/backend.hcl
```

The bootstrap keeps LOCAL state (the bucket does not exist yet on the first run).
This is one of the few places where CLI workspaces are a good fit: the same code,
one small state per account (`terraform.tfstate.d/dev`, `terraform.tfstate.d/prod`).
Keep those files safe (e.g. in a password manager or a separate locked bucket), or
migrate them into the new bucket afterwards with `terraform init -migrate-state`.
