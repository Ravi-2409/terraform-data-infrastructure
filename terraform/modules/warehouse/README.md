# Module: warehouse

Redshift Serverless namespace + workgroup in private subnets with enhanced VPC routing.
The admin password is generated and stored by AWS (`manage_admin_password = true`,
encrypted with the platform CMK): no secret in code, tfvars or state. Includes an IAM
role for COPY/Spectrum, a security group (5439 in, 443 to the S3 prefix list out), a
dynamic `config_parameter` block and a daily RPU-hour usage limit (`count`).
