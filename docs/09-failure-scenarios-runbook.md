# 09 - Failure Scenarios: a Runbook

Things go wrong in Terraform in a small number of recurring ways. Knowing the symptoms,
the diagnosis and the safe fix for each is what separates someone who has *used*
Terraform from someone who has *operated* it. Each scenario below follows the same
shape: **symptom -> diagnosis -> fix -> prevention**.

General first response for any incident:

```bash
# 1. Stop automation for this environment (disable the workflow or hold the lock)
# 2. Back up state
terraform -chdir=terraform/environments/prod state pull > /tmp/prod-$(date +%s).json
# 3. Get facts before acting
terraform -chdir=terraform/environments/prod plan -refresh-only -var-file=prod.tfvars
```

## 1. State lock stuck

**Symptom**

```
Error: Error acquiring the state lock
Lock Info:
  ID:        6f1c2a3e-...
  Path:      fernwood-tfstate-222222222222-eu-west-1/data-platform/prod/terraform.tfstate
  Operation: OperationTypeApply
  Who:       runner@fv-az123-456
  Created:   2026-11-03 02:14:07 UTC
```

**Diagnosis**

* Is a run *actually* in progress? Check GitHub Actions for a running/queued
  `apply-prod`, and teammates' terminals. The `Who` and `Created` fields tell you
  which machine took it and when.
* A lock is stale when its holder died: a CI job was cancelled or timed out, a runner
  crashed, a laptop went to sleep during `apply`.

**Fix**

```bash
terraform -chdir=terraform/environments/prod force-unlock 6f1c2a3e-...
```

Only after confirming nothing holds it. Then run a `plan`: if the dead process was in
the middle of an apply, some resources may have been created but not written to state
(see scenario 7). With the DynamoDB backend you could delete the item manually, but
`force-unlock` is the supported way.

**Prevention**: `cancel-in-progress: false` on apply jobs, generous `timeout-minutes`,
`-lock-timeout=5m` so short overlaps wait, and no laptop applies against shared envs.

## 2. Drift: someone changed things in the console

**Symptom**: a PR that only touched Glue shows an unexpected change:

```
  # module.data_lake.aws_s3_bucket_public_access_block.this["analytics"] will be
  # updated in-place
  ~ resource "aws_s3_bucket_public_access_block" "this" {
      ~ block_public_policy = false -> true
```

Plus the note: `Objects have changed outside of Terraform`.

**Diagnosis**

* `terraform plan -refresh-only` lists only drift.
* CloudTrail: search `PutPublicAccessBlock` / `DeleteBucketPolicy` events for that
  bucket to find who, when and from where.

**Fix**: decide per change:

* Unauthorised or accidental: apply to restore the code's state (here: re-enabling the
  public access block is urgent; do it, then investigate data exposure).
* A legitimate hotfix: put it into code in a PR so the plan becomes clean.
* Managed by another system on purpose: `lifecycle { ignore_changes = [...] }` for that
  attribute, with a comment saying who owns it.

**Prevention**: read-only console access in prod, SCPs/permission boundaries so only the
CI role can modify platform resources, nightly drift detection
(`plan -detailed-exitcode` exit code 2 opens an issue), AWS Config rules for critical
settings.

## 3. Provider upgrade breaks the plan

**Symptom**: after `terraform init -upgrade` (or a Renovate PR) the plan shows errors
or unexpected diffs:

```
Error: Unsupported argument
  on main.tf line 40: "buffer_size" is not expected here.
```

or dozens of resources "updated in-place" with attribute renames, or a perpetual diff
that never goes away after apply.

**Diagnosis**

* Read the provider CHANGELOG and upgrade guide for the version range you crossed.
  Major versions remove deprecated arguments (v5 renamed Firehose `buffer_size` to
  `buffering_size`; v4 split `aws_s3_bucket` into separate resources; v6 removes more).
* `git diff .terraform.lock.hcl` shows exactly which provider version changed.

