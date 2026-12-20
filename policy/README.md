# Policy as code

| Path | Tool | Checks |
|---|---|---|
| `opa/*.rego` | Conftest / OPA | the JSON **plan** (what will really change) |
| `../.checkov.yaml` | Checkov | the HCL **source** (1,000+ built-in rules) |
| `../.tflint.hcl` | TFLint | HCL style + AWS provider rules (invalid types...) |
| `../src/tfguard` | Python | repo conventions + plan rules mirrored from Rego |

```
terraform -chdir=terraform/environments/dev show -json tfplan > plan.json
conftest test plan.json --policy policy/opa     # deny = fail, warn = print
conftest verify --policy policy/opa             # run policy unit tests
```
Rule IDs: S3-00x (buckets), TAG-00x (tags), IAM-00x (IAM), SEC-00x (services).
