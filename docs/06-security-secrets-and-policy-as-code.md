# 06 - Security, Secrets Handling and Policy as Code

A fintech data platform is judged first on security. This doc explains how secrets are
kept out of code and state, how guard rails are expressed as **policy as code**, and
how the four static tools in this repo (TFLint, Checkov, Conftest/OPA, tfguard)
complement each other.

## 1. Threat model in one table

| Threat | Mitigation in this repo |
|---|---|
| Public bucket leaks card data | public access block + bucket policy + S3-003/TFG011 |
| Unencrypted data at rest | SSE-KMS CMK everywhere, S3-002/TFG012/SEC-001 |
| Data sniffed in transit | TLS-only bucket/topic policies, Redshift `require_ssl` |
| Over-privileged role abused | least-privilege policy docs, IAM-001/002, path scoping |
| Secret committed to Git | managed passwords, no secrets in tfvars, TFG030, pre-commit |
| Secret readable in state | AWS-managed secrets; encrypted, restricted state bucket |
| Stolen CI credentials | OIDC short-lived creds, no access keys, env approvals |
| Wrong account targeted | `allowed_account_ids`, separate accounts and state |
| Manual console change | drift detection, read-only humans in prod |

## 2. Secrets handling

### The rule: secrets never pass through Terraform if you can avoid it

Anything Terraform reads or generates lands in **state** in plain text. Options from
best to worst:

1. **Let AWS generate and own the secret.** `manage_admin_password = true` on Redshift
   Serverless (this repo), `manage_master_user_password = true` on RDS/Aurora. AWS
   creates and can rotate the secret in Secrets Manager; Terraform only knows its ARN.
2. **Create the secret container in Terraform, set the value out of band.** Terraform
   creates `aws_secretsmanager_secret` (name, KMS key, rotation, policy); a human or a
   rotation Lambda writes the value. Applications read it at runtime by ARN.
3. **Ephemeral values** (Terraform 1.10+): `ephemeral` resources and variables, and
   write-only arguments (1.11+, e.g. `password_wo`), are never persisted to plan or
   state. Use them when a provider supports them.
4. **Pass a secret as a `sensitive` variable** from a secret store at runtime
   (`TF_VAR_db_password` from Vault/Secrets Manager in CI). Better than a file, but the
   value still reaches state if a resource attribute stores it.
5. **Never**: secrets in `.tf`, `.tfvars`, Git history, CI logs or plan comments.

### Identity instead of secrets

The best secret is no secret:

* **CI**: GitHub OIDC federation, no AWS access keys stored in GitHub
  (`terraform/bootstrap/github_oidc.tf`). Tokens live one hour and are bound to the
  repository and environment.
* **Humans**: IAM Identity Center (SSO) roles with MFA; Redshift access via
  `GetCredentials` (temporary DB credentials derived from IAM).
* **Services**: IAM roles with trust policies (Glue, Firehose, MWAA).
* **Kafka**: MSK IAM authentication rather than SCRAM passwords.

### Protecting state

`terraform/bootstrap/main.tf` creates the state bucket with versioning, SSE-KMS with a
dedicated key, public access block, TLS-only policy and `prevent_destroy`. Access is
granted through `aws_iam_policy.state_access` to the CI roles only. The plan role can
read and lock state but only apply-time changes are made by the apply role.

### Plan output can leak too

`terraform plan` prints attribute values. Sensitive provider attributes show as
`(sensitive value)`, but values you put in tags, descriptions or user data will be
printed, and the plan is posted as a PR comment. Keep secrets out of plain attributes.

## 3. Encryption and IAM patterns recap

* One CMK per environment with rotation, used by S3, Firehose, CloudWatch Logs, SNS,
  Glue, Redshift and MWAA (doc 05).
* Every policy rendered by `aws_iam_policy_document`.
* Conditions to narrow wildcards: `aws:SourceAccount`, `sts:ExternalId`,
  `kms:ViaService`, `cloudwatch:namespace`, `aws:MultiFactorAuthPresent`,
  `aws:SecureTransport`, `s3:TlsVersion`.
* Paths and permissions boundaries so CI can create roles only inside a fence.

## 4. Policy as code

**Policy as code** means expressing organisational rules ("every bucket is encrypted",
"every resource has a cost center tag") as executable code, versioned and tested like
application code, and enforced automatically in CI instead of by reviewers' memory.

### Where in the lifecycle checks can run

```
 write code --> pre-commit --> PR: static checks --> PR: plan checks --> apply --> runtime
                 (fmt, tflint,    (validate, test,     (Conftest on      (AWS Config,
                  checkov,         tflint, checkov,     plan JSON)        SCPs, Security
                  tfguard)         tfguard)                               Hub, Macie)
   cheapest, fastest feedback  ---------------------------------->  last line of defence
```