**Fix**

* Roll back quickly: revert the lock file/constraint change, `terraform init`, plan.
* Then upgrade properly in a dedicated PR: fix deprecations first while still on the
  old version (deprecation **warnings** in `validate`/`plan` tell you what), bump the
  constraint, run `terraform init -upgrade`, and review plans in dev **and** prod.
* For state schema migrations the provider usually upgrades state automatically on the
  first apply; occasionally you need `moved`/`removed`/`import` blocks (e.g. the v4 S3
  split required importing the new sub-resources).

**Prevention**: pin with `~>` in roots and ranges in modules, commit
`.terraform.lock.hcl`, upgrade regularly in small steps, run module tests on the new
version in CI before merging.

## 4. "Resource already exists"

**Symptom**

```
Error: creating S3 Bucket (fernwood-prod-222222222222-raw): BucketAlreadyOwnedByYou
Error: creating IAM Role (fernwood-prod-glue): EntityAlreadyExists
```

**Diagnosis**: the object exists in AWS but not in this state. Causes: created by hand,
created by a previous apply whose state write failed, a `state rm` without cleanup,
or two stacks/environments generating the same name.

**Fix**: adopt it with an `import` block (doc 02), plan, apply. If it belongs to another
stack, rename yours instead.

**Prevention**: environment and account in every name; one state per name space;
never `state rm` without a plan for the real object.

## 5. Dependency, cycle and "unknown value" errors

**Symptom**

```
Error: Cycle: module.iam..., module.glue_catalog...
Error: Invalid for_each argument ... depends on resource attributes that cannot be
determined until apply
```

**Diagnosis and fix**

* **Cycle**: two resources reference each other directly or through modules. Break it
  by computing shared identifiers (names) in locals, splitting a resource (e.g. use a
  separate `aws_security_group_rule` instead of inline rules referencing each other),
  or moving the shared piece into a third module. This repo passes Glue database names
  from locals to both `iam` and `glue_catalog` for exactly this reason.
* **Unknown for_each keys**: keys must be known at plan time. Use keys you control
  (zone names, AZs) instead of IDs, or `-target` once to create the dependency first
  (last resort; it leaves the graph partially applied).

## 6. Accidental destroy or replace in a plan

**Symptom**: the plan says `1 to destroy` or `must be replaced` on a bucket, a
Redshift namespace or the KMS key.

**Diagnosis**: look for `# forces replacement` next to the attribute. Common causes:
renamed resource or module (missing `moved`), changed `count` index, changed an
immutable attribute (bucket name, namespace name, KMS key spec), or a variable that
changed a name prefix.

**Fix**: do not apply. Add a `moved` block, restore the immutable value, or plan a
migration (create new, copy data, switch, delete old) for genuinely immutable changes.

**Prevention**: `prevent_destroy` on critical resources, provider deletion protection,
`force_destroy = false`, a Conftest rule that fails plans deleting stateful resource
types in prod, and a second reviewer for any replace of a stateful resource.

**If it already happened**: S3 versioning does not help if the *bucket* was deleted
(`force_destroy = false` prevents deleting non-empty buckets, which is why it matters).
KMS keys cannot be deleted immediately: cancel the scheduled deletion within the
waiting window (`aws kms cancel-key-deletion`); that 7-30 day window exists exactly for
this. Redshift: restore from a recovery point/snapshot.

## 7. Apply failed half-way

**Symptom**: `apply` errors after creating some resources (AWS throttling, a quota, a
missing KMS permission, a timeout).

**Diagnosis**: Terraform writes state after every resource, so successfully created
resources are recorded. A resource being created when the process died may exist in
AWS but not in state (a "dangling" object), or be recorded as **tainted** (created but
not fully configured: it will be replaced next apply).

**Fix**: fix the root cause, then `plan` and `apply` again; Terraform continues from
where it stopped. Handle dangling objects with `import`. If a tainted resource should
be kept, `terraform untaint ADDR`.

