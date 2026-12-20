# 01 - Why Infrastructure as Code, and How Terraform Works

This doc assumes you have never written Terraform. By the end you should be able to
explain what Infrastructure as Code (IaC) is, why data teams need it, how Terraform
turns `.tf` files into real AWS resources, and what each of `init`, `plan`, `apply` and
`destroy` really does under the hood.

## 1. The problem IaC solves

Imagine the analytics team at Fernwood Pay (our fictional fintech) in its first year.
Someone created the S3 buckets in the console. Someone else clicked together a Glue
crawler. A contractor set up Redshift with a password that is now in a chat history.
Then the auditors ask three questions:

1. "Show us that every bucket holding card transactions is encrypted and private."
2. "Who changed the bucket policy on the raw zone last March, and why?"
3. "Rebuild the platform in a second region for disaster recovery. How long?"

With click-ops ("ClickOps": configuring infrastructure by hand in a web console), the
honest answers are "we think so", "nobody knows" and "weeks". The environment has
become a **snowflake**: unique, undocumented and impossible to reproduce.

Infrastructure as Code means **describing infrastructure in text files that live in
version control and are applied by a tool**. The answers become:

1. "Here is the module that creates every bucket. It always adds encryption and a public
   access block, and a policy test in CI fails if anyone removes them."
2. "`git log terraform/modules/data_lake` shows the commit, the pull request, the
   reviewer and the plan output that was approved."
3. "Copy `environments/prod`, change the region variable, run the pipeline."

### Benefits you should be able to list in an interview

| Benefit | What it means in practice |
|---|---|
| Reproducibility | dev and prod are built from the same code |
| Reviewability | every change is a pull request with a plan |
| Auditability | Git history = who/what/when/why |
| Speed | new environment in minutes, not tickets |
| Drift detection | a plan shows when reality differs from code |
| Guard rails | policies are tested automatically |
| Documentation | the code IS the up-to-date documentation |

### Why data engineers in particular care

Data platforms are infrastructure-heavy: buckets, catalogs, warehouses, streams,
schedulers, IAM roles and keys. The data is often regulated (PCI DSS for card data,
GDPR for EU customers). One misconfigured bucket policy can be a breach. IaC is how a
data platform team gives analysts self-service (e.g. "add a new lake zone" is a
five-line pull request) without losing control.

## 2. Declarative vs imperative

There are two ways to describe infrastructure.

**Imperative** - you write the *steps*:

```bash
aws s3api create-bucket --bucket fernwood-dev-raw ...
aws s3api put-bucket-versioning --bucket fernwood-dev-raw \
  --versioning-configuration Status=Enabled
aws s3api put-public-access-block --bucket fernwood-dev-raw ...
```

Run it twice and the second `create-bucket` fails. Change versioning and you need a
new script that knows the current state. Delete a bucket from the script and nothing
happens in AWS. You are responsible for every transition.

**Declarative** - you write the *desired end state*:

```hcl
resource "aws_s3_bucket_versioning" "this" {
  bucket = aws_s3_bucket.this.id
  versioning_configuration {
    status = "Enabled"
  }
}
```

The tool compares desired state with actual state and computes the steps itself. Running
it twice is safe (**idempotent**: same input, same result, no extra side effects).
Removing the block from code makes the tool plan its removal.

```
   desired state (code)        actual state (AWS)
          |                           |
          +-------- compare ----------+
                       |
                       v
          plan: create / update / delete / no-op
```

Terraform's language (HCL) is declarative, but it has expressions, loops (`for_each`,
`for`), conditionals and functions. That is still declarative: the *result* is a
description of resources, not a sequence of API calls. Tools like Pulumi or AWS CDK let
you use a general-purpose language to *generate* the description; the engine underneath
is still declarative (see doc 08).

## 3. Terraform architecture in one picture

