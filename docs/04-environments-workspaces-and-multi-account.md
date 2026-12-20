# 04 - Environments: Workspaces vs Directories, and Multi-Account Strategy

Every real platform has at least dev and prod. This doc explains the main ways to
model environments in Terraform, why this repo chose **directory-per-environment with
one AWS account per environment**, and how accounts, state and CI identities fit
together.

## 1. What "an environment" needs

An environment is a full, isolated copy of the platform with its own:

* **State** (so changes to dev cannot touch prod objects),
* **Credentials / account** (so a dev mistake cannot reach prod data),
* **Configuration** (sizes, retention, feature flags),
* **Promotion path** (a change reaches prod only after it worked in dev).

Terraform offers two mechanisms; everything else (Terragrunt, Terraform Cloud
workspaces, Spacelift stacks) builds on them.

## 2. Option A: CLI workspaces

```bash
terraform workspace new dev
terraform workspace select prod
terraform apply -var-file=prod.tfvars
```

One directory, one backend configuration, several **named states**. With the S3
backend, non-default workspaces live under `env:/<workspace>/<key>`. In code you can
branch on `terraform.workspace`:

```hcl
locals {
  is_prod = terraform.workspace == "prod"
}
```

| Pros | Cons |
|---|---|
| zero code duplication | same backend (same bucket, same account) for all envs |
| quick to create throwaway envs | the current workspace is invisible state: easy to apply to the wrong one |
| | code paths differ by `terraform.workspace` conditionals |
| | cannot have different provider/module versions per env during a rollout |

HashiCorp's own documentation says CLI workspaces are **not** suitable for strong
isolation between environments such as separate credentials or access controls.

Good uses of workspaces:

* Ephemeral copies of the same stack, e.g. one per feature branch for integration
  tests (`terraform workspace new pr-123`, apply, test, destroy).
* Small, identical stacks per account where each account has its own local state, like
  this repo's **bootstrap** stack (`terraform/bootstrap/README.md`).

## 3. Option B: directory per environment (this repo)

```
terraform/environments/
  dev/   versions.tf providers.tf variables.tf locals.tf main.tf outputs.tf
         moved.tf imports.tf checks.tf  backend.hcl  dev.tfvars
  prod/  (identical *.tf)                backend.hcl  prod.tfvars
```

* Each directory is a root module with its own `backend.hcl` (its own bucket, in its own
  account) and its own tfvars.
* All logic lives in `terraform/modules`, so the environment directories contain only
  wiring.
* `make plan ENV=prod` / `terraform -chdir=terraform/environments/prod ...`: the
  directory you are in *is* the environment. There is no hidden "current workspace".

The cost is **duplication**: `dev/main.tf` and `prod/main.tf` are the same file twice.
This repo turns that weakness into a guarantee with a test:

```python
# tests/test_repo_conventions.py
def test_dev_and_prod_have_identical_code() -> None:
    """Environments may differ only in backend.hcl and <env>.tfvars."""
```

Any difference between environments must therefore be expressed as a **variable** with
a value in the tfvars file, which makes the differences explicit and reviewable:

| Setting | dev | prod | Why |
|---|---|---|---|
| NAT | off | one per AZ | cost vs HA |
| KMS deletion window | 7 d | 30 d | fast cleanup vs safety |
| Raw retention | 90 d | 2555 d | test data vs 7-year records |
| Log retention | 30 d | 365 d | cost vs audit |
| Redshift base RPU | 8 | 32 | cost vs performance |
| Redshift limit breach | deactivate | emit-metric | hard stop vs alert |
| MWAA | off | on (mw1.medium) | ~USD 0.50/h vs needed |
| Data classification | confidential | restricted | tagging |

### Promotion

Because both directories reference `../../modules/*`, one pull request changes both
environments. The pipeline still promotes in order: `apply-dev` runs first on merge,
and `apply-prod` waits for it **and** for a human approval in the GitHub `prod`
environment (doc 07). If you need dev to run a newer module version for weeks while
prod stays on the old one, switch module sources to versioned git refs
(`?ref=v1.4.0` in prod, `?ref=v1.5.0` in dev); the directory layout supports that,
workspaces do not.

### Option C: a thin root calling one "stack" module

A middle ground: put all wiring into `modules/platform` and make each environment a
3-file root that calls it with different variables. Less duplication, but one more
layer to thread variables through. Terragrunt automates the same idea (DRY backend
and provider blocks generated per directory, dependencies between stacks, `run-all`).
Mention these as alternatives; the trade-off is indirection vs duplication.

## 4. Multi-account strategy

AWS accounts are the strongest isolation boundary AWS offers: IAM, quotas, billing and
blast radius are all per account. The AWS-recommended baseline (AWS Organizations +
Control Tower or a landing zone) looks like this:

```
                       AWS Organization (management account: billing only)
                                        |
        +-------------------+-----------+-----------+-------------------+
        |                   |                       |                   |
   Security OU          Infrastructure OU      Workloads OU          Sandbox OU
   - log archive        - network (TGW)        - data-dev   (1111..) - personal
   - audit/security     - shared services      - data-prod  (2222..)   sandboxes
     tooling              (CI runners, ECR)    - analytics-prod
        |
   SCPs (guard rails applied to whole OUs): deny leaving the org, deny disabling
   CloudTrail/GuardDuty, deny regions outside eu-*, deny public S3 at account level
```

