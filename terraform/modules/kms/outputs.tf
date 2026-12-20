output "key_arn" {
  description = "ARN of the customer managed key. Pass this to resources that encrypt data."
  value       = aws_kms_key.this.arn
}

output "key_id" {
  description = "Key ID (UUID) of the customer managed key."
  value       = aws_kms_key.this.key_id
}

output "alias_name" {
  description = "Alias name, e.g. alias/fernwood-dev-data."
  value       = aws_kms_alias.this.name
}

output "alias_arn" {
  description = "ARN of the alias."
  value       = aws_kms_alias.this.arn
}