```
 +------------------+       +---------------------------+
 |  *.tf files      |       |  Terraform core (CLI)     |
 |  (HCL code)      +------>+  - parses config          |
 +------------------+       |  - builds dependency graph|
 +------------------+       |  - diffs config vs state  |
 |  state file      +<----->+  - walks graph in parallel|
 |  (what TF owns)  |       +-------------+-------------+
 +------------------+                     | gRPC (plugin protocol)
                                          v
                            +---------------------------+
                            | Provider plugin           |
                            | hashicorp/aws 5.x         |
                            | (schema + CRUD per type)  |
                            +-------------+-------------+
                                          | HTTPS (AWS SDK)
                                          v
                                     AWS APIs
```

* **Terraform core** knows nothing about AWS. It reads configuration, keeps state,
  builds a graph and decides *what* must change.
* **Providers** are separate binaries (plugins) that know *how*: the AWS provider
  defines the schema of `aws_s3_bucket` and implements Create/Read/Update/Delete by
  calling AWS APIs. There are providers for GCP, Azure, Kubernetes, Snowflake,
  Databricks, GitHub, Datadog and thousands more.
* **State** is Terraform's memory of which real objects it manages (doc 02).

## 4. Providers

A provider is declared in two places:

```hcl
# terraform/environments/dev/versions.tf - WHICH provider and version
terraform {
  required_providers {
    aws = {
      source  = "hashicorp/aws"   # registry address: namespace/type
      version = "~> 5.70"         # >= 5.70, < 6.0
    }
  }
}

# terraform/environments/dev/providers.tf - HOW to configure it
provider "aws" {
  region              = var.aws_region
  allowed_account_ids = [var.account_id]
  default_tags {
    tags = local.common_tags
  }
}
```

Key points:

* `source` is a registry address; `hashicorp/aws` means
  `registry.terraform.io/hashicorp/aws`.
* `version` is a **constraint**. `~> 5.70` (the "pessimistic" operator) allows any
  5.x version from 5.70 upward, never 6.0. Major versions of the AWS provider contain
  breaking changes (v4 split `aws_s3_bucket` into many resources; v5 and v6 removed
  deprecated arguments), so you must opt in deliberately.
* `terraform init` writes the **exact** version and checksums it picked into
  `.terraform.lock.hcl`. Commit that file so CI and every laptop use identical
  provider builds. (This repo does not ship one because it was authored without the
  Terraform CLI; your first `terraform init` creates it.)
* Child modules (`terraform/modules/*`) declare only a *range*
  (`>= 5.40.0, < 6.0.0`) and never configure providers; the root module passes its
  configured provider down. That keeps modules reusable.
* `allowed_account_ids` is a cheap safety net: the provider refuses to run if your
  credentials point at another account.

Credentials are **never** in the provider block. The AWS provider uses the standard
AWS credential chain: environment variables, `~/.aws` profiles (e.g. after
`aws sso login`), or, in CI, short-lived OIDC credentials (doc 07).

## 5. Resources vs data sources

A **resource** is something Terraform *creates and owns*:

```hcl
resource "aws_kms_key" "this" {            # type "aws_kms_key", local name "this"
  enable_key_rotation = true
}
```

Its address is `aws_kms_key.this` (inside a module: `module.kms.aws_kms_key.this`).

A **data source** *reads* something that exists already, or computes something, and
never creates anything:

```hcl
data "aws_caller_identity" "current" {}   # who am I? -> account_id
data "aws_iam_policy_document" "key" {    # renders IAM JSON locally
  statement { ... }
}
```

| | resource | data source |
|---|---|---|
| Keyword | `resource` | `data` |
| Lifecycle | create/update/delete | read only |
| In state? | yes (owned) | yes (cached result) |
| Example | `aws_s3_bucket` | `aws_availability_zones` |

This repository uses data sources in three ways:

1. **Context**: `aws_caller_identity`, `aws_partition`, `aws_region` give the account,
   partition (`aws`, `aws-cn`, `aws-us-gov`) and region so ARNs are never hard-coded.
2. **Rendering**: `aws_iam_policy_document` turns HCL into IAM JSON. Terraform checks
   the HCL, you can use loops/conditions, and the JSON is canonical (no spurious
   diffs from whitespace or key order). See `terraform/modules/iam/main.tf`.