Shift left (catch it early) **and** keep runtime controls (catch what bypasses the
pipeline, e.g. console changes). This repo implements the left side; doc 08 discusses
runtime controls.

### 4.1 Static analysis of HCL: Checkov and TFLint

**Checkov** (`.checkov.yaml`) scans `.tf` files against 1,000+ built-in rules
(CKV_AWS_*): unencrypted resources, missing logging, open security groups. It reads the
source, so it is fast and needs no credentials, but it cannot resolve values that are
only known after variables/modules are evaluated (it does partial evaluation).
Every skipped check carries a written reason; `tests/test_ci_config.py` fails if a
skip has no comment above it.

```yaml
skip-check:
  # S3 server access logging: log target buckets only support SSE-S3, which
  # conflicts with our SSE-KMS-everywhere rule. CloudTrail data events instead.
  - CKV_AWS_18
```

Alternatives: tfsec (now part of Trivy: `trivy config`), KICS, Terrascan.

**TFLint** (`.tflint.hcl`) is a linter: Terraform language rules (unused declarations,
missing descriptions/types, naming conventions, standard module structure) and,
with the AWS ruleset plugin, provider-aware checks such as invalid instance types or
deprecated arguments that `terraform validate` cannot know.

### 4.2 Policies on the plan: Conftest/OPA

**Open Policy Agent (OPA)** is a general policy engine; policies are written in
**Rego**, a declarative query language. **Conftest** is a CLI that runs Rego policies
against structured files (JSON, YAML, HCL). Here it runs against the **plan JSON**:

```bash
terraform plan -out=tfplan
terraform show -json tfplan > plan.json
conftest test plan.json --policy policy/opa
```

Why the plan and not the source? The plan contains **resolved values after module
expansion**: the real bucket names, the merged `tags_all` (default_tags + resource
tags), the rendered IAM JSON. A rule like "every resource has a CostCenter tag" is hard
to check on source (tags come from a provider block via `default_tags`) and trivial
on the plan.

A plan resource change looks like:

```json
{
  "address": "module.data_lake.aws_s3_bucket.this[\"raw\"]",
  "module_address": "module.data_lake",
  "type": "aws_s3_bucket", "name": "this", "index": "raw",
  "change": {
    "actions": ["create"],
    "after": { "bucket": "fernwood-dev-111111111111-raw", "tags_all": {"...": "..."} },
    "after_unknown": { "arn": true, "id": true }
  }
}
```

A Rego rule from `policy/opa/tags.rego`:

```rego
deny contains msg if {
	some rc in managed_resources                  # helper in lib.rego
	tags := object.get(rc.change.after, "tags_all", null)
	is_object(tags)                               # skip non-taggable resources
	present := {k | some k, v in tags; v != ""}
	missing := required_tags - present            # set difference
	count(missing) > 0
	msg := sprintf("TAG-001 %s: missing required tags %v", [rc.address, sort(missing)])
}
```

How to read Rego: a rule body is a list of conditions that are all ANDed; if every
line can be satisfied for some binding of the variables, the rule produces `msg`.
`deny contains msg` builds a **set** of messages; Conftest fails if `deny` (or
`violation`) is non-empty and prints `warn` messages without failing.

The policy set:

| ID | Rule |
|---|---|
| S3-001 | every bucket has PAB, SSE config, versioning, policy |
| S3-002 | SSE algorithm is `aws:kms` |
| S3-003 | all four public access flags true |
| S3-004 | (warn) versioning not Enabled |
| S3-005 | no `force_destroy` in prod |
| TAG-001/002 | required tags present; Environment value allowed |
| IAM-001/002 | no `*:*`, no `iam:*`/`kms:*`/`s3:*` on `*` |
| IAM-003 | no trust policy open to any AWS principal |
| IAM-004 | no IAM users |
| SEC-001/002 | KMS rotation on; Redshift not public |
| SEC-003/004 | no plaintext Redshift password; Firehose SSE on |
| SEC-005 | no ingress from 0.0.0.0/0 |
| SEC-006/007 | (warn) log retention, public Airflow UI |

**Companion-resource convention.** How can a plan-level policy know that bucket
`this["raw"]` has an encryption configuration, when the configuration's `bucket`
attribute is unknown until apply? By convention: companions share module path, name and
key (`module.data_lake.aws_s3_bucket_policy.this["raw"]`). `lib.rego` compares the
tuple `[module_address, name, index]`. tfguard enforces the same convention statically
(rule TFG010 checks that companions use `for_each = aws_s3_bucket.this`).

