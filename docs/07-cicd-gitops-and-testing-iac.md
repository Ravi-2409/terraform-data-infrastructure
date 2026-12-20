# 07 - CI/CD, GitOps for Infrastructure, and Testing IaC

Infrastructure changes should flow like application changes: small pull requests,
automated checks, a reviewed plan, an approved apply. This doc walks through the
pipeline in `.github/workflows/terraform.yml`, the GitOps ideas behind it, and the
testing pyramid for Terraform including `terraform test` with mock providers.

## 1. GitOps for infrastructure

**GitOps** = Git is the single source of truth for the desired state; changes happen
only through pull requests; an automated process makes reality match Git and reports
differences.

For Terraform that means:

* No `terraform apply` from laptops against shared environments (humans have
  read-only roles in prod; the CI apply role is the only writer).
* The plan for every PR is visible to reviewers **before** merge.
* Merge to `main` = deploy (with an approval gate for prod).
* A scheduled job detects drift (doc 02) and reports it.

Two flavours exist:

| Push-based (this repo) | Pull-based |
|---|---|
| CI runs plan/apply on events | an in-cluster controller reconciles continuously |
| GitHub Actions, Atlantis, HCP Terraform, Spacelift | Crossplane, Flux tf-controller, Argo CD (for K8s) |
| apply happens once per merge | drift is corrected automatically |

**Atlantis** is a popular self-hosted variant: it comments plans on PRs and applies
when someone comments `atlantis apply` (apply-before-merge). This repo uses
apply-after-merge, which keeps `main` equal to what is deployed.

## 2. The pipeline

```
 Pull request opened/updated
   |
   +-- ci.yml:        ruff, pytest (HCL parse, conventions, policies), tfguard
   |
   +-- terraform.yml
         static:  fmt -check | validate (every module/env) | terraform test
                  | tflint | checkov | conftest verify
           |
           v
         plan (matrix: dev, prod)       OIDC -> read-only plan role in each account
           init -backend-config=backend.hcl
           plan -var-file=<env>.tfvars -out=tfplan  -> plan.txt
           show -json tfplan > plan.json -> conftest test (policies on real plan)
           github-script: create/update ONE PR comment per env (marker)

 Merge to main
   |
   static --> apply-dev   (environment: dev,  concurrency group, OIDC apply role)
                 plan -out=tfplan, apply tfplan
                   |
                   v
              apply-prod  (environment: prod -> waits for required reviewers)
                 plan -out=tfplan, apply tfplan
```

### Key design decisions

1. **OIDC instead of access keys.** `permissions: id-token: write` lets the job request
   a signed JWT from GitHub. `aws-actions/configure-aws-credentials` exchanges it via
   `AssumeRoleWithWebIdentity`. The role's trust policy checks the token's `aud`
   (`sts.amazonaws.com`) and `sub` (`repo:<org>/<repo>:pull_request` for plan,
   `repo:<org>/<repo>:environment:prod` for prod apply). No long-lived secret exists to
   leak. Role ARNs are repository/environment **variables** (they are not secret), e.g.
   `vars.AWS_PLAN_ROLE_ARN_DEV`.
2. **Least privilege per stage.** PR plans run with a read-only role. Even a malicious
   PR that edits the workflow cannot get the apply role, because the apply role trusts
   only the protected environment. (Also: workflows triggered by pull requests
   from forks do not receive `id-token: write`, so they cannot request OIDC tokens.)
3. **Plan as a PR comment.** One comment per environment, updated in place (found via a
   hidden HTML marker), truncated to stay under GitHub's 65,536-character limit, with
   the summary line (`Plan: 3 to add, 1 to change, 0 to destroy.`) at the top and
   policy results attached. Reviewers approve infrastructure changes by reading it.
4. **Re-plan on main, apply the saved plan.** The PR plan may be stale by merge time
   (other PRs merged, drift). The apply job plans again from the merged commit and
   applies exactly that saved plan. Some teams store the PR plan as an artifact and
   apply it only if `main` has not moved; that is stricter but more complex.
