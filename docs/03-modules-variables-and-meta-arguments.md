# 03 - Module Design, Variables/Locals/Outputs and Meta-Arguments

This doc covers how to structure Terraform code so it stays maintainable as the
platform grows: modules and their interfaces, input validation, and the
meta-arguments (`count`, `for_each`, `depends_on`, `lifecycle`, `provider`) plus
`dynamic` blocks. Every concept points to a file in this repo.

## 1. What a module is

Every directory of `.tf` files is a module. The directory where you run `terraform`
is the **root module**; directories it calls with a `module` block are **child
modules**.

```hcl
# terraform/environments/dev/main.tf (root module)
module "data_lake" {
  source = "../../modules/data_lake"     # local path, registry address or git URL

  bucket_prefix = local.lake_bucket_prefix   # inputs = the child's variables
  kms_key_arn   = module.kms.key_arn         # output of another module
  zones         = local.lake_zones
}
```

A module is a function: **variables are parameters, outputs are return values,
resources are side effects**. Everything else (locals, data sources) is private.

### Standard layout (enforced by tfguard rule TFG001)

```
modules/data_lake/
  main.tf        resources and data sources
  variables.tf   inputs (each with description + type, most with validation)
  outputs.tf     outputs (each with description)
  versions.tf    required_version + required_providers (ranges, no provider config)
  README.md      purpose, inputs, outputs
  tests/         *.tftest.hcl (optional, 4 modules here have them)
```

## 2. Designing good modules

### Size and boundaries

| Too small | Right size | Too big |
|---|---|---|
| "s3_bucket" wrapper with 1:1 args | "data_lake": buckets + all guard rails | "platform": everything |
| adds indirection, no value | encodes a decision/standard | huge blast radius, slow plans |

A good module **encodes an opinion**. `modules/data_lake` does not let callers create a
bucket without encryption, a public access block or a TLS-only policy: those are not
parameters at all. The only knobs are the ones that legitimately vary (zones,
lifecycle, retention). That is how a platform team turns security policy into a
paved road.

### Boundaries in this repo

```
 kms          one key + alias + key policy           (used by everything)
 networking   VPC, subnets, endpoints, NAT, flow logs
 data_lake    buckets per zone + guard rails
 iam          SHARED human/service roles (glue, lambda, analyst)
 glue_catalog databases, crawlers, jobs, Athena workgroup
 streaming    Firehose (+ optional MSK) and its own role
 warehouse    Redshift Serverless and its own role
 orchestration MWAA (feature-flagged) and its own role
 monitoring   SNS, alarms, EventBridge, budget
```

Design decision worth explaining in an interview: **service-coupled IAM roles live
inside the service module** (Firehose, Redshift, MWAA, flow logs), because the role is
meaningless without the service and the module stays self-contained. **Shared roles
used by several components or by humans live in `modules/iam`**. The trade-off: IAM is
spread over several modules, so security reviewers grep for `aws_iam_role` across the
repo (tfguard rule TFG052 enforces that every role has the `/data-platform/` path so
the CI apply role can be scoped to that path).

### Composition over nesting

Root modules wire flat child modules together. Avoid deep trees (module calling module
calling module): every level adds variables to thread through and makes refactoring
harder. Composition also keeps each module testable on its own.

### Breaking dependency cycles

`iam` needs the Glue database names (to scope permissions) and `glue_catalog` needs the
Glue role ARN from `iam`. If `glue_catalog` exported the names and `iam` consumed them
while `glue_catalog` consumed the role, Terraform would still resolve it (dependencies
are per-attribute, not per-module) - but it is fragile and confusing. Instead the names
are computed once in `environments/*/locals.tf` and passed to both. Rule of thumb:
**pass identifiers you can compute (names) from locals; pass identifiers only AWS knows
(ARNs with IDs) from outputs.**

### Versioning modules

Local paths (`../../modules/x`) mean dev and prod always use the same module code at
the same commit. Organisations sharing modules across many repos publish them with
versions:

```hcl
module "data_lake" {
  source  = "app.terraform.io/fernwood/data-lake/aws"   # private registry
  version = "~> 2.1"
}
module "data_lake" {
  source = "git::https://github.com/ravi-2409/tf-modules.git//data_lake?ref=v2.1.0"
}
```

Then prod can pin `v2.1.0` while dev tries `v2.2.0`. tfguard rule TFG073 fails a
remote source without `?ref=` or `version`. Semantic versioning applies: a new required
variable or a renamed resource without `moved` is a **major** change.

## 3. Variables

```hcl
variable "base_capacity" {
  description = "Base RPUs (8-1024, step 8). Billing is per RPU-second while queries run."
  type        = number
  default     = 8

  validation {
    condition = (
      var.base_capacity >= 8 && var.base_capacity <= 1024 && var.base_capacity % 8 == 0
    )
    error_message = "base_capacity must be a multiple of 8 between 8 and 1024."
  }
}
```

Best practices visible in this repo:

* **Always `description` and `type`** (TFG020). Avoid `any`: types are documentation
  and catch mistakes at plan time.
* **Validate early.** Bad input should fail at `plan` with a clear message, not 20
  minutes into an apply with an AWS error. There are 30+ validation blocks here:
  CIDR shape (`networking`), bucket prefix length (`data_lake`), storage class names
  and the S3 "IA needs >= 30 days" rule, Glue worker types, MWAA classes, alarm
  operators, email format, account ID format.
* **`optional()` with defaults** for object attributes keeps call sites short:

```hcl
type = map(object({
  description                = string
  versioning_enabled         = optional(bool, true)
  transitions = optional(
    list(object({ days = number, storage_class = string })), []
  )
  expiration_days            = optional(number)
  noncurrent_expiration_days = optional(number, 90)
}))
```

* **Safe defaults**: the default is the secure/cheap choice (NAT off, MWAA off,
  `force_destroy = false`, 30-day key deletion window, usage limits on).
* **`sensitive = true`** for secret inputs (TFG030 requires it for names like
  `*_password`); better still, do not pass secrets at all (doc 06).
* **`nullable = false`** when null makes no sense (variables are nullable by default).
* Validation limits: before Terraform 1.9 a validation can only reference its own
  variable. Cross-variable rules go into `lifecycle { precondition }` on a resource
  (see `aws_athena_workgroup.analysts` in `modules/glue_catalog/main.tf`) or a `check`
  block.

How values arrive, from lowest to highest precedence: the `default`, `TF_VAR_name`
environment variables, `terraform.tfvars`, `*.auto.tfvars` (alphabetical), then `-var`
and `-var-file` flags in command-line order. CI uses `-var-file=<env>.tfvars` only; tfguard
TFG080 verifies every key in a tfvars file is a declared variable and every required
variable is set.

## 4. Locals

Locals are named expressions private to a module. Use them to compute something once
and give it a name:

```hcl
locals {
  name_prefix        = "${var.project}-${var.environment}"
  lake_bucket_prefix = "${local.name_prefix}-${var.account_id}"
  db_prefix          = replace(local.name_prefix, "-", "_")   # Glue: no hyphens
}
```

Do not turn every expression into a local; one used once is usually clearer inline.
`common_tags` in `environments/*/locals.tf` is the canonical example of a good local:
one source of truth used by `default_tags`.

## 5. Outputs

```hcl
output "bucket_arns" {
  description = "Map of zone => bucket ARN."
  value       = { for zone, b in aws_s3_bucket.this : zone => b.arn }
}
```

* Output what callers need (IDs, ARNs, names), as maps keyed by stable keys rather than
  lists whose order may change.
* For optional resources use `one(aws_x.this[*].attr)`: it returns the value or `null`
  when `count = 0` (see `modules/orchestration/outputs.tf`).
* `sensitive = true` hides values in CLI output (state still has them).
* Outputs of the root module are readable with `terraform output -json`, which is a
  handy integration point for scripts.

## 6. Meta-arguments

Meta-arguments work on any resource (and most on modules).

### 6.1 `count` - "how many identical copies"

```hcl
resource "aws_internet_gateway" "this" {
  count  = var.enable_nat_gateway ? 1 : 0     # feature flag: 0 or 1
  vpc_id = aws_vpc.this.id
}
# reference: aws_internet_gateway.this[0].id
```

