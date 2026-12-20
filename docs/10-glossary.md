# 10 - Glossary

Terms used across this repo, alphabetically. "(TF)" marks Terraform language terms,
"(AWS)" AWS services and concepts.

## A-C

**Apply (TF)** - Execute a plan: create, update, delete resources and write state.
`terraform apply tfplan` applies a saved plan exactly.

**Assume role (AWS)** - Obtain temporary credentials for an IAM role through STS. The
role's **trust policy** says who may assume it.

**Athena (AWS)** - Serverless SQL over S3 using the Glue catalog; billed per TB
scanned. **Workgroups** isolate settings, result locations and cost limits.

**Backend (TF)** - Where state is stored and how it is locked (`s3`, `gcs`, `azurerm`,
`remote`/HCP Terraform, `local`).

**Blast radius** - How much can break if a change goes wrong. Reduced by splitting
states, accounts and modules.

**Bootstrap** - The one-time stack that creates what other stacks need (state bucket,
lock table, CI roles). `terraform/bootstrap`.

**Bucket Key (AWS)** - S3 feature that reuses a bucket-level data key for SSE-KMS,
reducing KMS requests and cost.

**Check block (TF)** - `check "name" { assert {...} }`, evaluated on plan/apply, produces
warnings, never blocks.

**Checkov** - Static analysis tool with built-in security rules for IaC.

**ClickOps** - Configuring infrastructure by hand in a web console.

**CMK (AWS)** - Customer managed KMS key: you control its policy, rotation and
lifecycle.

**Companion resource** - In this repo: a resource that configures another and shares
its module path, name and key (bucket versioning, encryption, policy). Policies rely on
this convention.

**Confused deputy** - A service acting on behalf of one customer is tricked into using
its permissions for another. Mitigated with `aws:SourceAccount`, `aws:SourceArn`,
`sts:ExternalId` conditions.

**Conftest** - CLI that tests structured files (here: plan JSON) against Rego policies.

**count (TF)** - Meta-argument creating N indexed instances (`x[0]`); best for 0/1
feature flags.

**Crawler (AWS Glue)** - Job that scans data in S3, infers schemas and registers tables
and partitions in the Glue Data Catalog.

**Crossplane** - Kubernetes add-on that manages cloud resources as custom resources with
continuous reconciliation.

## D-H

**Data source (TF)** - `data` block that reads existing information without managing
it (`aws_caller_identity`, `aws_iam_policy_document`).

**Declarative** - Describing the desired end state and letting the tool compute the
steps; opposite of imperative.

**default_tags (TF/AWS provider)** - Provider-level tags merged into every taggable
resource; resource tags win on conflicts; result is `tags_all`.

**Dependency graph (TF)** - DAG of resources built from references; determines order
and parallelism.

**Dependency lock file (TF)** - `.terraform.lock.hcl`; records exact provider versions
and checksums. Commit it.

**depends_on (TF)** - Explicit dependency for relationships not visible through
references.

**Drift** - Difference between real infrastructure and the state/code.

**dynamic block (TF)** - Generates repeated or optional nested blocks from a
collection.

**Envelope encryption** - Data encrypted with a data key that is itself encrypted with a
master key in KMS.

**Ephemeral values (TF)** - Values (1.10+) that are never written to plan or state.

**expect_failures (TF test)** - Asserts that specific validations/conditions fail in a
test run.

**Feature flag** - Boolean variable that turns a component on/off via `count`/`for_each`
(`enable_mwaa`).

**Firehose (AWS)** - Amazon Data Firehose (formerly Kinesis Data Firehose): managed
buffer-and-deliver service to S3, Redshift, OpenSearch and more.

**for_each (TF)** - Meta-argument creating one instance per map key / set element
(`x["raw"]`); keys must be known at plan time.

**force-unlock (TF)** - Command that removes a stale state lock.

**Gateway endpoint (AWS)** - Free VPC endpoint for S3/DynamoDB implemented as route
table entries.

**GitOps** - Git as the source of truth; changes through PRs; automation reconciles
reality.

**Glue (AWS)** - Serverless data integration: Data Catalog, crawlers, Spark/Python jobs,
job bookmarks.

**HCL** - HashiCorp Configuration Language used by Terraform.

## I-M

**IaC** - Infrastructure as Code: infrastructure defined in versioned text files applied
by tools.

**Idempotent** - Running it again with the same input yields the same result and no
extra changes.

**Import (TF)** - Bring an existing object under management; `import` block (1.5+) or
`terraform import` command.

**Interface endpoint (AWS)** - PrivateLink ENI giving private access to an AWS API from a
VPC; billed per hour per AZ and per GB.

**Job bookmark (AWS Glue)** - State that records what a job already processed, enabling
incremental runs.

**KMS (AWS)** - Key Management Service.

**Lifecycle (TF)** - Meta-argument block: `create_before_destroy`, `prevent_destroy`,
`ignore_changes`, `replace_triggered_by`, `precondition`, `postcondition`.

**Lifecycle rule (AWS S3)** - Transitions objects between storage classes and expires
objects/versions.

