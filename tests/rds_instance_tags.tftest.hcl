// Checks for rds_config.instance_tags and rds_configs.<name>.instance_tags:
// the tags must reach every planned Aurora instance, stay separate from
// cluster_tags, and default to no extra tags. Uses mock providers, so no AWS
// credentials are needed and nothing is created. Run from the repository root:
//   terraform init -backend=false && terraform test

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

variables {
  certificate_arn = "arn:aws:acm:us-east-2:123456789012:certificate/00000000-0000-0000-0000-000000000000"
}

// The root module call must accept and forward entries with instance_tags.
run "root_forwards_instance_tags" {
  command = plan

  variables {
    rds_configs = {
      current = {
        instance_tags = { VantaContainsUserData = "true" }
      }
    }
  }

  assert {
    condition     = var.rds_configs["current"].instance_tags == tomap({ VantaContainsUserData = "true" })
    error_message = "The root rds_configs type must keep instance_tags."
  }
}

// The runs below use byo-vpc as the module under test so the assertions can
// read the planned instances from the upstream rds-aurora module.

run "instance_tags_reach_every_instance" {
  command = plan

  module {
    source = "./byo-vpc"
  }

  variables {
    vpc_config = {
      vpc_id = "vpc-0123456789abcdef0"
      networking = {
        subnets = ["subnet-private-a", "subnet-private-b"]
      }
    }
    alb_config = {
      subnets         = ["subnet-public-a", "subnet-public-b"]
      certificate_arn = "arn:aws:acm:us-east-2:123456789012:certificate/00000000-0000-0000-0000-000000000000"
    }
    redis_config = {
      subnets       = ["subnet-cache-a", "subnet-cache-b"]
      allowed_cidrs = ["10.0.1.0/24", "10.0.2.0/24"]
    }
    rds_configs = {
      current = {
        subnets       = ["subnet-database-a", "subnet-database-b"]
        replicas      = 3
        cluster_tags  = { backup = "true" }
        instance_tags = { VantaContainsUserData = "true" }
      }
      next = {
        name         = "fleet-next"
        subnets      = ["subnet-database-a", "subnet-database-b"]
        cluster_tags = { backup = "true" }
      }
    }
  }

  assert {
    condition     = length(module.rds["current"].cluster_instances) == 3
    error_message = "Setting instance_tags must not change the number of instances."
  }

  assert {
    condition = alltrue([
      for instance in module.rds["current"].cluster_instances :
      instance.tags == tomap({ VantaContainsUserData = "true" })
    ])
    error_message = "Every instance must get exactly instance_tags, without cluster_tags."
  }

  assert {
    condition = alltrue([
      for instance in module.rds["next"].cluster_instances :
      length(coalesce(instance.tags, {})) == 0
    ])
    error_message = "An entry that omits instance_tags must not add tags to its instances."
  }
}

run "legacy_rds_config_instance_tags_reach_every_instance" {
  command = plan

  module {
    source = "./byo-vpc"
  }

  variables {
    vpc_config = {
      vpc_id = "vpc-0123456789abcdef0"
      networking = {
        subnets = ["subnet-private-a", "subnet-private-b"]
      }
    }
    alb_config = {
      subnets         = ["subnet-public-a", "subnet-public-b"]
      certificate_arn = "arn:aws:acm:us-east-2:123456789012:certificate/00000000-0000-0000-0000-000000000000"
    }
    redis_config = {
      subnets       = ["subnet-cache-a", "subnet-cache-b"]
      allowed_cidrs = ["10.0.1.0/24", "10.0.2.0/24"]
    }
    rds_config = {
      subnets       = ["subnet-database-a", "subnet-database-b"]
      instance_tags = { VantaContainsUserData = "true" }
    }
  }

  assert {
    condition = alltrue([
      for instance in module.rds["current"].cluster_instances :
      instance.tags == tomap({ VantaContainsUserData = "true" })
    ])
    error_message = "instance_tags on the legacy rds_config must reach every instance."
  }
}