Use `count` for **on/off feature flags**. The whole `orchestration` module is behind
`count = var.enabled ? 1 : 0`, and `aws_redshiftserverless_usage_limit` uses
`count = var.usage_limit_rpu_hours == null ? 0 : 1`.

### 6.2 `for_each` - "one per key"

```hcl
resource "aws_subnet" "private" {
  for_each          = local.private_subnets        # { "eu-west-1a" = "10.10.0.0/20", ...}
  availability_zone = each.key
  cidr_block        = each.value
  vpc_id            = aws_vpc.this.id
}
# reference: aws_subnet.private["eu-west-1a"].id
```

**The count vs for_each pitfall**: with `count` over a list, instances are addressed by
position. Remove the first AZ from `["a","b","c"]` and instance `[0]` becomes `b`:
Terraform plans to *modify or replace every subnet after the removed one*. With
`for_each` instances are keyed by stable strings, so removing `a` only destroys `a`.
Rule: **`count` for 0/1 flags, `for_each` for collections**.

`for_each` requirements:

* A map or a **set of strings** (`toset(list)`); not a list.
* Keys must be known at plan time. `for_each = toset(aws_instance.x[*].id)` fails if
  IDs are unknown until apply; use keys you control (names, AZs).
* Values may be unknown. Iterating over another resource map works, because its keys
  are known: `for_each = aws_s3_bucket.this` in `modules/data_lake` attaches companion
  resources to every bucket with the same keys.
* Filtered for_each: `{ for k, j in var.jobs : k => j if j.schedule != null }` creates
  Glue triggers only for scheduled jobs (`modules/glue_catalog/main.tf`).
* `fileset()` + `for_each` uploads every DAG file (`modules/orchestration/main.tf`).

Modules accept `count` and `for_each` too, e.g. one `data_lake` per business domain.

### 6.3 `depends_on`

Only for hidden dependencies (doc 01, section 7). Overusing it makes plans slower and
can turn known values into unknown ones ("known after apply") because Terraform must
wait for the dependency.

### 6.4 `lifecycle`

```hcl
lifecycle {
  create_before_destroy = true      # new SG first, then delete old (no downtime)
  prevent_destroy       = true      # plan fails if this would be destroyed
  ignore_changes        = [tags["LastScanned"]]   # someone else manages this
  replace_triggered_by  = [aws_s3_object.job_script.version_id]
  precondition {                    # checked before apply
    condition     = var.athena_results_bucket != null
    error_message = "..."
  }
  postcondition {                   # checked after apply, can use self
    condition     = self.publicly_accessible == false
    error_message = "..."
  }
}
```

In this repo:

* `create_before_destroy` on every security group (ENIs reference SGs; destroying first
  would fail or cause an outage). Note `name_prefix` instead of `name`: two SGs cannot
  share a name, and create-before-destroy needs both to exist briefly.
* `prevent_destroy` on the state bucket and lock table (`terraform/bootstrap`). It must
  be a **literal** - you cannot write `prevent_destroy = var.is_prod`. A common pattern
  is to protect data stores with provider-side settings instead (deletion protection,
  `force_destroy = false`) which *can* be variables.
* `precondition` on the Athena workgroup and the MSK cluster for cross-variable rules.

### 6.5 `provider` (aliases)

```hcl
provider "aws" {
  alias  = "dr"
  region = "eu-central-1"
}
resource "aws_s3_bucket" "replica" {
  provider = aws.dr
  bucket   = "..."
}
# modules: providers = { aws = aws.dr }
```

Used for multi-region (DR replicas, CloudFront certificates in us-east-1) and
multi-account (an aliased provider with `assume_role` into another account).

## 7. `dynamic` blocks

Arguments can be computed, but **nested blocks** need `dynamic` to be generated:

```hcl
dynamic "transition" {
  for_each = var.zones[each.key].transitions        # list of objects
  content {
    days          = transition.value.days            # iterator = block name
    storage_class = transition.value.storage_class
  }
}
```