**Locals (TF)** - Named expressions private to a module.

**Lock (state)** - Mutual exclusion preventing concurrent state writes (DynamoDB item or
S3 lock file).

**Mock provider (TF test)** - `mock_provider` (1.7+): fake provider for tests; no API
calls.

**Module (TF)** - A directory of `.tf` files; root module (where you run TF) or child
module (called with `module {}`).

**moved block (TF)** - Declarative refactoring: rename an address without destroy/create.

**MSK Serverless (AWS)** - Managed Kafka without broker sizing; IAM auth.

**MWAA (AWS)** - Amazon Managed Workflows for Apache Airflow.

## N-R

**NAT gateway (AWS)** - Lets private subnets reach the internet outbound; hourly + per-GB
cost.

**OIDC federation** - Trust between an identity provider (GitHub) and AWS so workloads
exchange signed tokens for temporary credentials; no stored keys.

**OPA / Rego** - Open Policy Agent and its policy language.

**OpenTofu** - Community fork of Terraform (MPL 2.0) under the Linux Foundation.

**Output (TF)** - Value exported by a module or shown after apply.

**Partial backend configuration (TF)** - Empty `backend "s3" {}` with values supplied
via `-backend-config`.

**Permissions boundary (AWS)** - Maximum permissions an IAM role can ever have,
regardless of attached policies.

**Plan (TF)** - Proposed set of changes computed by diffing config with refreshed state.

**Policy as code** - Organisational rules as executable, tested code enforced in CI.

**precondition / postcondition (TF)** - Custom checks on a resource before/after it is
planned/applied.

**prevent_destroy (TF)** - Lifecycle flag that makes any plan destroying the resource
fail; must be a literal.

**Provider (TF)** - Plugin implementing resource types for an API (hashicorp/aws).

**Public access block (AWS S3)** - Four settings that override ACLs/policies making data
public.

**Redshift Serverless (AWS)** - Data warehouse without clusters: namespaces (storage) and
workgroups (compute in RPUs).

**Refresh (TF)** - Reading real objects to update state before planning.

**Remote state** - State stored in a shared backend, not on a laptop.

**removed block (TF)** - Stop managing a resource (1.7+), optionally without destroying it.

**Root module (TF)** - Directory where Terraform commands run; configures providers and
backend.

**RPU** - Redshift Processing Unit; capacity and billing unit of Redshift Serverless.

## S-Z

**SCP (AWS)** - Service Control Policy: organisation-level guard rail limiting what
accounts can do.

**Secrets Manager (AWS)** - Managed secret storage with rotation.

**Sensitive (TF)** - Marks values hidden in CLI output; does **not** encrypt state.

**Serial / lineage (TF)** - State version counter / unique ID of a state's history.

**Small files problem** - Many tiny objects make S3-based query engines slow and
request-heavy; mitigated by buffering and compaction.

**SSE-KMS (AWS)** - Server-side encryption of S3 objects with a KMS key.

**State (TF)** - Mapping from code addresses to real objects, with attributes and
metadata.

**State surgery** - Changing state without changing infrastructure (`moved`, `import`,
`removed`, `state mv/rm`).

**Tainted (TF)** - Instance marked for replacement (e.g. after a failed create).

**Terragrunt** - Wrapper that keeps backend/provider config DRY across many root
modules and orchestrates dependencies.

**terraform test** - Built-in test framework running `.tftest.hcl` files (1.6+).

**tfguard** - This repo's Python checker for conventions, wiring and layout.

**TFLint** - Linter for Terraform with provider rulesets.

**tfvars** - Files assigning values to variables (`dev.tfvars`).

**Trust policy (AWS)** - Resource policy on a role defining who can assume it.

**Validation block (TF)** - Rule on a variable evaluated at plan time with a custom
error message.

**Variable (TF)** - Module input with type, description, default and validations.

**Workspace (TF CLI)** - Named state within one backend configuration.

**Workgroup** - Athena: query settings boundary; Redshift Serverless: compute resource.

## Check yourself

1. What is the difference between `sensitive` and encryption?
2. Gateway endpoint vs interface endpoint: which is free and which services use it?
3. What does a permissions boundary do that a normal policy does not?
4. Define drift and name the command that shows only drift.
5. What is the confused deputy problem, and which condition keys mitigate it?

### Answers

1. `sensitive` only hides values in CLI output; the value is still plain text in state.
   Encryption (SSE-KMS on the state bucket) protects data at rest.
2. Gateway endpoints are free and exist for S3 and DynamoDB (route table entries);
   interface endpoints (PrivateLink ENIs) exist for most other services and are billed.
3. It caps the maximum permissions a role can have, whatever policies get attached, so
   a pipeline that can create roles cannot create more powerful ones.
4. Drift is a difference between real infrastructure and state/code;
   `terraform plan -refresh-only` shows only drift.
5. A service acting for many customers is tricked into using its access on your
   resources for someone else; `aws:SourceAccount`, `aws:SourceArn` and
   `sts:ExternalId` conditions mitigate it.
