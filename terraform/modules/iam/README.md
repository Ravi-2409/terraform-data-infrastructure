# Module: iam

Shared least-privilege roles: Glue (read raw, write curated/analytics), ingestion Lambda
(write `raw/landing/` only) and analysts (read curated/analytics, Athena workgroup,
optional Redshift temporary credentials, MFA required). All policies come from
`data "aws_iam_policy_document"`; optional statements use `dynamic` blocks.
Every role lives under `var.iam_path` so the CI apply role can be limited to that path.