3. **Looking up shared infrastructure** owned by another team (e.g. a VPC from the
   network team's stack). We pass IDs as variables instead, which is simpler and
   faster to test, but data sources are the common alternative.

## 6. The core workflow: init, plan, apply, destroy

```
 write code --> terraform init --> terraform plan --> review --> terraform apply
                     |                   |                             |
              download providers   refresh + diff             execute the saved plan
              + modules, set up    => "plan" artifact         update state
              backend
```

### terraform init

* Reads `required_providers`, downloads provider binaries into `.terraform/`, verifies
  checksums against `.terraform.lock.hcl` (creating it if missing).
* Installs modules (`source = "../../modules/kms"` is just a path; remote modules are
  downloaded).
* Configures the **backend** (where state lives). We use a partial S3 backend:
  `terraform init -backend-config=backend.hcl`.
* Safe to re-run. `-upgrade` picks newer provider versions within the constraints.
* `-backend=false` skips the backend: useful in CI for `validate` without credentials.

### terraform plan

1. Load configuration and state.
2. **Refresh**: ask the provider to read every managed object from AWS so state
   reflects reality (this is how drift is detected; `-refresh=false` skips it).
3. Evaluate expressions, build the **dependency graph**.
4. For each resource, diff desired vs actual and classify: create (`+`), update in
   place (`~`), replace (`-/+`, delete then create, or `+/-` with
   `create_before_destroy`), delete (`-`), read (`<=`), or no-op.
5. Print the plan; with `-out=tfplan` save it as a binary artifact.

Reading a plan is a core skill. The line to look for first is the summary:

```
Plan: 12 to add, 1 to change, 0 to destroy.
```

Then look for every `-/+ ... must be replaced` line and the attribute marked
`# forces replacement`. Replacing a bucket, a database or a KMS key can destroy data.

### terraform apply

* Without arguments it plans again and asks for confirmation.
* `terraform apply tfplan` applies **exactly** the saved plan, no confirmation, and
  fails if state changed since the plan was made ("Saved plan is stale"). CI uses
  this so what was reviewed is what runs.
* Walks the graph with up to 10 parallel operations (`-parallelism=10`).
* Writes state after each resource completes. If the apply fails half-way, state
  records what *did* happen; fix the cause and run again.

### terraform destroy

* Equivalent to `terraform apply -destroy`: plans deletion of everything in state.
* Respects `lifecycle { prevent_destroy = true }` (the bootstrap state bucket and lock
  table use it) and provider-side protections (`deletion_protection_enabled` on the
  DynamoDB table, `force_destroy = false` on buckets: non-empty buckets are not
  deleted).
* The `Makefile` refuses `make destroy ENV=prod`.

### Other commands you will use

| Command | Purpose |
|---|---|
| `terraform fmt -recursive` | canonical formatting |
| `terraform validate` | syntax + types, no API calls |
| `terraform test` | run `*.tftest.hcl` (doc 07) |
| `terraform output` | read outputs from state |
| `terraform state list/show` | inspect state (doc 02) |
| `terraform providers lock` | add checksums for more OSes |
| `terraform console` | evaluate expressions interactively |
| `terraform graph` | DOT graph of dependencies |

## 7. The dependency graph

Terraform builds a directed acyclic graph (DAG) from references. When
`module.data_lake` uses `module.kms.key_arn`, Terraform knows the key must exist
before the bucket encryption configuration:

```
 module.kms.aws_kms_key.this
        |
        v
 module.data_lake.aws_s3_bucket_server_side_encryption_configuration.this["raw"]
        ^
        |
 module.data_lake.aws_s3_bucket.this["raw"]
```

Independent branches run in parallel; destroy runs the graph in reverse. You rarely
need `depends_on`; you need it only for **hidden dependencies** that no attribute
reference expresses. Examples in this repo:

* `aws_s3_bucket_lifecycle_configuration` depends on versioning
  (`modules/data_lake/main.tf`): AWS evaluates lifecycle rules differently on
  versioned buckets.
* The Firehose stream depends on its IAM role *policy* (not just the role), because
  Firehose validates access at creation time (`modules/streaming/main.tf`).

A **cycle** (A needs B and B needs A) is an error. This repo avoids one between
`iam` and `glue_catalog` by passing Glue database *names* computed in
`environments/*/locals.tf` to both, instead of passing a module output from one to
the other.

## 8. HCL in ten minutes

```hcl
# Block: type + labels + body
resource "aws_s3_bucket" "this" {
  bucket = "${var.bucket_prefix}-raw"   # argument; "${}" = interpolation
  tags   = merge(var.tags, { Zone = "raw" })   # function call + object literal
}

variable "zones" {                     # input
  type    = map(object({ description = string }))
  default = {}
}

locals {                               # named expressions (private to the module)
  names = [for k, z in var.zones : "${var.bucket_prefix}-${k}"]   # for expression
  nat   = var.enable_nat_gateway ? 1 : 0                          # conditional
}

output "bucket_arns" {                 # result exported to the caller
  value = { for k, b in aws_s3_bucket.this : k => b.arn }
}
```

Types: `string`, `number`, `bool`, `list(T)`, `set(T)`, `map(T)`, `object({...})`,
`tuple([...])`, and `any`. `optional(type, default)` inside an object (Terraform 1.3+)
lets callers omit attributes; `modules/data_lake/variables.tf` uses it heavily.

Useful functions you will see in this repo: `merge`, `concat`, `flatten`, `keys`,
`values`, `lookup`, `try`, `can`, `one`, `cidrsubnet`, `jsonencode`, `filemd5`,
`fileset`, `format`, `startswith`, `endswith`, `replace`, `slice`, `toset`.

## 9. How the pieces map to this repository

```
terraform/
  bootstrap/            <- creates the state backend + CI roles (run once/account)
  modules/              <- reusable building blocks (no provider config)
    kms networking data_lake glue_catalog iam streaming warehouse ...
  environments/
    dev/  prod/         <- root modules: providers, backend, wiring, tfvars
```

Root modules are where you run `terraform plan`. They should contain little logic:
the interesting code lives in modules (doc 03).

## Common pitfalls (beginner edition)

* Editing a resource in the console after Terraform created it. The next plan
  "reverts" your change (drift, doc 02).
* Committing `terraform.tfstate`. It can contain secrets; it belongs in a remote
  backend (`.gitignore` blocks it here).
* Ignoring `# forces replacement` in a plan.
* Unpinned providers: a new major version arrives on a random Tuesday and CI breaks.
* Putting credentials in `provider "aws" {}` blocks or tfvars.

## Check yourself

1. What is the difference between declarative and imperative infrastructure code?
2. What does `terraform init` do, and when must you re-run it?
3. Name the five stages of what happens during `terraform plan`.
4. Why does CI run `terraform apply tfplan` instead of `terraform apply`?
5. Resource or data source: `aws_caller_identity`? `aws_glue_job`?
6. When do you need `depends_on`? Give an example from this repo.
7. What does `~> 5.70` allow? What file records the exact version used?

### Answers

1. Imperative code lists steps to execute; declarative code describes the desired end
   state and the tool computes the steps by diffing desired vs actual. Declarative
   runs are idempotent.
2. It downloads providers and modules, verifies/creates the dependency lock file and
   configures the backend. Re-run after adding a provider or module, changing a module
   source, changing backend settings, or to upgrade providers (`-upgrade`).
3. Load config and state; refresh real objects; evaluate expressions and build the
   graph; diff and classify each change; output (and optionally save) the plan.
4. The saved plan is exactly what reviewers approved; Terraform refuses to apply it if
   state changed meanwhile. A bare `apply` would re-plan and could include changes
   nobody reviewed.
5. `aws_caller_identity` is a data source (it reads); `aws_glue_job` is a resource.
6. When a dependency exists that no attribute reference shows. Example: the S3
   lifecycle configuration `depends_on` the versioning resource; the Firehose stream
   `depends_on` its role policy.
7. Any 5.x version >= 5.70 and < 6.0. The exact version and checksums are recorded in
   `.terraform.lock.hcl`, which you commit.
