output "firehose_name" {
  description = "Name of the Firehose delivery stream."
  value       = aws_kinesis_firehose_delivery_stream.transactions.name
}

output "firehose_arn" {
  description = "ARN of the Firehose delivery stream (grant firehose:PutRecordBatch on it to producers)."
  value       = aws_kinesis_firehose_delivery_stream.transactions.arn
}

output "firehose_role_arn" {
  description = "ARN of the role Firehose uses to write to S3."
  value       = aws_iam_role.firehose.arn
}

output "msk_cluster_arn" {
  description = "ARN of the MSK Serverless cluster (null when disabled)."
  value       = one(aws_msk_serverless_cluster.this[*].arn)
}