Patterns used here:

* **Optional block**: `for_each = var.x == null ? [] : [var.x]` (lifecycle
  `expiration`, IAM statements for an optional Athena workgroup).
* **Optional statement in a policy document**: `for_each = length(list) > 0 ? [1] : []`
  (`modules/kms/main.tf`).
* **Map to blocks**: `config_parameter` from a map in `modules/warehouse/main.tf`
  (`config_parameter.key`, `config_parameter.value`).
* **Nested dynamic**: a dynamic `condition` inside a dynamic `statement` in the KMS key
  policy.

Do not overuse `dynamic`: if the block always exists, write it plainly. Readability
beats cleverness.

## 8. Expressions you will be asked about

```hcl
[for s in aws_subnet.private : s.id]                 # list comprehension
{ for k, b in aws_s3_bucket.this : k => b.arn }      # map comprehension
aws_subnet.private[*].id                             # splat (lists/count only)
one(aws_iam_role.analyst[*].arn)                     # 0 or 1 -> value or null
try(aws_x.this.endpoint[0].address, null)            # fallback on error
can(regex("^[0-9]{12}$", var.account_id))            # bool: did it succeed?
cidrsubnet("10.10.0.0/16", 4, 1)                     # "10.10.16.0/20"
merge(var.tags, { Name = "x" })                      # right-most wins
flatten([for z in values(var.zones) : z.transitions])
```

`cidrsubnet(prefix, newbits, netnum)`: a /16 plus 4 new bits is a /20; netnum picks
which /20 (0 = 10.10.0.0/20, 1 = 10.10.16.0/20, 2 = 10.10.32.0/20). The networking
test asserts exactly that.

## 9. Checks and conditions: which tool for which rule?

| Mechanism | When evaluated | Effect on failure |
|---|---|---|
| `variable` validation | plan, on input | error |
| `precondition` | plan/apply, per resource | error |
| `postcondition` | after the resource is read | error |
| `check` block | end of plan/apply | **warning** only |
| tfguard/Checkov/Conftest | CI | pipeline fails |

`environments/*/checks.tf` warns (but does not block) when prod has a single NAT
gateway or no alert subscribers. Warnings are for "probably wrong", errors for
"definitely wrong".

## Common pitfalls

* `count` over a list of names (index shifting).
* Module with 60 pass-through variables: it is a wrapper, not an abstraction.
* Outputs returning whole resource objects (couples callers to internals).
* Variables without types (`any`) and without validation.
* Configuring a `provider` inside a child module: it can then not be used with
  `count`/`for_each`, and removing the module later becomes painful.
* `depends_on` on a module: every resource in it waits for everything in the
  dependency, which can make values unknown and plans noisy.

## Check yourself

1. Why does `modules/data_lake` not have a variable to disable encryption?
2. When should you use `count` and when `for_each`? What breaks with `count` lists?
3. What are the requirements on a `for_each` value?
4. How do you express a rule involving two variables in Terraform 1.7?
5. Why must `prevent_destroy` be a literal, and what can you use instead?
6. Show how to make a nested block optional.
7. Why do security groups here use `name_prefix` with `create_before_destroy`?

### Answers

1. The module encodes the platform's security standard. Making encryption optional
   would allow unencrypted buckets; only legitimate variations are parameters.
2. `count` for 0/1 flags or truly identical copies; `for_each` for collections keyed
   by stable identifiers. With `count` over a list, removing an element shifts indexes
   and causes updates/replacements of unrelated instances.
3. It must be a map or a set of strings, with keys known at plan time (values may be
   unknown).
4. A `lifecycle { precondition }` on a resource or a `check` block (validation blocks
   can only reference their own variable before 1.9).
5. Lifecycle arguments are processed before expressions are evaluated, so they must be
   static. Use provider-side protection that accepts variables: deletion protection,
   `force_destroy = false`, or policy checks in CI.
6. `dynamic "x" { for_each = var.v == null ? [] : [var.v]; content { ... } }`.
7. Create-before-destroy needs the old and new group to coexist; SG names must be unique
   per VPC, so a generated name from a prefix avoids the conflict.
