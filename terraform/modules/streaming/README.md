# Module: streaming

Kinesis Data Firehose (direct PUT) delivering gzip batches into the raw bucket under a
Hive-style `ingest_date=` prefix, encrypted with the platform CMK, with an error prefix
and CloudWatch logging. Optional MSK Serverless cluster (IAM auth) behind
`enable_msk_serverless` using `count` + a `precondition`.
