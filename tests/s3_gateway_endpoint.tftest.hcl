// Root-module checks for the S3 gateway VPC endpoint: enabled by default,
// attached only to the private subnet route tables, exposed through the
// s3_gateway_endpoint output, and removable with
// vpc.enable_s3_gateway_endpoint = false. Uses mock providers, so no AWS
// credentials are needed and nothing is created. "apply" runs only apply
// against the mocks. Run from the repository root:
//   terraform init -backend=false && terraform test
//
// Mocked runs prove wiring only. They cannot prove AWS-side routing behavior,
// such as the prefix-list routes AWS adds or the connection reset on upgrade.

mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = {
      account_id = "123456789012"
      arn        = "arn:aws:iam::123456789012:root"
      user_id    = "123456789012"
    }
  }
  mock_data "aws_partition" {
    defaults = {
      partition  = "aws"
      dns_suffix = "amazonaws.com"
    }
  }
  mock_data "aws_region" {
    defaults = {
      region = "us-east-2"
      name   = "us-east-2"
    }
  }
  // A fixed document keeps KMS key policies stable between runs.
  mock_data "aws_iam_policy_document" {
    defaults = {
      json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}"
    }
  }

  // The provider validates ARN-typed arguments during the mocked applies, so
  // resources whose ARNs feed other resources get syntactically valid ARNs.
  mock_resource "aws_lb" {
    defaults = {
      arn = "arn:aws:elasticloadbalancing:us-east-2:123456789012:loadbalancer/app/fleet/0123456789abcdef"
    }
  }
  mock_resource "aws_lb_target_group" {
    defaults = {
      arn = "arn:aws:elasticloadbalancing:us-east-2:123456789012:targetgroup/fleet/0123456789abcdef"
    }
  }
  mock_resource "aws_iam_role" {
    defaults = {
      arn = "arn:aws:iam::123456789012:role/fleet-mock"
    }
  }
  mock_resource "aws_iam_policy" {
    defaults = {
      arn = "arn:aws:iam::123456789012:policy/fleet-mock"
    }
  }
  mock_resource "aws_kms_key" {
    defaults = {
      arn = "arn:aws:kms:us-east-2:123456789012:key/00000000-0000-0000-0000-000000000000"
    }
  }
  mock_resource "aws_secretsmanager_secret" {
    defaults = {
      arn = "arn:aws:secretsmanager:us-east-2:123456789012:secret:fleet-mock"
    }
  }
  mock_resource "aws_ecs_cluster" {
    defaults = {
      arn = "arn:aws:ecs:us-east-2:123456789012:cluster/fleet-mock"
    }
  }
  mock_resource "aws_cloudwatch_log_group" {
    defaults = {
      arn = "arn:aws:logs:us-east-2:123456789012:log-group:fleet-mock"
    }
  }
}
mock_provider "random" {}
mock_provider "null" {}
mock_provider "time" {}

// The root byo-vpc output includes the Aurora module outputs, whose master
// password is sensitive and is rejected as a root output during apply. Aurora
// is out of scope for these checks, so replace it with fixed outputs.
override_module {
  target = module.byo-vpc.module.rds
  outputs = {
    cluster_endpoint        = "fleet.cluster-mock.us-east-2.rds.amazonaws.com"
    cluster_reader_endpoint = "fleet.cluster-ro-mock.us-east-2.rds.amazonaws.com"
    cluster_port            = 3306
    cluster_master_password = "mock-password"
    security_group_id       = "sg-0123456789abcdef0"
  }
}

variables {
  certificate_arn = "arn:aws:acm:us-east-2:123456789012:certificate/00000000-0000-0000-0000-000000000000"
}

run "enabled_by_default" {
  assert {
    condition     = length(aws_vpc_endpoint.s3) == 1
    error_message = "The S3 gateway endpoint must be created by default."
  }

  assert {
    condition     = aws_vpc_endpoint.s3[0].vpc_endpoint_type == "Gateway"
    error_message = "The S3 endpoint must be a gateway endpoint, not a billed interface endpoint."
  }

  assert {
    condition     = aws_vpc_endpoint.s3[0].service_name == "com.amazonaws.us-east-2.s3"
    error_message = "The S3 endpoint must use the regional S3 service name."
  }

  assert {
    condition     = aws_vpc_endpoint.s3[0].vpc_id == module.vpc.vpc_id
    error_message = "The S3 endpoint must be created in the root module VPC."
  }

  assert {
    condition     = length(module.vpc.private_route_table_ids) > 0 && aws_vpc_endpoint.s3[0].route_table_ids == toset(module.vpc.private_route_table_ids)
    error_message = "The S3 endpoint must be attached to every private route table and nothing else."
  }

  assert {
    condition = length(setintersection(
      aws_vpc_endpoint.s3[0].route_table_ids,
      toset(concat(
        module.vpc.public_route_table_ids,
        module.vpc.database_route_table_ids,
        module.vpc.elasticache_route_table_ids,
      )),
    )) == 0
    error_message = "The S3 endpoint must not be attached to public, database, or ElastiCache route tables."
  }

  assert {
    condition     = aws_vpc_endpoint.s3[0].tags["Name"] == "fleet-s3"
    error_message = "The S3 endpoint must be named after the VPC."
  }

  assert {
    condition     = output.s3_gateway_endpoint.id == aws_vpc_endpoint.s3[0].id && output.s3_gateway_endpoint.prefix_list_id == aws_vpc_endpoint.s3[0].prefix_list_id
    error_message = "The s3_gateway_endpoint output must expose the endpoint."
  }

  // The endpoint does not require DNS hostnames, so enabling it must not
  // change the VPC DNS defaults that existing deployments rely on.
  assert {
    condition     = module.vpc.vpc_enable_dns_hostnames == false && module.vpc.vpc_enable_dns_support == true
    error_message = "The VPC DNS defaults must stay enable_dns_hostnames = false and enable_dns_support = true."
  }
}

// The default single NAT gateway gives one private route table, which cannot
// tell "every private route table" from "only the first one". One NAT gateway
// per AZ gives one private route table per AZ.
run "attaches_every_private_route_table" {
  variables {
    vpc = {
      single_nat_gateway     = false
      one_nat_gateway_per_az = true
    }
  }

  assert {
    condition     = length(module.vpc.private_route_table_ids) == 3
    error_message = "One NAT gateway per AZ must give one private route table per AZ."
  }

  assert {
    condition     = aws_vpc_endpoint.s3[0].route_table_ids == toset(module.vpc.private_route_table_ids)
    error_message = "The S3 endpoint must be attached to every private route table."
  }
}

run "disabled" {
  command = plan

  variables {
    vpc = {
      enable_s3_gateway_endpoint = false
    }
  }

  assert {
    condition     = length(aws_vpc_endpoint.s3) == 0
    error_message = "No S3 endpoint may be created when vpc.enable_s3_gateway_endpoint is false."
  }

  assert {
    condition     = output.s3_gateway_endpoint == null
    error_message = "The s3_gateway_endpoint output must be null when the endpoint is disabled."
  }
}
