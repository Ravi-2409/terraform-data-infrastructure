# 05 - The Data Platform, Module by Module

Docs 01-04 taught Terraform. This doc explains the **AWS data platform** the code
builds: what each AWS service does, why it was chosen, how the module configures it,
and what a senior engineer would watch out for. Read it with the module's `main.tf`
open next to it.

## 1. The big picture

```
                    producers (payment services, batch drops)
                                  |
                 PutRecordBatch   |   (optional: Kafka clients -> MSK Serverless)
                                  v
 +---------------- VPC (private subnets, 3 AZs, endpoints) -----------------------+
 |                                                                                |
 |  Kinesis Data Firehose --gzip, 64MB/300s--> S3 RAW (ingest_date=YYYY-MM-DD/)   |
 |                                               |                                |
 |                         Glue crawler (hourly) |  tables in Glue Data Catalog   |
 |                                               v                                |
 |  MWAA (Airflow DAG) --starts--> Glue Spark job: type, dedupe --> S3 CURATED    |
 |                                                                   |           |
 |                              Athena (analysts workgroup) <--------+           |
 |                              Redshift Serverless (COPY/Spectrum) <-+--> marts  |
 |                                                                   S3 ANALYTICS |
 +--------------------------------------------------------------------------------+
   KMS CMK encrypts everything  |  IAM least privilege  |  CloudWatch + SNS alerts
```

Fernwood Pay's analytics team ingests card transaction events near-real-time, curates
them hourly/daily and serves analysts through Athena and Redshift. Everything above is
created by `terraform/environments/<env>/main.tf` calling nine modules.

## 2. `modules/kms` - one customer managed key

**What KMS is**: AWS Key Management Service stores encryption keys in HSMs. Services
like S3 use **envelope encryption**: KMS generates a data key, S3 encrypts the object
with it and stores the data key encrypted under your KMS key. To read the object, the
caller needs `s3:GetObject` **and** `kms:Decrypt` on the key.

**Why a customer managed key (CMK)** instead of the AWS managed `aws/s3` key:

* You write the **key policy**, so you decide who can decrypt. With the AWS managed key,
  anyone with S3 permissions can read.
* CloudTrail records every decrypt: who read card data and when.
* Disabling the key makes all data unreadable instantly ("crypto-shredding").
* Rotation (`enable_key_rotation = true`) re-keys yearly without re-encrypting data.

**Key policy design** (`modules/kms/main.tf`):

1. `EnableIamPoliciesInThisAccount` - lets IAM policies in this account grant key
   use. Without it, a key can become unmanageable.
2. Optional administrators (can manage, cannot use) and users (can use).
3. Service principals (CloudWatch Logs, Firehose, CloudWatch alarms, EventBridge,
   Budgets) with an `aws:SourceAccount` condition against the **confused deputy**
   problem: another account's resources cannot trick the service into using our key.

One key per environment keeps the example simple. Larger platforms use one key per
data domain or classification level so access can be granted per domain.

## 3. `modules/networking` - private by default

```
 VPC 10.10.0.0/16
 +--------------------+--------------------+--------------------+
 | eu-west-1a         | eu-west-1b         | eu-west-1c         |
 | private /20        | private /20        | private /20        |
 | 10.10.0.0/20       | 10.10.16.0/20      | 10.10.32.0/20      |
 | (public /24 + NAT  |  only if           |  enable_nat)       |
 +--------------------+--------------------+--------------------+
   route tables: 0.0.0.0/0 -> NAT (optional)  |  S3 prefix list -> gateway endpoint
   interface endpoints (ENIs in each subnet): sts logs glue kms secretsmanager firehose
```

* **Private subnets only** for data services. Nothing has a public IP.
* **S3 gateway endpoint**: free, adds a route to S3's prefix list in every private
  route table. Lake traffic never crosses the internet or a NAT. Without it, a Glue job
  reading 10 TB through a NAT gateway pays NAT data processing on every byte.
* **Interface endpoints** (PrivateLink): an ENI per AZ with a private DNS name for an
  AWS API. They cost per hour per AZ plus per GB, so choose the list consciously
  (`interface_endpoints` variable).
* **NAT gateway** (feature flag): needed for internet egress (PyPI for MWAA
  requirements, external APIs). `single_nat_gateway = true` in dev (one NAT,
  cheaper, single point of failure), one per AZ in prod (an AZ outage does not cut
  egress for the other AZs).
* **Default security group** adopted with no rules, so nothing accidentally uses an
  allow-all group.
