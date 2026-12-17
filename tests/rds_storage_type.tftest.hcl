// Root-module checks for the Aurora cluster storage_type (I/O-Optimized)
// interface: rds_config.storage_type and rds_configs.<name>.storage_type are
// declared at the root, forwarded through the root module call to byo-vpc,
// and passed to the upstream rds-aurora module's aws_rds_cluster resource.
// Uses mock providers, so no AWS credentials are needed and nothing is
// created. Every run is a plan, so no apply is needed. Run from the
// repository root:
//   terraform init -backend=false && terraform test
//
// Terraform 1.12 test expressions can only see the objects of the module
// under test: resources inside a child module are not referenceable, and
// rds-aurora exposes no storage_type output. So the runs below prove, from
// the root: (1) entries carrying storage_type are forwarded through the root
// module call, (2) with byo-vpc as the module under test, storage_type
// survives every object type constraint and lands in local.rds_configs,
// which is exactly the map module.rds consumes via
// "storage_type = each.value.storage_type", and (3) both variables reject
// invalid values at both levels. The final hop into the planned
// aws_rds_cluster resource is static configuration verified by source:
// rds-aurora 9.16.1 declares variable "storage_type" (default null) and sets
// storage_type = var.storage_type on aws_rds_cluster.this.
//
// Mocked plans prove the wiring only. They cannot prove AWS-side behavior
// such as the 30-day switch limit or the no-downtime property of non-NVMe
// instance classes.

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

// The root module call must forward entries that carry storage_type to
// byo-vpc; the entries instantiate one Aurora module each.
run "storage_type_entries_are_forwarded_to_byo_vpc" {
  command = plan

  variables {
    rds_configs = {
      current = {
        storage_type = "aurora-iopt1"
      }
      next = {
        name         = "fleet-next"
        storage_type = "aurora"
      }
    }
  }

  assert {
    condition     = keys(module.byo-vpc.rds_clusters) == ["current", "next"]
    error_message = "rds_configs entries with storage_type set must be forwarded to byo-vpc unchanged."
  }
}

// The root validations must reject invalid storage_type values before any
// module is involved.

run "root_rejects_invalid_storage_type_in_rds_configs" {
  command = plan

  variables {
    rds_configs = {
      current = {
        storage_type = "io1"
      }
    }
  }

  expect_failures = [var.rds_configs]
}

run "root_rejects_invalid_storage_type_in_legacy_rds_config" {
  command = plan

  variables {
    rds_config = {
      storage_type = "io1"
    }
  }

  expect_failures = [var.rds_config]
}

// The runs below use byo-vpc itself as the module under test, so the
// assertions can read the values that feed the module.rds call. They receive
// exactly the objects the root produces for the root module call: the
// per-entry subnets that main.tf merges in are replaced by fixed database
// subnets.

run "iopt1_reaches_the_rds_module_input" {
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
        subnets      = ["subnet-database-a", "subnet-database-b"]
        storage_type = "aurora-iopt1"
      }
      next = {
        name    = "fleet-next"
        subnets = ["subnet-database-a", "subnet-database-b"]
      }
    }
  }

  assert {
    condition     = local.rds_configs["current"].storage_type == "aurora-iopt1"
    error_message = "storage_type = \"aurora-iopt1\" on an rds_configs entry must reach the config map that module.rds consumes."
  }

  assert {
    condition     = local.rds_configs["next"].storage_type == null
    error_message = "An rds_configs entry that omits storage_type must leave that entry's storage type unmanaged."
  }

  assert {
    condition     = keys(module.rds) == ["current", "next"]
    error_message = "Each rds_configs entry must instantiate one upstream rds-aurora module."
  }
}

run "legacy_storage_type_reaches_the_rds_module_input" {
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
      subnets      = ["subnet-database-a", "subnet-database-b"]
      storage_type = "aurora"
    }
  }

  assert {
    condition     = local.rds_configs["current"].storage_type == "aurora"
    error_message = "storage_type = \"aurora\" on the legacy rds_config must reach the config map that module.rds consumes."
  }
}

run "unset_storage_type_is_null_for_the_rds_module_input" {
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
      subnets = ["subnet-database-a", "subnet-database-b"]
    }
  }

  assert {
    condition     = local.rds_configs["current"].storage_type == null
    error_message = "The default configuration must pass a null storage type to module.rds, leaving the live cluster value unmanaged."
  }
}

// The byo-vpc validations must reject invalid storage_type values too, so a
// direct byo-vpc consumer gets the same contract as the root module.

run "byo_vpc_rejects_invalid_storage_type_in_rds_configs" {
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
        subnets      = ["subnet-database-a"]
        storage_type = "io1"
      }
    }
  }

  expect_failures = [var.rds_configs]
}

run "byo_vpc_rejects_invalid_storage_type_in_legacy_rds_config" {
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
      subnets      = ["subnet-database-a"]
      storage_type = "io1"
    }
  }

  expect_failures = [var.rds_config]
}