**Unknown values.** Attributes computed during apply are absent from `after` and marked
in `after_unknown`. Policies must not treat "unknown" as "violating" (that would block
every create) nor as "compliant" when it matters. The rules here only evaluate known
values, and static checks cover the rest.

**Testing policies.** `policy/opa/policy_test.rego` contains unit tests
(`conftest verify` or `opa test policy/opa`). Policies are code: they need tests,
reviews and versioning.

### 4.3 tfguard: repo conventions in Python

`src/tfguard` is a small Python package written for this repo. It parses every HCL file
with `python-hcl2` and enforces conventions that generic scanners do not know about:

* Module structure (TFG001), Terraform/provider pinning (TFG002-003).
* S3 guard rails per bucket, including the companion convention (TFG010-014).
* Variables/outputs documented (TFG020-021).
* No literal secrets, managed Redshift password (TFG030-032).
* Encryption at rest for KMS, logs, SNS (TFG040-042).
* Policy documents instead of `jsonencode`, no `*` actions, role paths (TFG050-052).
* No open ingress, rule descriptions (TFG060-062).
* **Wiring checks** that approximate `terraform validate` without the CLI: every
  `var.`, `local.`, `module.x.output`, resource and data reference resolves; module
  calls pass only declared inputs and all required ones; tfvars keys exist; tftest files
  reference real resources and variables (TFG070-090).
* `python -m tfguard fmt` approximates `terraform fmt -check` (indentation, `=` and
  comment alignment as HashiCorp's hclwrite does it).

It also contains `plan_policy.py`, a Python mirror of the Rego rules, so policy logic is
unit-tested by pytest even where OPA is not installed; a test asserts the rule IDs in
Rego and Python are identical.

Why build this when Checkov exists? Interview answer: generic scanners check generic
best practice; every platform has **its own** conventions (naming, tags, companion
resources, IAM paths, which modules exist). Encoding them makes code review about
design instead of checklists. The whole package is about 1,600 lines of Python and
runs in two seconds.

### 4.4 Choosing tools

| Tool | Input | Strength | Limitation |
|---|---|---|---|
| `terraform validate` | HCL + schemas | types, required args | no policy |
| TFLint | HCL | style, provider-specific | not security-focused |
| Checkov / Trivy | HCL (or plan) | huge built-in rule set | generic, partial eval |
| Conftest / OPA | plan JSON | custom rules on real values | needs a plan (creds) |
| Sentinel | plan/state | HCP Terraform native | commercial, HashiCorp only |
| AWS Config / SCPs | live account | catches everything | after the fact / coarse |

## 5. Pre-commit

`.pre-commit-config.yaml` runs fmt, validate, TFLint, Checkov, Ruff, tfguard, and
secret detection (`detect-private-key`, `detect-aws-credentials`) on every commit. CI
runs the same checks, because local hooks can be skipped (`--no-verify`). Pre-commit is
about fast feedback, CI is about enforcement.

## Common pitfalls

* Policies that fail on unknown values and get disabled in frustration.
* Skipping Checkov rules without a reason, or skipping globally what should be skipped
  for one resource (`#checkov:skip=CKV_AWS_18:reason` inline is narrower).
* Believing `sensitive = true` encrypts anything.
* Letting the CI role create IAM roles anywhere (privilege escalation path).
* Writing policies only for new resources and ignoring updates that weaken existing
  ones (the rules here evaluate every non-deleted resource in the plan).

## Check yourself

1. List three ways to keep a database password out of Terraform state.
2. Why run Conftest on the plan rather than on `.tf` files?
3. What does `deny contains msg if { ... }` mean in Rego?
4. How do the policies here handle attributes unknown at plan time?
5. What does Checkov offer that Conftest does not, and vice versa?
6. Why does CI run the same checks as pre-commit?

### Answers

1. Let AWS manage it (`manage_admin_password`/`manage_master_user_password`); create
   only the secret container and set the value out of band; use ephemeral values /
   write-only arguments where supported.
2. The plan has resolved values after variables, modules and `default_tags` are
   applied (real names, merged tags, rendered IAM JSON), so rules are simpler and
   accurate.
3. A partial set rule: for every way the body's conditions can all be true, add `msg`
   to the set `deny`. Conftest fails when `deny` is non-empty.
4. They only evaluate known values (unknown attributes are absent from `after`) and rely
   on static checks and module design for the rest, so creates are not blocked.
5. Checkov ships a large curated rule set and needs no plan or credentials; Conftest
   runs custom organisation-specific rules on resolved plan values.
6. Hooks are optional and can be bypassed; CI is the enforcement point that protects
   `main`.