5. **Approvals via GitHub environments.** `environment: prod` with "required reviewers"
   pauses the job until someone approves in the UI. You can also restrict which
   branches may deploy to the environment.
6. **Promotion order.** `apply-prod` `needs: apply-dev`: prod never gets a change that
   failed in dev.
7. **Serialisation.** `concurrency: terraform-apply-<env>` with
   `cancel-in-progress: false`: applies queue, and a running apply is never killed (a
   killed apply leaves a stale lock and partial changes).
8. **Path filters** so documentation-only PRs do not run plans.
9. **Pinned tool versions** (`TF_VERSION`, `CONFTEST_VERSION`, action major versions).
   For maximum supply-chain safety, pin third-party actions to commit SHAs.

### What the plan comment buys you

Reviewers should look for: unexpected destroys/replacements, IAM changes, security
group changes, changes in prod that were not in dev, and the count of resources. The
policy section shows Conftest denials alongside. A good team rule: **a PR whose plan
contains a replace of a stateful resource (bucket, database, key) needs a second
reviewer.**

## 3. Testing infrastructure code

### The testing pyramid for IaC

```
                    /\        end-to-end: deploy a real ephemeral env, run a data
                   /  \       pipeline through it, destroy (Terratest, slow, $)
                  /----\
                 /      \     integration: terraform test with real providers
                /--------\    (command = apply against a sandbox account)
               /          \
              /------------\  unit: terraform test + mock_provider, policy tests,
             /              \ tfguard conventions (seconds, free)
            /----------------\
           /                  \ static: fmt, validate, tflint, checkov
          ----------------------
```

Most bugs in Terraform are wiring and configuration mistakes, which the lower layers
catch cheaply. Real-cloud tests are still needed for things only AWS knows (key policy
semantics, service quotas, eventual consistency) but run them less often (nightly).

### 3.1 `terraform test` and mock providers

`terraform test` (Terraform 1.6+) runs `*.tftest.hcl` files found in the module
directory and its `tests/` folder. Each `run` block executes `plan` or `apply` against
the module and evaluates `assert` blocks. With `command = apply` and a **real**
provider, it creates resources and destroys them afterwards.

**`mock_provider`** (1.7+) replaces a provider with a fake that never calls the API:
configured attributes keep their values and computed attributes get generated values.
Tests become fast, free and credential-less, so they run in every PR.

```hcl
# terraform/modules/data_lake/tests/data_lake.tftest.hcl
mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = {
      json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}"
    }
  }
}

variables {
  bucket_prefix = "unit-test-123456789012"
  kms_key_arn   = "arn:aws:kms:eu-west-1:123456789012:key/1111..."
}

run "every_bucket_blocks_public_access" {
  command = apply                                     # nothing real is created

  assert {
    condition = alltrue([
      for pab in values(aws_s3_bucket_public_access_block.this) :
      pab.block_public_acls && pab.block_public_policy &&
      pab.ignore_public_acls && pab.restrict_public_buckets
    ])
    error_message = "All four public access block flags must be true for every bucket."
  }
}

run "rejects_too_early_ia_transition" {
  command = plan
  variables {
    zones = {
      raw = {
        description = "IA after 7 days is not allowed by S3"
        transitions = [{ days = 7, storage_class = "STANDARD_IA" }]
      }
    }
  }
  expect_failures = [var.zones]                      # the validation MUST fail
}
```

Notes:

* `mock_data` defaults override generated values where the module needs realistic data
  (account IDs, region names, valid JSON for policy documents).
* `override_resource` / `override_data` blocks can set outputs for a specific address.
* `expect_failures` turns validation rules into tested behaviour: a test that proves bad
  input is rejected.
* Four modules have tests: `kms`, `networking` (NAT variants, CIDR math), `data_lake`
  (guard rails for every zone, validations) and `warehouse` (no plaintext password,
  private, usage limit on/off).