* **Flow logs** to a KMS-encrypted log group: network audit trail and debugging tool
  ("why can't Glue reach the endpoint?" -> look for REJECT records).
* Subnets are `for_each` over AZ names with `cidrsubnet`, so adding an AZ never
  renumbers existing subnets.

## 4. `modules/data_lake` - zones and guard rails

### Zones

| Zone | Content | Lifecycle (dev / prod) |
|---|---|---|
| raw | immutable events as received | IA at 30 d, Glacier IR at 180 d; delete at 90 d / 7 y |
| curated | typed, deduplicated Parquet | Intelligent-Tiering at 90 d |
| analytics | marts, Athena results | none |
| artifacts | Glue scripts, temp, DAGs | old versions deleted at 30 d |

Raw is the **replayable source of truth**: if a curation bug is found, delete curated
partitions and re-run from raw. That is why raw is versioned and retained long in prod.

### Guard rails on every bucket

Since AWS provider v4, bucket settings are separate resources. The module attaches
them all with `for_each = aws_s3_bucket.this`:

* **Ownership controls `BucketOwnerEnforced`**: ACLs are disabled; only IAM and bucket
  policies grant access (AWS default for new buckets since 2023, made explicit here).
* **Public access block**, all four flags.
* **Versioning**: recovers from accidental deletes/overwrites; required by MWAA for
  its source bucket.
* **SSE-KMS with the CMK and S3 Bucket Keys**. Bucket Keys let S3 reuse a bucket-level
  data key for a while, cutting KMS requests (and cost) by up to 99%, important for
  Spark jobs writing millions of objects.
* **Lifecycle rules** with `dynamic "transition"`/`"expiration"` blocks, noncurrent
  version expiry (versioning without it grows storage forever) and abort of incomplete
  multipart uploads after 7 days (invisible, billed garbage otherwise).
* **Bucket policy** denying: any non-TLS request (`aws:SecureTransport = false`), TLS
  older than 1.2, uploads that request a non-KMS encryption header, and uploads naming
  a different KMS key. Default encryption already encrypts objects without a header;
  the policy stops clients from overriding it.

Why no S3 server access logging? Log target buckets only support SSE-S3, which
conflicts with the "SSE-KMS everywhere" rule. The audit trail is CloudTrail S3 data
events (configured centrally). That decision is recorded as a justified skip in
`.checkov.yaml`.

## 5. `modules/glue_catalog` - metadata, crawlers, Spark jobs, Athena

**AWS Glue Data Catalog** is a Hive-compatible metastore: databases and tables
(schema + S3 location + partitions) that Athena, Redshift Spectrum, EMR and Glue jobs
all share.

* **Databases** per zone (`fernwood_dev_raw`, `..._curated`, `..._analytics`).
* **Crawler** on `raw/events/transactions/`: infers the JSON schema, registers
  `ingest_date=...` folders as partitions. `CRAWL_NEW_FOLDERS_ONLY` keeps hourly runs
  cheap (AWS requires LOG/LOG schema change behaviour in that mode, so schema changes
  are logged rather than silently applied).
* **Security configuration**: SSE-KMS for job output, KMS for CloudWatch logs, and
  CSE-KMS for **job bookmarks** (the state that makes incremental processing work).
* **Spark job** (`glue/jobs/curate_transactions.py`): uploaded with `aws_s3_object`
  using `source_hash = filemd5(...)` (not `etag`, because an SSE-KMS object's ETag is
  not the MD5 of its content, which would cause a perpetual diff). Bookmarks on,
  `max_concurrent_runs = 1` so two runs never overwrite the same partitions, dynamic
  partition overwrite so a re-run is idempotent, and a dedup step because Firehose is
  at-least-once.
* **Scheduled triggers** only for jobs that define a `schedule` (filtered `for_each`).
  In prod the Airflow DAG orchestrates instead.
* **Athena workgroup** for analysts with `enforce_workgroup_configuration = true`
  (users cannot point results elsewhere or disable encryption) and
  `bytes_scanned_cutoff_per_query` (100 GiB default): a cost guard rail against
  `SELECT *` on an unpartitioned table. Athena bills per TB scanned.

## 6. `modules/iam` - least privilege

```
 role                 trusted by                    can do
 -------------------  ----------------------------  -----------------------------------
 <env>-glue           glue.amazonaws.com            read raw, write curated/analytics,
                      (aws:SourceAccount = us)      catalog on our dbs, KMS, own logs
 <env>-ingest-lambda  lambda.amazonaws.com          PutObject raw/landing/* only
 <env>-analyst        SSO permission-set roles      read curated+analytics, Athena wg,
                      + MFA condition               Redshift GetCredentials
```

