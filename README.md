![08-terraform-data-infrastructure](docs/cover.png)

# Infrastructure as Code for a Data Platform with Terraform (AWS)

> **Printable guide:** this README, every learning doc and the interview prep are also bundled as one PDF in [docs/GUIDE.pdf](docs/GUIDE.pdf).

## What this is

A complete, production-style Terraform codebase that builds a secure, reproducible AWS
data platform (networking, KMS, S3 data lake, Glue catalog and Spark jobs, Firehose
streaming, Redshift Serverless, MWAA, monitoring) for **dev and prod**, plus everything
around it that real teams need: remote state with locking, a bootstrap stack, GitHub
OIDC roles, a GitOps CI/CD pipeline that posts plans on pull requests and gates prod
behind an approval, policy as code (OPA/Conftest, Checkov, TFLint), `terraform test`
with mock providers, and a Python tool (`tfguard`) that checks conventions offline.
The `docs/` folder teaches Terraform and IaC from zero to senior level using this code.

**Business scenario.** *Fernwood Pay* (a fictional fintech) processes card payments.
Its analytics team lands transaction events in a data lake, curates them with Spark and
serves analysts through Athena and Redshift. The data is regulated (PCI DSS, GDPR), so
auditors ask: is every bucket encrypted and private, who changed what, and how fast can
you rebuild? Until now the platform was built by hand in the console. This repository
replaces that with reviewed, tested, reproducible infrastructure in two AWS accounts.

> Note: this repo was authored and verified **without** the Terraform CLI or cloud
> access (HCL parsing, static checks and Python tests only). Run `make tf-validate`,
> `make tf-test` and a first `plan` with your own tooling before applying, and commit the
> `.terraform.lock.hcl` that `terraform init` creates.

## Architecture

```
  Developer --PR--> GitHub Actions ------------------------------------------+
                     static: fmt, validate, test (mock), tflint, checkov      |
                     plan dev+prod (OIDC read-only) -> conftest -> PR comment |
  merge to main ---> apply dev -> [required reviewers] -> apply prod          |
                                                                              |
  +-------------------- AWS account per environment <-------------------------+
  |  bootstrap: S3 state (versioned, KMS) + DynamoDB lock + OIDC roles        |
  |                                                                           |
  |   producers                                                               |
  |      | PutRecordBatch                                                     |
  |      v                     VPC: private subnets x3 AZ, S3 gateway,        |
  |   Firehose ---gzip---> S3 RAW        interface endpoints, optional NAT    |
  |   (optional MSK)          |                                               |
  |                    Glue crawler --> Glue Data Catalog                     |
  |                           |                 |                             |
  |   MWAA DAG ---starts--> Glue Spark job ---> S3 CURATED ---> S3 ANALYTICS  |
  |   (feature flag)                            |         |                   |
  |                          Athena workgroup <-+         +-> Redshift        |
  |                          (scan limit)                     Serverless      |
  |                                                                           |
  |   KMS CMK (everything) | IAM least privilege | SNS <- alarms, EventBridge,|
  |                                                       AWS Budget          |
  +---------------------------------------------------------------------------+
```

## Tech stack

| Tool | Why it is used | Alternatives |
|---|---|---|
| Terraform >= 1.7 | declarative IaC, plan, mock tests | OpenTofu, CloudFormation/CDK, Pulumi |
| AWS provider 5.x | all AWS resources | CDK constructs |
| S3 + DynamoDB backend | remote state + locking | HCP Terraform, S3 lockfile (1.10+) |
| GitHub Actions + OIDC | GitOps pipeline, keyless auth | Atlantis, HCP Terraform, GitLab CI |
| OPA / Conftest | policies on the plan JSON | Sentinel, Checkov custom policies |
| Checkov | built-in security rules | Trivy (tfsec), KICS, Terrascan |
| TFLint + AWS ruleset | linting, provider-aware rules | `terraform validate` only |
| pre-commit | fast local feedback | IDE plugins |
| Python tfguard + pytest | offline conventions, wiring, fmt | custom Checkov checks |
| S3 / Glue / Athena | lake, catalog, SQL | Lake Formation, Iceberg tables |
| Firehose / MSK Serverless | streaming ingestion | Kinesis Data Streams |
| Redshift Serverless | warehouse | provisioned Redshift, Snowflake |
| MWAA | orchestration | Step Functions, Airflow on EKS |
| CloudWatch, SNS, Budgets | monitoring and cost alerts | Datadog, Grafana |

## How it works

1. **Bootstrap (once per account).** `terraform/bootstrap` creates the state bucket,
   lock table, state KMS key, GitHub OIDC provider and the plan/apply roles.
2. **Modules.** `terraform/modules/*` are opinionated building blocks: e.g. every
   bucket from `data_lake` always gets SSE-KMS, a public access block, versioning,
   lifecycle rules and a TLS-only policy.
3. **Environments.** `terraform/environments/{dev,prod}` are root modules with
   identical code (enforced by a test) and different `backend.hcl` and tfvars.
