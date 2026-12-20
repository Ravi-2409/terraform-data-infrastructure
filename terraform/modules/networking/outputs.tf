output "vpc_id" {
  description = "ID of the VPC."
  value       = aws_vpc.this.id
}

output "vpc_cidr" {
  description = "CIDR block of the VPC."
  value       = aws_vpc.this.cidr_block
}

output "private_subnet_ids" {
  description = "Private subnet IDs, ordered like var.availability_zones."
  value       = [for az in local.azs : aws_subnet.private[az].id]
}

output "public_subnet_ids" {
  description = "Public subnet IDs (empty when NAT is disabled)."
  value       = [for s in values(aws_subnet.public) : s.id]
}

output "private_route_table_ids" {
  description = "Route table IDs of the private subnets."
  value       = [for az in local.azs : aws_route_table.private[az].id]
}

output "nat_gateway_ids" {
  description = "Map of AZ => NAT gateway ID (empty when NAT is disabled)."
  value       = { for az, nat in aws_nat_gateway.this : az => nat.id }
}

output "s3_gateway_endpoint_id" {
  description = "ID of the S3 gateway endpoint."
  value       = aws_vpc_endpoint.s3.id
}

output "s3_prefix_list_id" {
  description = "Managed prefix list of S3 in this region; use it in security group egress rules."
  value       = aws_vpc_endpoint.s3.prefix_list_id
}

output "interface_endpoint_ids" {
  description = "Map of service => interface endpoint ID."
  value       = { for svc, ep in aws_vpc_endpoint.interface : svc => ep.id }
}

output "endpoint_security_group_id" {
  description = "Security group attached to the interface endpoints (null when none)."
  value       = one(aws_security_group.endpoints[*].id)
}
