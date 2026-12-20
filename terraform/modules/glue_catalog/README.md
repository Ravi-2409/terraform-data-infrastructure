# Module: glue_catalog

Glue Data Catalog databases, crawlers (incremental `CRAWL_NEW_FOLDERS_ONLY`), a
security configuration (SSE-KMS for S3, CloudWatch and job bookmarks), Spark jobs whose
scripts are uploaded with `aws_s3_object` + `source_hash`, optional schedules (filtered
`for_each`) and an optional analyst Athena workgroup (`count` + `precondition`).

Outputs: `database_names`, `crawler_names`, `job_names`, `job_arns`, `athena_workgroup_name`.
