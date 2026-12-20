# 08 - Terraform vs the Alternatives, Cost Management and Tagging

Interviewers love "why Terraform and not X?". This doc compares Terraform with
CloudFormation/CDK, Pulumi, Crossplane and OpenTofu, then covers cost control and
tagging strategy, and closes with disaster recovery and runtime guard rails.

## 1. The landscape

```
                     declarative engine underneath everything
   +----------------+----------------+-------------------+-----------------+
   | HCL (Terraform/| YAML/JSON      | general-purpose   | Kubernetes      |
   | OpenTofu)      | (CloudFormation| language (CDK,    | CRDs            |
   |                |  templates)    |  Pulumi, CDKTF)   | (Crossplane)    |
   +----------------+----------------+-------------------+-----------------+
   state: file in   state: managed   CDK: CloudFormation   state: the K8s
   your backend     by AWS (stacks)  Pulumi: its backend   API objects
```

## 2. Terraform vs AWS CloudFormation and AWS CDK

| Aspect | Terraform | CloudFormation / CDK |
|---|---|---|
| Clouds | any (thousands of providers) | AWS only |
| State | you host it (S3 + lock) | managed by AWS per stack |
| Language | HCL | YAML/JSON; CDK: TS/Python/Java |
| Preview | `plan` (detailed) | change sets (less detail) |
| New AWS features | often fast (provider releases weekly) | sometimes faster, sometimes slower |
| Rollback | none automatic: fix forward | automatic stack rollback on failure |
| Drift | `plan -refresh-only` | drift detection per stack |
| Non-AWS resources | yes (Snowflake, Datadog, GitHub) | via custom resources/registry |

When CloudFormation/CDK wins: an AWS-only shop that wants no state to manage, automatic
rollbacks, StackSets for deploying to every account in an organisation, or teams who
prefer writing TypeScript/Python constructs. When Terraform wins: multi-cloud or
multi-SaaS platforms (a data platform typically manages AWS **and** Snowflake/Databricks,
Datadog, GitHub, PagerDuty), one workflow for everything, a huge module ecosystem and a
detailed plan.

**CDK for Terraform (CDKTF)** lets you write TypeScript/Python that synthesises
Terraform JSON. It combines CDK's programming model with Terraform providers and state.

## 3. Terraform vs Pulumi

Pulumi uses general-purpose languages (Python, TypeScript, Go, C#, Java) with a
declarative engine: your program builds a resource graph; the engine diffs it with
state, just like Terraform.

| | Terraform | Pulumi |
|---|---|---|
| Language | HCL (limited, readable) | real programming languages |
| Abstractions | modules | classes, functions, packages |
| Testing | `terraform test`, Terratest | normal unit-test frameworks + mocks |
| State | your backend | Pulumi Cloud or self-managed backend |
| Providers | native | native + bridged Terraform providers |
| Secrets in state | plain text (encrypt the backend) | values marked secret are encrypted |

Pulumi wins when infrastructure needs heavy logic (loops over API results, complex
abstractions) or when developers prefer one language for app and infra. HCL's
constraint is also a feature: anyone can read it, there is less room for clever,
untestable code, and the talent pool is larger.

## 4. Terraform vs Crossplane

Crossplane extends Kubernetes: cloud resources become Kubernetes custom resources
(`kind: Bucket`), and controllers continuously reconcile them, like Deployments.

| | Terraform | Crossplane |
|---|---|---|
| Model | run on demand (CLI/CI) | continuous reconciliation |
| Drift | detected on next plan | corrected automatically |
| Requires | nothing but the CLI | a Kubernetes cluster to run it |
| Abstractions | modules | Compositions / XRDs (platform APIs) |
| Preview | rich plan | weaker (diff of manifests) |

Crossplane wins for platform teams already centred on Kubernetes that want to offer
self-service APIs (`kind: DataLakeZone`) to developers through GitOps tools like Argo
CD. Terraform wins when there is no Kubernetes control plane or when reviewers need a
precise plan before changes.

## 5. Terraform vs OpenTofu

In August 2023 HashiCorp moved Terraform from the open-source MPL 2.0 licence to the
Business Source License (BSL 1.1). The community forked the last MPL version (1.5.x)
as **OpenTofu**, a Linux Foundation project (later accepted into the CNCF). HashiCorp
was later acquired by IBM.

* OpenTofu is a drop-in replacement for most code (`tofu init/plan/apply`), uses the
  same providers (via its own registry mirror) and the same state format at the fork
  point.
* Since then they diverge: OpenTofu added client-side **state encryption** (1.7), early
  variable evaluation (variables in backend blocks and module sources, 1.8) and
  `for_each` on provider configurations (1.9); Terraform added features such as
  ephemeral values and write-only arguments (OpenTofu has `tofu test` too).
* Choose OpenTofu for licence reasons (e.g. building a competing product or a policy
  against BSL) or for its specific features. Choose Terraform for HCP Terraform
  integration or vendor support.

This repo's HCL (Terraform >= 1.7 features: `mock_provider`, `import` with
`for_each`, `removed`) is expected to run on OpenTofu 1.7+ as well; verify with
`tofu test` before switching.

## 6. Cost management with IaC

IaC makes cost **visible before it is spent**: every cost-relevant decision is a line
in a reviewed diff.

### Levers in this repo

