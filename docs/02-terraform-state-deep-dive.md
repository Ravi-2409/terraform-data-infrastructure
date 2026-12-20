# 02 - Terraform State: Remote State, Locking, Drift and State Surgery

State is the part of Terraform that interviewers probe hardest, because it is where
production incidents happen. This doc explains what state is, why it is remote and
locked, how drift appears, and how to perform "state surgery" safely with `import`,
`moved`, `state mv`, `state rm` and `removed`.

## 1. What state is

Terraform state is a JSON document that maps **addresses in your code** to **real
objects in the cloud**, plus the last known attributes of those objects.

```
 code address                                   real object
 ---------------------------------------------  ------------------------------------
 module.data_lake.aws_s3_bucket.this["raw"]  -> bucket fernwood-dev-111111111111-raw
 module.kms.aws_kms_key.this                 -> key 0f0e0d0c-0b0a-...
 module.warehouse.aws_redshiftserverless_...  -> workgroup fernwood-dev-wg
```

A trimmed state entry looks like this:

```json
{
  "module": "module.data_lake",
  "mode": "managed",
  "type": "aws_s3_bucket",
  "name": "this",
  "instances": [
    {
      "index_key": "raw",
      "attributes": {
        "id": "fernwood-dev-111111111111-raw",
        "arn": "arn:aws:s3:::fernwood-dev-111111111111-raw",
        "force_destroy": false
      },
      "dependencies": []
    }
  ]
}
```

### Why Terraform needs state at all

1. **Identity mapping.** Many resources cannot be found from config alone. A KMS key
   is identified by a random UUID that only exists after creation; without state,
   Terraform could not know which key is "the platform key".
2. **Ownership.** State is the list of what Terraform manages. If a resource is removed
   from code but still in state, Terraform plans to delete it. Objects not in state
   are ignored, even if they look similar.
3. **Performance.** Attributes are cached so large configurations do not need every
   value re-read for every operation (though `plan` refreshes by default).
4. **Dependencies for destroy.** When you delete a resource from code, its config is
   gone; state still records its dependencies so it is destroyed in the right order.