Techniques:

* Policies from `data "aws_iam_policy_document"`, never inline JSON strings (tfguard
  TFG050).
* Resource-level scoping: Glue permissions on `catalog`, `database/<db>` and
  `table/<db>/*` ARNs; S3 per zone and prefix.
* Where an action does not support resources (`cloudwatch:PutMetricData`), restrict
  with a condition (`cloudwatch:namespace = Glue`).
* Every role under path `/data-platform/` and an optional **permissions boundary**: the
  CI apply role may only create roles under that path, so a compromised pipeline cannot
  mint an admin role elsewhere.
* Trust policies use `aws:SourceAccount` (services) or explicit principals + MFA
  (humans).

## 7. `modules/streaming` - Firehose (and optional MSK)

**Kinesis Data Firehose** is a fully managed "buffer and deliver" service. Producers call
`PutRecordBatch`; Firehose buffers until **64 MB or 300 s** (whichever first), gzips and
writes one object to S3. There are no shards or consumers to operate.

* `prefix = "events/transactions/ingest_date=!{timestamp:yyyy-MM-dd}/"`: Firehose
  expressions create Hive-style partitions the crawler understands. `!{...}` is a
  Firehose expression, not Terraform syntax.
* `error_output_prefix` separates records that failed (e.g. KMS denied) for replay.
* Server-side encryption of the stream with the CMK, plus SSE-KMS on delivered
  objects.
* The Firehose role trust uses `sts:ExternalId = <account id>` (AWS's recommended
  confused-deputy protection for Firehose).
* Buffer trade-off: larger buffers mean fewer, bigger files (better for Athena/Spark:
  the **small files problem**) but higher latency. The freshness alarm in
  `monitoring` fires if the oldest record waits more than 15 minutes.

**MSK Serverless** (Kafka) behind `enable_msk_serverless`: choose it when you need
replay from offsets, many independent consumers, exactly-once stream processing or
Kafka-compatible tools. IAM authentication on port 9098, no passwords. Firehose stays
cheaper and simpler for "land events in S3".

## 8. `modules/warehouse` - Redshift Serverless

* **Namespace** = storage, databases, users, encryption (CMK). **Workgroup** = compute
  (RPUs), network, endpoint. You pay for RPU-seconds while queries run plus storage.
* `manage_admin_password = true` + `admin_password_secret_kms_key_id`: AWS generates
  the admin password into Secrets Manager. No password in code, tfvars, CI logs or
  state. Humans use `redshift-serverless:GetCredentials` (temporary IAM-based DB
  credentials) through the analyst role instead of the admin user.
* `publicly_accessible = false`, private subnets in 3 AZs, `enhanced_vpc_routing = true`
  (COPY/UNLOAD traffic stays in the VPC via the S3 gateway endpoint; the security
  group therefore allows egress 443 to the S3 prefix list).
* **Usage limit**: daily RPU-hours with `breach_action` `deactivate` in dev (hard stop)
  and `emit-metric` in prod (alert, never cut off finance reporting).
* `config_parameter` via a dynamic block: `require_ssl`, user activity logging.
* A dedicated role for COPY and Redshift **Spectrum** (query S3 through the Glue
  catalog without loading).

## 9. `modules/orchestration` - MWAA behind a feature flag

**Amazon MWAA** is managed Apache Airflow: scheduler, workers (Celery on an AWS-owned
SQS queue), web server and metadata DB run in AWS's account with ENIs in your subnets.

* Feature flag `enabled`: every resource has `count = var.enabled ? 1 : 0` or an empty
  `for_each`. MWAA bills per hour even when idle, so dev keeps it off.
* DAGs are uploaded from `dags/` with `fileset()` + `for_each`; the bucket must be
  versioned (MWAA references object versions, e.g. for `requirements.txt`).
* Execution role: publish metrics, read the DAG prefix, write its own log groups, use
  the Celery queue, use the CMK only via SQS/S3 (`kms:ViaService`), and start **only the
  listed** Glue jobs and crawlers.
* Network: two private subnets, a self-referencing security group rule (MWAA's
  components talk to each other), egress to the VPC and to S3. Without NAT, MWAA needs
  interface endpoints for its own APIs and for SQS, Logs, CloudWatch and ECR; prod
  enables NAT.
* Note: some AWS-managed MWAA console policies assume bucket names starting with
  `airflow-`; the API accepts any versioned bucket, which is what this module uses.

