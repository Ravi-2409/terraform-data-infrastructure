# Module: data_lake

One S3 bucket per lake zone (`for_each` over `var.zones`), each with the same
companion resources: ownership controls (ACLs off), public access block, versioning,
SSE-KMS default encryption with S3 Bucket Keys, lifecycle rules (dynamic
`transition`/`expiration` blocks) and a bucket policy that denies non-TLS traffic,
TLS < 1.2, non-KMS encryption headers and foreign KMS keys.

Outputs: `bucket_names`, `bucket_arns`, `bucket_ids` (maps keyed by zone).
Tests: `tests/data_lake.tftest.hcl`.