| Lever | Where |
|---|---|
| Feature flags for hourly-billed services | `enable_nat_gateway`, `enable_mwaa`, `enable_msk_serverless` |
| Right-sizing per environment | `redshift_base_capacity`, `mwaa_environment_class` |
| Hard limits | Redshift usage limit, Athena bytes-scanned cutoff |
| Storage lifecycle | IA / Glacier IR / Intelligent-Tiering transitions, expirations |
| Request cost | S3 Bucket Keys (KMS calls), Firehose buffering (fewer PUTs) |
| Network cost | S3 gateway endpoint instead of NAT for lake traffic |
| Log cost | retention per environment (30 d vs 365 d) |
| Alerting | AWS Budget on the Environment tag (80% forecast, 100% actual) |

### Cost estimation in pull requests

**Infracost** reads the plan JSON and posts a cost diff on the PR ("+ USD 410/month:
NAT gateway x3, MWAA mw1.medium"). It fits right after the plan step in
`terraform.yml` and turns cost into a review topic. Policies can also fail a PR whose
monthly increase exceeds a threshold.

### FinOps vocabulary

* **Showback/chargeback**: reporting/billing costs to the team that caused them, which
  needs accurate tags.
* **Unit economics**: cost per transaction processed, per dashboard query, per TB
  curated. Data platforms should track cost per pipeline run.
* **Commitments**: Savings Plans / reserved capacity once usage is stable (Redshift
  Serverless has reservations; provisioned clusters have reserved nodes).

## 7. Tagging strategy

Tags answer "whose is this, what is it, what does it cost, how sensitive is it?".

```hcl
# environments/*/locals.tf
common_tags = {
  Project            = var.project            # fernwood
  Environment        = var.environment        # dev | prod
  Owner              = var.owner              # data-platform-team
  CostCenter         = var.cost_center        # CC-1042 (validated format)
  DataClassification = var.data_classification
  ManagedBy          = "terraform"            # do not click-edit me
  Repository         = var.repository         # where the code lives
}
```

How it is applied:

* **`default_tags` in the provider** puts these tags on every taggable resource created
  through it, including inside modules. Resource-level `tags` merge on top (resource
  wins on conflicts). In the plan, `tags_all` shows the merged result, which is what the
  `TAG-001` policy checks.
* Modules add only resource-specific tags (`Name`, `LakeZone`, `Tier`).
* `ManagedBy = terraform` tells humans "changes here will be reverted".

Limits and gotchas:

* Some resources are not taggable or do not support `default_tags` correctly
  (e.g. `aws_autoscaling_group` tags propagate differently; some resources show
  perpetual diffs when a tag key appears in both `default_tags` and `tags` with the
  same value - avoid duplicating keys).
* Tags must be **activated as cost allocation tags** in the Billing console before Cost
  Explorer and Budgets can filter on them; activation is not retroactive.
* AWS Organizations **tag policies** can enforce allowed values at the organisation
  level; SCPs can deny creating resources without required tags (e.g. condition
  `aws:RequestTag/CostCenter`), a runtime backstop for the CI policy.
* Validation in variables (`CC-[0-9]{4}`) catches typos that would break cost reports.

## 8. Disaster recovery and runtime guard rails (beyond this repo)

IaC is part of a DR plan: if a region fails, you can rebuild the platform elsewhere
from code. Data is the hard part:

* S3 **Cross-Region Replication** for raw and curated (needs a destination bucket and
  KMS key in the DR region, created with an aliased provider; skipped here with a
  documented Checkov reason).
* Redshift snapshots copied cross-region; Glue catalog re-created by crawlers or
  exported.
* State itself: the state bucket's versioning protects against bad writes; replicate it
  too if the DR plan requires applying from the DR region.

Runtime controls catch what the pipeline cannot: **SCPs** (deny disabling CloudTrail,
deny regions), **AWS Config rules/conformance packs** (e.g. `s3-bucket-ssl-requests-only`),
**Security Hub** findings, **Macie** for discovering card numbers in buckets,
**GuardDuty** for threats. A mature platform uses both: policy-as-code for fast
feedback, runtime controls as the last line of defence.

## Common pitfalls

* Choosing a tool by popularity instead of constraints (multi-cloud? K8s control plane?
  team language?).
* Treating cost as a finance problem rather than an engineering review topic.
* Tags typed by hand per resource (inconsistent spelling: `costcenter`, `Cost-Center`).
* Forgetting to activate cost allocation tags, then wondering why the budget is empty.

## Check yourself

1. Give two situations where CloudFormation/CDK would be the better choice.
2. What is the fundamental operating difference between Terraform and Crossplane?
3. Why did OpenTofu appear, and what is one feature it added?
4. How does `default_tags` interact with resource-level `tags`, and where can you see
   the result?
5. Name four cost levers implemented in this repo.
6. Why are SCPs or tag policies still useful if CI already checks tags?

### Answers

1. An AWS-only organisation that wants AWS-managed state and automatic rollback, or one
   deploying baseline stacks to every account with StackSets; also teams who prefer CDK
   constructs in TypeScript/Python.
2. Terraform runs on demand and detects drift on the next plan; Crossplane runs
   controllers in Kubernetes that continuously reconcile and correct drift.
3. HashiCorp relicensed Terraform under BSL in 2023; the community forked the last MPL
   version. OpenTofu added client-side state encryption (and early variable evaluation).
4. Provider `default_tags` merge with resource `tags`, resource tags winning on key
   conflicts; the merged map is `tags_all`, visible in plan JSON and state.
5. Feature flags for NAT/MWAA/MSK, Redshift usage limits, Athena scan cutoff, S3
   lifecycle transitions, S3 Bucket Keys, gateway endpoint instead of NAT, per-env log
   retention, AWS Budget alerts.
6. They also cover resources created outside the pipeline (console, other tools) and
   enforce at the API level, so they are a backstop if CI is bypassed.