The DAG (`dags/fernwood_daily_pipeline.py`) only orchestrates: crawl raw, then run the
curate job, each waiting for completion with retries. Compute stays in Glue.

## 10. `modules/monitoring` - one alert channel

* **SNS topic** encrypted with the CMK, with a topic policy that allows CloudWatch,
  EventBridge and Budgets to publish only on behalf of this account, and denies
  non-TLS publishing.
* **Metric alarms** are data: a `map(object)` variable, `for_each` creates one alarm
  per entry. The environment defines Firehose `DataFreshness > 900 s` and
  `DeliveryToS3.Success < 1`.
* **EventBridge rule** for `Glue Job State Change` with state FAILED/TIMEOUT/ERROR. Event
  rules react within seconds and need no metric math.
* **AWS Budget** filtered on the `Environment` cost-allocation tag with forecasted 80%
  and actual 100% notifications (the tag must be activated in the Billing console).

## 11. How the modules are wired

```
 kms --------------------------------------------------------+
  |                                                          |
  v                                                          v
 networking --> warehouse --(workgroup_arn)--> iam --(glue role)--> glue_catalog
  |                ^                            ^                       |
  |                |                            |                       v
  |           data_lake --(bucket arns/names)---+---------------> streaming
  |                                                                     |
  +----------------------------------------------> orchestration <------+
                                                         |
                                     monitoring <--------+ (job names, stream name)
```

The arrows are attribute references; Terraform derives creation order from them and
creates unrelated branches in parallel.

## 12. What it costs (order of magnitude, eu-west-1)

| Component | Idle cost driver | dev setting |
|---|---|---|
| NAT gateway | ~USD 0.05/h each + per GB | off |
| Interface endpoints | ~USD 0.01/h per AZ each + per GB | 6 x 3 AZs |
| MWAA mw1.small | ~USD 0.50/h | off |
| Redshift Serverless | per RPU-hour when queries run | 8 RPU, 24 RPU-h/day cap |
| Firehose, Glue, Athena | per GB / DPU-hour / TB scanned | usage-based |
| S3 + KMS | per GB-month / per 10k requests | Bucket Keys on |

Interface endpoints are the surprise line item in many dev accounts: 6 endpoints x 3
AZs is ~18 ENI-hours per hour. Trim the list in dev if cost matters more than avoiding
NAT. Always confirm current prices on the AWS pricing pages.

## Common pitfalls

* Forgetting the KMS key policy: S3 works but Firehose or CloudWatch Logs fail with
  `AccessDenied` on `kms:GenerateDataKey`.
* Reading S3 through a NAT gateway instead of the gateway endpoint.
* Crawlers with default `UPDATE_IN_DATABASE` silently changing column types used by
  dashboards.
* Glue jobs without bookmarks or idempotent writes: retries duplicate data.
* Redshift admin password in tfvars (and therefore in state and CI logs).
* MWAA in private subnets with neither NAT nor endpoints: the environment never becomes
  available.

## Check yourself

1. Why does reading an SSE-KMS object require two permissions?
2. Why is the S3 gateway endpoint important for a data platform's cost?
3. Why does the Glue script upload use `source_hash` rather than `etag`?
4. What problem do Firehose buffering hints trade off?
5. How does the warehouse module avoid a plaintext admin password?
6. What makes `modules/orchestration` cost nothing when disabled?
7. Name two ways this repo limits Athena or Redshift cost.

### Answers

1. Envelope encryption: S3 stores the object encrypted with a data key that is itself
   encrypted under the KMS key; the reader needs `s3:GetObject` and `kms:Decrypt`.
2. Without it, S3 traffic from private subnets goes through a NAT gateway billed per
   GB processed; the gateway endpoint is free and keeps traffic private.
3. With SSE-KMS the object's ETag is not the MD5 of the content, so comparing `etag`
   to `filemd5()` would always differ; `source_hash` triggers re-uploads only when the
   local file changes.
4. Latency vs file size/count: bigger buffers produce fewer, larger objects (better
   query performance, fewer requests) but data arrives later.
5. `manage_admin_password = true` makes AWS generate and store the password in Secrets
   Manager (encrypted with the CMK); Terraform only sees the secret ARN.
6. Every resource uses `count = var.enabled ? 1 : 0` or an empty `for_each`, so the plan
   contains nothing for the module.
7. Athena `bytes_scanned_cutoff_per_query` with enforced workgroup settings; Redshift
   usage limit in RPU-hours per day; plus the monthly AWS Budget alert.