* Run: `make tf-test` (loops over modules with a `tests/` folder).

What mock tests cannot prove: that AWS accepts the configuration (e.g. a key policy
that locks you out, or an invalid combination the API rejects). Pair them with a
nightly integration test in a sandbox account.

### 3.2 Policy tests

`policy/opa/policy_test.rego` unit-tests the Rego rules with hand-made inputs
(`conftest verify`). `tests/test_plan_policy.py` runs the same scenarios against the
Python mirror using deterministic sample plans from `src/tfguard/sample_plans.py`
(`make data` writes them to `build/sample-plans/`).

### 3.3 Python tests in this repo (no Terraform needed)

| File | What it proves |
|---|---|
| `tests/test_hcl_syntax.py` | every `.tf/.tfvars/.tftest.hcl` parses; layout like `terraform fmt` |
| `tests/test_repo_conventions.py` | guard rails on every bucket, pinning, backend, env parity |
| `tests/test_checks_negative.py` | each tfguard rule fires on a broken example |
| `tests/test_fmtcheck.py` | the offline fmt checker's rules |
| `tests/test_plan_policy.py` | plan policies, sample plans, CLI |
| `tests/test_ci_config.py` | workflow shape: OIDC, comments, approvals, skips justified |

`make test` runs ~290 tests in about two seconds.

### 3.4 Terratest and friends

**Terratest** (Go) deploys real infrastructure, runs assertions with SDK calls ("can
the analyst role read curated? is the raw bucket policy denying HTTP?"), then destroys.
It is the most realistic and the most expensive layer. **kitchen-terraform** (Ruby) is
an older alternative. With `terraform test`, many teams now write integration tests in
HCL with `command = apply` against a sandbox account.

## 4. Release hygiene

* **Small PRs**: one module change per PR keeps plans readable.
* **Conventional commit messages** and a CHANGELOG for shared modules.
* **Provider upgrades as dedicated PRs**: bump the constraint, `terraform init
  -upgrade`, commit the new `.terraform.lock.hcl`, read the plan in every environment.
* **Renovate/Dependabot** can open those PRs automatically for providers, modules and
  GitHub Actions.
* **Drift job**: nightly `plan -detailed-exitcode` on `main`; exit code 2 opens an issue.

## Common pitfalls

* Applying from laptops "just this once": state lock fights and unreviewed changes.
* Posting full plans containing sensitive values into public PRs.
* One CI role that can both plan PRs and apply prod.
* Allowing `cancel-in-progress: true` for apply jobs.
* Testing only happy paths; never testing that validations reject bad input.
* Relying on mocks for behaviour only the real API can show.

## Check yourself

1. How does the pipeline get AWS credentials without stored secrets?
2. Why does the PR plan job use a different role from the apply job?
3. Why re-plan on `main` instead of applying the PR's plan?
4. What does `mock_provider` do and what can it not prove?
5. What does `expect_failures` test?
6. How are applies to the same environment prevented from overlapping?

### Answers

1. GitHub OIDC: the job gets a signed JWT, `configure-aws-credentials` calls
   `AssumeRoleWithWebIdentity`, and the role trust policy validates `aud` and `sub`;
   STS returns credentials valid for one hour.
2. Least privilege: anyone opening a PR triggers the plan, so it must be read-only. The
   apply role trusts only the protected GitHub environment that requires approval.
3. The PR plan can be stale (other merges, drift). Re-planning from the merged commit
   and applying the saved plan guarantees what runs matches the current code and state.
4. It replaces the provider with a fake that makes no API calls, keeping configured
   values and generating computed ones. It cannot prove AWS would accept the config or
   behave as expected at runtime.
5. That specific checkable objects (e.g. `var.zones` validation) fail; the run passes
   only if exactly those failures happen.
6. GitHub Actions `concurrency` groups per environment with `cancel-in-progress: false`,
   and the state lock (DynamoDB) as the second line of defence.
