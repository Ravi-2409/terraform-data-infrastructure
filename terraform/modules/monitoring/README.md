# Module: monitoring

KMS-encrypted SNS topic with a least-privilege topic policy, email subscriptions
(`for_each`), data-driven CloudWatch metric alarms (`for_each` over a map of objects),
an EventBridge rule for failed Glue jobs and an optional AWS Budget (`count`).