**Prevention**: smaller changes per apply, service quota checks, retries in the
provider (`max_retries`), sufficient CI timeouts (MWAA environments can take 30-60
minutes to create).

## 8. State corruption or loss

**Symptom**: `state snapshot was created by Terraform vX, which is newer than current`,
JSON errors, an empty state after a bad `state push`, or a wrong backend key making
Terraform want to create everything.

**Fix**

* Wrong backend key: fix `backend.hcl`, `terraform init -reconfigure`.
* Corrupted or overwritten state: restore a previous **object version** from the
  versioned S3 bucket (that is why the bootstrap enables versioning and keeps 50
  versions), then `plan` to verify. Hold the lock while doing it.
* Newer-version state: upgrade Terraform to at least that version (state cannot be
  downgraded). Pin `required_version` and the CI `TF_VERSION` so this does not happen.

## 9. AccessDenied in plan or apply

**Symptom**: `AccessDenied ... kms:GenerateDataKey` while Firehose delivers, or
`not authorized to perform: iam:CreateRole on resource: arn:aws:iam::...:role/foo`.

**Diagnosis**

* Which principal? Plan role, apply role or a service role at runtime?
* For KMS: the **key policy** must allow the principal (directly or via the root
  delegation statement plus an IAM policy). Service principals need the key-policy
  statement (`modules/kms`).
* For CI: the apply role can only manage IAM under `/data-platform/`. A role without
  `path = var.iam_path` fails here by design (tfguard TFG052 catches it earlier).
* CloudTrail error events and the IAM policy simulator help.

## 10. Plan works locally but not in CI (or vice versa)

Typical causes: different Terraform/provider versions (pin both, commit the lock file
with checksums for the CI platform: `terraform providers lock -platform=linux_amd64
-platform=darwin_arm64`), different credentials/account (`allowed_account_ids` makes
this explicit), missing `-var-file`, or local `*.auto.tfvars` files not in Git.

## 11. Slow plans

A plan that took 2 minutes now takes 15. Causes: the state grew (thousands of
resources refreshed one API call each), API throttling, many data sources. Fixes: split
the stack by blast radius and change frequency, raise `-parallelism` carefully (risk of
throttling), use `-refresh=false` for quick local iterations (never for the final
reviewed plan), remove unnecessary data sources.

## Quick reference

| Problem | First command |
|---|---|
| Stuck lock | `terraform force-unlock <ID>` (after checking) |
| Drift | `terraform plan -refresh-only` |
| Adopt existing | `import { to = ..., id = ... }` + plan |
| Rename | `moved { from = ..., to = ... }` |
| Stop managing | `removed { from = ... lifecycle { destroy = false } }` |
| Recreate one | `terraform apply -replace=ADDR` |
| Bad state | restore S3 object version, then plan |
| Provider break | revert lock file, then upgrade in its own PR |

## Check yourself

1. How do you decide whether a state lock is safe to force-unlock?
2. A plan shows `must be replaced` on a bucket after a refactor. What is the likely
   cause and fix?
3. An apply failed half-way. What is in state, and what do you do next?
4. How do you recover from an overwritten state file?
5. A provider upgrade produced "Unsupported argument". What is your process?

### Answers

1. Confirm the lock holder is not running: check CI runs and the `Who`/`Created`
   info, ask the team. Only then `force-unlock`, followed by a plan.
2. The address changed (renamed resource/module or count-to-for_each) without a
   `moved` block; add the `moved` block so state is re-addressed instead of
   destroy/create.
3. Everything completed is in state; the in-flight resource may be tainted or exist
   only in AWS. Fix the cause, plan, apply again; import dangling objects.
4. Restore the previous version of the state object from the versioned bucket while
   holding the lock, then plan and verify no unexpected changes.
5. Revert to restore service; then in a dedicated PR read the changelog, fix
   deprecations, bump the constraint, `init -upgrade`, commit the lock file, and review
   plans in every environment.
