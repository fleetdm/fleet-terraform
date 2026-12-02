output "byo-vpc" {
  value = module.byo-vpc
}

output "vpc" {
  value = module.vpc
}

output "s3_gateway_endpoint" {
  description = "The S3 gateway VPC endpoint attached to the private route tables, or null when vpc.enable_s3_gateway_endpoint is false. Use .id for aws:SourceVpce bucket policy conditions and .prefix_list_id for security group rules."
  value       = one(aws_vpc_endpoint.s3[*])
}