4. **Pull request.** CI checks formatting, validates every module, runs
   `terraform test` with mock providers, TFLint, Checkov and the Rego unit tests; then
   plans dev and prod with a read-only OIDC role, evaluates OPA policies on the plan
   JSON and posts the plan as a PR comment.
5. **Merge.** CI re-plans from `main` and applies dev; prod waits for a reviewer in the
   protected GitHub environment, then applies exactly its saved plan.
6. **Runtime.** Firehose lands events in raw; the crawler catalogs partitions; the Glue
   job (scheduled by the MWAA DAG) writes curated Parquet; analysts query with Athena or
   Redshift; alarms, EventBridge and budgets notify one SNS topic.

## Quickstart

### A. Offline (no AWS, no Terraform CLI) - what CI's `ci.yml` runs

```bash
git clone <your-fork-url> && cd terraform-data-infrastructure
python3 -m venv .venv && source .venv/bin/activate
make setup          # pip install -r requirements-dev.txt
make test           # ~287 pytest tests: HCL parsing, conventions, policies, CI config
make check          # tfguard conventions + offline fmt check
make run            # sample plans + inventory + policy evaluation
```

Expected output (abridged):

```
$ make test
........................................................................ [ 25%]
...
287 passed in 2.7s

$ make check
tfguard: 0 error(s), 0 warning(s)
fmt: 0 layout problem(s)

$ make run
wrote build/sample-plans/plan_compliant.json (27 resource changes)
wrote build/sample-plans/plan_noncompliant.json (9 resource changes)
module                      res data vars outs  most common resource
modules/data_lake             7    1    5    3  s3_bucket
modules/networking           21    3   11   10  subnet
...
0 failure(s), 0 warning(s)                         <- compliant plan
FAIL - S3-002 module.data_lake.aws_s3_bucket_server_side_encryption_configura...
FAIL - TAG-001 module.monitoring.aws_sns_topic.this: missing required tags [...]
8 failure(s), 0 warning(s)                         <- non-compliant plan (expected)
```

### B. With the Terraform toolchain installed (still no AWS)

```bash
make tf-fmt-check   # terraform fmt -check -recursive
make tf-validate    # init -backend=false + validate for every module and env
make tf-test        # terraform test with mock providers (kms, networking, data_lake,
                    # warehouse) - no credentials needed
make tflint         # TFLint with the AWS ruleset
make checkov        # Checkov with .checkov.yaml
make policy-test    # conftest verify (Rego unit tests)
```

### C. With Docker instead of local installs

```bash
docker compose run --rm terraform fmt -check -recursive terraform
docker compose run --rm terraform -chdir=terraform/modules/data_lake init -backend=false
docker compose run --rm terraform -chdir=terraform/modules/data_lake test
docker compose run --rm tflint --recursive
docker compose run --rm checkov
docker compose run --rm conftest verify --policy policy/opa
```

### D. Deploying to your own AWS accounts

```bash
# 0. Replace placeholders: account IDs 111111111111 / 222222222222 in *.tfvars and
#    backend.hcl, github_repository in terraform/bootstrap/*.tfvars.
# 1. With admin credentials for the DEV account:
make bootstrap ENV=dev                 # state bucket, lock table, OIDC roles
# 2. Put the bootstrap outputs into terraform/environments/dev/backend.hcl and the
#    role ARNs into GitHub variables (AWS_PLAN_ROLE_ARN_DEV, environment var
#    AWS_APPLY_ROLE_ARN). Create GitHub environments "dev" and "prod" (prod: reviewers).
# 3. Plan locally (read-only) or open a PR and let CI do it:
make plan ENV=dev && make show-plan ENV=dev && make policy ENV=dev
```

Costs: dev with defaults (no NAT, no MWAA) mainly pays for interface endpoints and
usage-based services; prod enables NAT per AZ and MWAA. See docs/05 section 12.

## Repository structure

