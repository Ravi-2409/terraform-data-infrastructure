output "bucket_names" {
  description = "Map of zone => bucket name."
  value       = { for zone, b in aws_s3_bucket.this : zone => b.bucket }
}

output "bucket_arns" {
  description = "Map of zone => bucket ARN."
  value       = { for zone, b in aws_s3_bucket.this : zone => b.arn }
}

output "bucket_ids" {
  description = "Map of zone => bucket ID (same as name for S3)."
  value       = { for zone, b in aws_s3_bucket.this : zone => b.id }
}
