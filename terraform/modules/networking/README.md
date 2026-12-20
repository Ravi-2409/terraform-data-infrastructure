# Module: networking

Private-by-default VPC for data workloads: one private subnet per AZ (`for_each` keyed
by AZ), S3 gateway endpoint, interface endpoints (PrivateLink), optional NAT
(single for dev, per-AZ for prod), locked-down default security group, VPC flow logs
encrypted with KMS.

Key inputs: `vpc_cidr`, `availability_zones`, `enable_nat_gateway`, `single_nat_gateway`,
`interface_endpoints`. Key outputs: `vpc_id`, `private_subnet_ids`, `s3_prefix_list_id`.
Tests: `tests/networking.tftest.hcl`.