```
.
|-- terraform/
|   |-- bootstrap/              state bucket, lock table, state KMS key, GitHub OIDC roles
|   |-- modules/
|   |   |-- kms/                CMK + alias + key policy (tests/)
|   |   |-- networking/         VPC, private subnets, endpoints, optional NAT (tests/)
|   |   |-- data_lake/          buckets per zone + all guard rails (tests/)
|   |   |-- glue_catalog/       databases, crawler, Spark job, Athena workgroup
|   |   |-- iam/                least-privilege glue / lambda / analyst roles
|   |   |-- streaming/          Firehose to S3, optional MSK Serverless
|   |   |-- warehouse/          Redshift Serverless, managed password (tests/)
|   |   |-- orchestration/      MWAA behind a feature flag, DAG upload
|   |   `-- monitoring/         SNS, metric alarms, EventBridge, budget
|   `-- environments/
|       |-- dev/                root module: wiring, backend.hcl, dev.tfvars
|       `-- prod/               identical code, prod backend.hcl + prod.tfvars
|-- policy/opa/                 Rego policies (S3, tags, IAM, security) + unit tests
|-- src/tfguard/                Python: conventions, fmt check, plan policy
|-- tests/                      pytest suite (~287 tests)
|-- scripts/                    sample plan generator
|-- glue/jobs/                  Glue Spark job deployed by Terraform
|-- dags/                       Airflow DAG deployed to MWAA by Terraform
|-- docs/                       learning docs 01-10 + INTERVIEW_PREP.md
|-- .github/workflows/          ci.yml (Python/offline), terraform.yml (GitOps pipeline)
|-- .checkov.yaml .tflint.hcl .pre-commit-config.yaml
|-- Makefile docker-compose.yml pyproject.toml requirements*.txt
```

## What you will learn

* Why IaC, declarative vs imperative, the Terraform workflow and architecture.
* State: remote backends, locking, drift, and state surgery (`moved`, `import`,
  `removed`, `state mv/rm`).
* Module design, variables with validation, locals, outputs, `count`, `for_each`,
  `depends_on`, `lifecycle`, `dynamic` blocks, `check` blocks.
* Environments with workspaces vs directories, multi-account AWS, OIDC for CI.
* Building a secure AWS data platform: KMS, private networking, lake guard rails, Glue,
  Firehose, Redshift Serverless, MWAA, monitoring.
* Secrets handling, policy as code (OPA/Conftest, Checkov, TFLint), testing IaC
  (`terraform test` + `mock_provider`), CI/CD and GitOps.
* Tool comparisons (CloudFormation/CDK, Pulumi, Crossplane, OpenTofu), cost and
  tagging, and a runbook of common failures.

Read in this order:

1. [01 - Why IaC and Terraform fundamentals](docs/01-why-iac-and-terraform-fundamentals.md)
2. [02 - Terraform state deep dive](docs/02-terraform-state-deep-dive.md)
3. [03 - Modules, variables and meta-arguments](docs/03-modules-variables-and-meta-arguments.md)
4. [04 - Environments, workspaces and multi-account](docs/04-environments-workspaces-and-multi-account.md)
5. [05 - The data platform modules](docs/05-the-data-platform-modules.md)
6. [06 - Security, secrets and policy as code](docs/06-security-secrets-and-policy-as-code.md)
7. [07 - CI/CD, GitOps and testing IaC](docs/07-cicd-gitops-and-testing-iac.md)
8. [08 - Tool comparisons, cost and tagging](docs/08-tool-comparisons-cost-and-tagging.md)
9. [09 - Failure scenarios runbook](docs/09-failure-scenarios-runbook.md)
10. [10 - Glossary](docs/10-glossary.md)
11. [Interview prep](docs/INTERVIEW_PREP.md)

## Production considerations

* **Scale**: split state by blast radius (network, security, lake, compute, per data
  domain) when plans slow down or teams contend for locks; publish versioned modules
  when several repositories consume them.
* **Cost**: feature flags for hourly services (NAT, MWAA, MSK), Redshift usage limits,
  Athena scan cutoffs, S3 lifecycle tiers and Bucket Keys, per-environment log
  retention, AWS Budgets on the `Environment` tag (activate cost allocation tags), and
  Infracost on PRs as a next step.
* **Security**: one account per environment, SSE-KMS with a CMK everywhere, TLS-only
  policies, private subnets and endpoints, least-privilege roles under a fenced IAM
  path, OIDC instead of keys, AWS-managed secrets, policy as code in CI; add SCPs, AWS
  Config, Security Hub, Macie and CloudTrail data events at the organisation level.
* **Monitoring**: Firehose freshness/success alarms, Glue failure events, budget
  alerts to SNS; add a nightly drift-detection job (`plan -detailed-exitcode`).
* **Operations**: protected prod environment with reviewers, serialised applies,
  `prevent_destroy` on state, deletion protection, runbook in docs/09.

## Next steps / extensions

* Infracost cost diff in the PR comment; a Conftest rule blocking destroys of stateful
  resources in prod.
* Nightly integration test: apply dev in a sandbox account and push a test record
  through Firehose -> Glue -> Athena.
* Lake Formation for table/column-level permissions; Iceberg tables for the curated zone.
* S3 cross-region replication and a DR region via an aliased provider.
* Migrate locking to `use_lockfile = true` (Terraform >= 1.10) and use ephemeral
  values / write-only arguments for any remaining secrets.
* Terragrunt or HCP Terraform when the number of stacks grows.

## Talking about this in an interview

Lead with the problem (regulated data, click-ops platform, audit questions), then the
three pillars: **opinionated modules** (security by construction), **isolation** (account
+ state per environment) and **GitOps with policy as code** (plan on PR, OPA on plan JSON,
gated prod). Be ready to go deep on state, drift, `moved`/`import`, secrets and
`for_each`. Scripts, 30 model answers and a cheat sheet are in
[docs/INTERVIEW_PREP.md](docs/INTERVIEW_PREP.md).

## License

MIT - see [LICENSE](LICENSE).