Principles:

* **One account per environment per workload** (`data-dev`, `data-prod`). A leaked
  dev credential cannot read prod card data.
* **Logs leave the account**: CloudTrail and (optionally) S3 access logs go to a
  log-archive account humans cannot modify.
* **SCPs (Service Control Policies)** set the outer boundary that even account admins
  cannot exceed. IAM inside the account is the inner boundary.
* **No IAM users**: humans use IAM Identity Center (SSO) permission sets; machines use
  roles (OIDC for CI). The `IAM-004` policy in `policy/opa/iam.rego` denies `aws_iam_user`.

### Where state lives

Two common patterns:

| Pattern | How | Trade-off |
|---|---|---|
| State per account (this repo) | bootstrap in each account | full isolation, N bootstraps |
| Central state account | one bucket, prefixes per env, cross-account roles | one place to secure, but a single high-value target |

This repo's bootstrap runs once per account and creates in that account: the state
bucket, the lock table, a state KMS key, the GitHub OIDC provider and two CI roles.

### How CI reaches each account

```
 GitHub Actions job (environment: prod)
        |  OIDC token: sub = repo:your-org/terraform-data-infrastructure:environment:prod
        v
 STS AssumeRoleWithWebIdentity  --> trust policy in PROD account checks aud + sub
        |
        v
 fernwood-prod-github-apply (1h credentials) --> terraform apply in prod account
```

* The **plan role** trusts any PR/branch of the repo and has `ReadOnlyAccess` + state
  access. Note a subtle defence-in-depth effect: `ReadOnlyAccess` includes `s3:Get*`,
  but lake objects are SSE-KMS encrypted and the plan role has no `kms:Decrypt` on the
  data key, so it still cannot read data.
* The **apply role** trusts only jobs running in the GitHub environment named after
  the account's environment (exact `StringEquals` on `sub`), which requires an approval.
* `allowed_account_ids` in the provider makes Terraform refuse to run if the
  credentials somehow belong to the wrong account.

An alternative is a single CI role in a "deployment" account that assumes a role in
each target account (`provider "aws" { assume_role { role_arn = ... } }`). That
centralises identity but makes that one role very powerful.

## 5. Naming and addressing across environments

```hcl
locals {
  name_prefix        = "${var.project}-${var.environment}"         # fernwood-dev
  lake_bucket_prefix = "${local.name_prefix}-${var.account_id}"    # globally unique
}
```

* Every name includes the environment, so resources are recognisable in the console,
  in Cost Explorer and in CloudTrail.
* S3 bucket names are **global across all AWS accounts**; including the account ID
  avoids collisions and squatting.
* Glue database names cannot contain hyphens, so `db_prefix` replaces them with
  underscores.
* VPC CIDRs do not overlap across environments (10.10/16 vs 10.20/16), so peering or a
  transit gateway remains possible later.

## 6. Ephemeral environments for data work

Data teams increasingly want short-lived environments: a copy of the platform per pull
request to test a new Glue job against sample data. Ingredients:

* Workspaces (or a `-var name_suffix=pr123`) to get separate state and names.
* Feature flags to skip expensive parts (`enable_mwaa = false`, no NAT, smallest RPU).
* `force_destroy = true` only in these sandboxes so `destroy` can delete buckets.
* A scheduled clean-up job that destroys environments older than N days, and a budget
  alarm as a backstop (`modules/monitoring` budget).

## Common pitfalls

* Using workspaces for dev/prod with one set of credentials: one typo applies dev
  config to prod.
* Copy-pasting `backend.hcl` and forgetting to change `key`: two environments share
  state. (Tests here assert the key contains the environment name.)
* Letting the environment directories drift apart over time (fixed here by a test).
* Hard-coding account IDs and regions in modules instead of using data sources.
* One giant state for "everything in prod": slow plans, huge blast radius, lock
  contention between teams.

## Check yourself

1. Give two reasons HashiCorp does not recommend CLI workspaces for dev/prod isolation.
2. What is the main cost of directory-per-environment and how does this repo mitigate
   it?
3. Why one AWS account per environment rather than one account with two VPCs?
4. What does the `sub` claim condition achieve in the apply role's trust policy?
5. Where would you still use workspaces?
6. Why does the bucket prefix include the account ID?

### Answers

1. All workspaces share the same backend and therefore the same credentials and access
   controls; the active workspace is implicit state that makes wrong-environment applies
   easy; per-environment code differences become `terraform.workspace` conditionals.
2. Duplicated wiring code that can drift. A test asserts all `*.tf` files in `dev` and
   `prod` are byte-identical, so differences must be variables in tfvars.
3. Accounts isolate IAM, quotas, billing and blast radius. A compromised dev principal
   cannot reach prod resources, and SCPs can apply stricter rules to prod.
4. Only GitHub jobs that run in the protected `environment: prod` (after required
   reviewers approve) can assume the role; PR jobs or other branches cannot.
5. Ephemeral per-branch copies of a stack, and small identical per-account stacks with
   local state such as the bootstrap.
6. Bucket names are global across all AWS customers; the account ID makes names unique,
   predictable and hard to squat.