5. **Metadata**: `serial` (increments on every write), `lineage` (a UUID identifying
   this state's history, so two unrelated states are never mixed), Terraform version.

### State can contain secrets

Any attribute the provider returns is stored, in plain text inside the JSON: generated
passwords, database connection strings, private keys from `tls_private_key`. Marking an
output `sensitive = true` only hides it from CLI output, **not** from state.
Consequences:

* State never goes into Git (`.gitignore`: `*.tfstate`, `*.tfstate.*`).
* The state bucket is encrypted with a dedicated KMS key, versioned and access to it is
  restricted (see `terraform/bootstrap/main.tf`).
* Prefer designs where secrets never enter state. This repo's warehouse uses
  `manage_admin_password = true`, so AWS generates the Redshift admin password inside
  Secrets Manager; state only holds the secret's **ARN** (doc 06).

## 2. Remote state and the S3 backend

With the default `local` backend, state is `terraform.tfstate` on your laptop. That
breaks as soon as two people (or a person and CI) work on the same stack:

* There is no shared source of truth: each copy diverges.
* Laptops get lost; state with secrets leaks.
* Nothing stops two applies running at the same time.

A **remote backend** stores state centrally. This repo uses the S3 backend:

```hcl
# terraform/environments/dev/versions.tf
terraform {
  backend "s3" {}            # "partial configuration": values come from a file
}
```

```hcl
# terraform/environments/dev/backend.hcl
bucket         = "fernwood-tfstate-111111111111-eu-west-1"
key            = "data-platform/dev/terraform.tfstate"
region         = "eu-west-1"
dynamodb_table = "fernwood-tfstate-locks"
encrypt        = true
kms_key_id     = "alias/fernwood-tfstate"
```

```bash
terraform -chdir=terraform/environments/dev init -backend-config=backend.hcl
```

Why partial configuration? Backend blocks cannot use variables (the backend is
initialised before variables are evaluated). Keeping values in `backend.hcl` lets the
same code point at different buckets per account without editing `.tf` files.

### The bootstrap chicken-and-egg problem

The state bucket must exist before any stack can use it, so who creates the bucket?
`terraform/bootstrap` does, using **local** state on its first run. Afterwards you can
migrate the bootstrap's own state into the bucket it created
(`terraform init -migrate-state`) or keep that tiny local state safe elsewhere. The
bootstrap stack itself follows every rule the platform follows: versioning (every state
write is a recoverable version), SSE-KMS, public access block, TLS-only policy,
`prevent_destroy`, and a bucket policy that denies `s3:DeleteBucket` to everyone.

### State layout: one state per environment per stack

```
s3://fernwood-tfstate-111111111111-eu-west-1/     (dev account)
  data-platform/dev/terraform.tfstate

s3://fernwood-tfstate-222222222222-eu-west-1/     (prod account)
  data-platform/prod/terraform.tfstate
```

Each environment has its own state in its own account. A bad dev apply cannot touch
prod state, and dev credentials cannot even read it. Large organisations split further
by **blast radius** and **rate of change**: e.g. `network`, `data-platform`,
`analytics-apps` as separate stacks, wired together with outputs/data sources.
Smaller states also plan faster.

## 3. Locking

Two concurrent applies on the same state can corrupt it (both read serial 41, both
write serial 42 with different content) or create duplicate resources. Terraform
**locks** state before any operation that could write it (`plan`, `apply`, `destroy`,
`import`, `state` commands).

With the S3 backend, the classic lock is a DynamoDB item:

```
 terraform apply (CI)                     DynamoDB table fernwood-tfstate-locks
    |                                     +--------------------------------------+
    |-- PutItem LockID=<bucket>/<key> --> | LockID | Info(who, op, when, id)     |
    |   (conditional: must not exist)     +--------------------------------------+
    |-- read state, plan, apply, write state to S3
    |-- DeleteItem LockID ------------------> lock released

 terraform plan (laptop, same time)
    |-- PutItem ... -> ConditionalCheckFailed
    '-- "Error acquiring the state lock" (retries for -lock-timeout, then fails)
```

The table only needs a string hash key named `LockID` and costs pennies with
on-demand billing (`terraform/bootstrap/main.tf`). A second item with suffix `-md5`
stores a digest of the state to detect inconsistent reads.

> Newer Terraform versions (1.10+) can lock with a lock file in the S3 bucket itself
> (`use_lockfile = true`, using S3 conditional writes), and 1.11 deprecates
> `dynamodb_table`. The DynamoDB approach in this repo still works and is what most
> existing platforms use; migrating is a backend config change plus `init -reconfigure`.

Operational tips:

* CI uses `-lock-timeout=5m` so a short overlap waits instead of failing.
* GitHub Actions `concurrency` groups serialise applies per environment
  (`.github/workflows/terraform.yml`), so the lock is the second line of defence.
* Never cancel a running apply in CI (`cancel-in-progress: false`): a killed process
  leaves a stale lock and possibly half-written changes.
* A stale lock is removed with `terraform force-unlock <LOCK_ID>`, only after confirming
  that no process holds it (doc 09 has the runbook).

## 4. Drift

**Drift** is any difference between the real infrastructure and what state/code say.

Sources of drift:

* Someone changes a setting in the console ("just for a quick test").
* Another tool or automation modifies the resource (e.g. a security tool adds a tag).
* AWS itself changes a default or a computed value.
* A resource is deleted outside Terraform.

How Terraform sees it:

```
 code  : versioning = Enabled
 state : versioning = Enabled      (last apply)
 AWS   : versioning = Suspended    (someone clicked)

 plan (refresh) -> state now says Suspended -> diff with code -> "~ update in place"
```

Useful commands:

* `terraform plan` - shows drift *and* intended changes mixed together, plus a
  "Objects have changed outside of Terraform" note.
* `terraform plan -refresh-only` - shows **only** drift; `apply -refresh-only` accepts
  reality into state without changing infrastructure.
* `terraform plan -detailed-exitcode` - exit code 0 = no changes, 2 = changes, 1 =
  error. A nightly CI job that runs this on `main` is a cheap **drift detector**.

How to respond to drift:

| Situation | Action |
|---|---|
| Unauthorised manual change | apply to revert; find out why |
| Legitimate emergency fix | port it into code, then plan shows no diff |
| Attribute managed by another system | `lifecycle { ignore_changes = [...] }` |
| Resource deleted outside TF | plan recreates it; investigate first |

Prevent drift culturally (read-only console roles for humans in prod) and technically
(SCPs, only the CI apply role can change platform resources).

## 5. State surgery

Sometimes you must change state without changing infrastructure: refactoring code,
adopting existing resources, or handing a resource to another stack. Since Terraform
1.5-1.7 most of this can be done **declaratively, in code, reviewed in a plan**. Prefer
those blocks; use the imperative CLI commands only for one-off emergencies.

### 5.1 Refactoring: `moved` blocks (and `terraform state mv`)

Renaming a resource or module changes its address. Without help, Terraform sees "old
address gone, new address added" and plans **destroy + create**. For a bucket with
5 TB of data that is a disaster.

```hcl
# terraform/environments/dev/moved.tf
moved {
  from = module.lake
  to   = module.data_lake
}
```

The plan then shows `module.lake... has moved to module.data_lake...` and no
destroy. Other uses:

```hcl
moved {                                   # count -> for_each migration
  from = aws_subnet.private[0]
  to   = aws_subnet.private["eu-west-1a"]
}

moved {                                   # extracting code into a module
  from = aws_s3_bucket.raw
  to   = module.data_lake.aws_s3_bucket.this["raw"]
}
```

Keep `moved` blocks until every state that might contain the old address has been
applied (for a shared module: until all consumers upgraded). A `moved` block whose
`from` does not exist in state is simply a no-op.

The imperative equivalent:

```bash
terraform state mv 'module.lake' 'module.data_lake'
```

It changes state immediately, without review, and every environment needs the same
command run by hand. That is why `moved` blocks won.

### 5.2 Adopting existing resources: `import` blocks (and `terraform import`)

Fernwood Pay has log groups created by hand before IaC. To manage them:

```hcl
# terraform/environments/dev/imports.tf
import {
  for_each = var.legacy_log_group_imports     # map: key => log group name
  to       = aws_cloudwatch_log_group.legacy[each.key]
  id       = each.value
}

resource "aws_cloudwatch_log_group" "legacy" {
  for_each          = var.legacy_log_group_imports
  name              = each.value
  retention_in_days = var.log_retention_days
  kms_key_id        = module.kms.key_arn
}
```

Workflow:

1. Add `{ app_logs = "/legacy/payments-app" }` to the tfvars map.
2. `terraform plan` shows `will be imported` plus any update needed to match code (here:
   set retention and the KMS key).
3. Review and apply. Nothing is recreated.

`import` blocks exist since 1.5; `for_each` on them since 1.7 (why this repo requires
`>= 1.7`). `terraform plan -generate-config-out=generated.tf` can even write a first
draft of the resource block for you. Each resource type documents its **import ID**
format (bucket name for S3, key ID for KMS, `role-name` for IAM roles, composite IDs
like `sg-123_ingress_tcp_443_443_10.0.0.0/16` for some legacy types).

The legacy CLI command `terraform import aws_cloudwatch_log_group.legacy["app"] /legacy/x`
writes to state immediately and requires you to write matching config first; with no
plan to review, it is easy to import into the wrong address.

### 5.3 Forgetting resources: `removed` blocks (and `terraform state rm`)

To stop managing a resource **without destroying it** (e.g. handing an S3 bucket to
another team's stack):

```hcl
removed {                       # Terraform >= 1.7
  from = aws_s3_bucket.handover
  lifecycle {
    destroy = false             # forget it, do not delete it
  }
}
```

Imperative equivalent: `terraform state rm 'aws_s3_bucket.handover'`. The other team
then `import`s it into their state. If you only deleted the block from code, Terraform
would plan to **delete** the bucket.

### 5.4 Other state commands

| Command | Use |
|---|---|
| `terraform state list` | all addresses in state |
| `terraform state show ADDR` | attributes of one instance |
| `terraform state pull > backup.json` | download state (backup first!) |
| `terraform state push` | upload state; dangerous, last resort |
| `terraform apply -replace=ADDR` | force recreation of one object |
| `terraform force-unlock ID` | remove a stale lock |

`-replace` replaced the old `terraform taint` command: e.g. recreate a broken NAT
gateway with `terraform apply -replace='module.networking.aws_nat_gateway.this["eu-west-1a"]'`.

### Golden rules of state surgery

1. **Back up first**: `terraform state pull > state-$(date +%s).json`. (S3 versioning
   is your second backup.)
2. **Stop the pipeline** (or hold the lock) so nothing applies concurrently.
3. **Prefer declarative blocks** reviewed in a PR over CLI commands.
4. **Verify with a plan** afterwards: the goal is "No changes" or only the intended
   ones.
5. **Never hand-edit the JSON** unless restoring from backup with support of the team.

## 6. Reading outputs from other states

Stacks often need values from other stacks. Two options:

```hcl
data "terraform_remote_state" "network" {      # reads the whole other state
  backend = "s3"
  config = {
    bucket = "fernwood-tfstate-111111111111-eu-west-1"
    key    = "network/dev/terraform.tfstate"
    region = "eu-west-1"
  }
}
# use: data.terraform_remote_state.network.outputs.vpc_id
```

* `terraform_remote_state` couples you to the other stack's state location and needs
  read access to the whole state (which may include secrets).
* Looking up by tags/names with normal data sources (`data "aws_vpc"`) or publishing
  values in SSM Parameter Store decouples stacks better. Many teams prefer that.

## Common pitfalls

* Two pipelines pointing at the same state key (copy-paste of `backend.hcl`). The
  tfguard test `test_environment_backend_and_tags` asserts each environment's key
  contains its own name.
* Running `terraform state rm` and forgetting the resource still exists, then creating
  a duplicate.
* Refactoring `count` to `for_each` without `moved` blocks: Terraform destroys and
  recreates every instance.
* Treating `sensitive = true` as encryption.
* Granting the CI plan role write access to all objects in the state bucket of another
  environment.

## Check yourself

1. Give three reasons Terraform needs state.
2. Why is state remote, and what does locking protect against?
3. How do you detect drift without risking any change?
4. You renamed `module "lake"` to `module "data_lake"`. What happens with and without a
   `moved` block?
5. What is the difference between `removed { lifecycle { destroy = false } }` and
   deleting the resource block?
6. Why does the S3 backend use `backend.hcl` instead of variables?
7. A secret appears in state. Does `sensitive = true` fix that? What does?

### Answers

1. Mapping code addresses to real object IDs; knowing what Terraform owns (so removed
   config means delete); caching attributes for performance; storing dependencies for
   correct destroy order; serial/lineage to protect history.
2. So that a team and CI share one source of truth that is backed up, encrypted and
   access-controlled. Locking prevents concurrent writes that corrupt state or create
   duplicate infrastructure.
3. `terraform plan -refresh-only` (or `plan -detailed-exitcode` in a scheduled job): it
   reports differences without changing infrastructure.
4. Without: plan destroys everything under `module.lake` and creates it again under
   `module.data_lake` (data loss for buckets). With: state addresses are rewritten and
   the plan shows only "has moved to".
5. `removed` with `destroy = false` drops the resource from state and leaves it running.
   Deleting the block makes Terraform plan to destroy the real resource.
6. Backend configuration is processed during `init`, before variables exist, so it
   cannot use variables. Partial configuration files supply per-environment values.
7. No. `sensitive` only redacts CLI output. Avoid secrets in state (AWS-managed
   passwords, Secrets Manager references), and encrypt plus restrict the state bucket.
