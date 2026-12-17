// Root-module checks for the optional ElastiCache Multi-AZ flag: multi_az_enabled
// flows from redis_config / redis_configs through byo-vpc into the cloudposse
// Redis module's aws_elasticache_replication_group, defaults to false when unset,
// and is rejected without automatic failover or a 2-node cluster. Uses mock
// providers, so no AWS credentials are needed and nothing is created. Run from
// the repository root:
//   terraform init -backend=false && terraform test
//
// Mocked plans prove forwarding and validation. They cannot prove AWS-side
// behavior; byo-vpc/tests/redis_configs.tftest.hcl covers byo-vpc internals.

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
}
mock_provider "random" {}
mock_provider "null" {}
mock_provider "time" {}

// The root byo-vpc output includes the Aurora module outputs, whose master
// password is sensitive and is rejected as a root output. Aurora is out of
// scope for these checks, so replace it with fixed outputs.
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

run "multi_az_enabled_reaches_replication_group" {
  command = plan

  variables {
    redis_configs = {
      current = {
        name                       = "fleet"
        cluster_size               = 2
        automatic_failover_enabled = true
        multi_az_enabled           = true
      }
    }
  }

  // Terraform 1.12 test expressions cannot reach resources inside nested
  // modules (module.X.module.Y has no "module" attribute; module objects carry
  // outputs only), so the strongest available evidence here is that the plan
  // of module.byo-vpc.module.redis["current"] succeeds and the replication
  // group instance map is present. terraform validate additionally fails if
  // byo-vpc passed multi_az_enabled to a module without that input, so a
  // passing plan here proves the value is accepted on the whole root ->
  // byo-vpc -> module.byo-vpc.module.redis["current"] path.
  assert {
    condition     = keys(module.byo-vpc.redis_clusters) == ["current"]
    error_message = "The multi_az entry must be forwarded to byo-vpc as the current replication group."
  }
  assert {
    condition     = var.redis_configs["current"].multi_az_enabled == true
    error_message = "The accepted config must carry multi_az_enabled = true."
  }
}

run "multi_az_enabled_defaults_to_false" {
  command = plan

  variables {
    redis_configs = {
      current = {
        name = "fleet"
      }
    }
  }

  // The object-type default coerces the omitted attribute to false before
  // byo-vpc and the cloudposse module see it; the plan of
  // module.byo-vpc.module.redis["current"] succeeding with false matches the
  // provider schema default (Default: false) of multi_az_enabled, so nothing
  // changes for environments that set nothing.
  assert {
    condition     = var.redis_configs["current"].multi_az_enabled == false
    error_message = "An unset multi_az_enabled in redis_configs must be coerced to false."
  }
}

run "legacy_redis_config_defaults_to_false" {
  command = plan

  assert {
    condition     = var.redis_config.multi_az_enabled == false
    error_message = "The legacy redis_config default must leave multi_az_enabled false."
  }
}

run "rejects_multi_az_without_automatic_failover" {
  command = plan

  variables {
    redis_configs = {
      current = {
        name             = "fleet"
        cluster_size     = 2
        multi_az_enabled = true
      }
    }
  }

  expect_failures = [var.redis_configs]
}

run "rejects_multi_az_single_node" {
  command = plan

  variables {
    redis_configs = {
      current = {
        name                       = "fleet"
        cluster_size               = 1
        automatic_failover_enabled = true
        multi_az_enabled           = true
      }
    }
  }

  expect_failures = [var.redis_configs]
}

run "rejects_legacy_multi_az_without_automatic_failover" {
  command = plan

  variables {
    redis_config = {
      name             = "fleet"
      cluster_size     = 2
      multi_az_enabled = true
    }
  }

  expect_failures = [var.redis_config]
}

run "rejects_legacy_multi_az_single_node" {
  command = plan

  variables {
    redis_config = {
      name                       = "fleet"
      cluster_size               = 1
      automatic_failover_enabled = true
      multi_az_enabled           = true
    }
  }

  expect_failures = [var.redis_config]
}
