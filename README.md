This module provides a basic [Fleet](https://fleetdm.com) deployment on AWS with Terraform. It is the root module for the repo and creates the VPC, database, cache, ECS cluster, ALB, and Fleet service stack. If you want to bring part of that infrastructure yourself, use one of the nested submodules instead.

To quickly list available released module tags:

```shell
git tag | grep '^tf'
```

Module layout:

* Root module
* `byo-vpc`
* `byo-vpc/byo-db`
* `byo-vpc/byo-db/byo-ecs`

# Aurora Blue-Green Restore Cutovers

The root module accepts the legacy `rds_config` object or the new `rds_configs` map. `active_rds_config_name` defaults to `"current"` and selects the cluster passed through the unchanged `byo-db` and `byo-ecs` interfaces.

See [Aurora Blue-Green Restore Cutovers](./byo-vpc/README.md#aurora-blue-green-restore-cutovers) in the `byo-vpc` documentation for the complete migration, restore, cutover, rollback, and cleanup workflow.

# Redis Blue-Green Cutovers

The root module accepts the legacy `redis_config` object or the new `redis_configs` map. `active_redis_config_name` defaults to `"current"` and selects the replication group whose endpoint is passed through the unchanged `byo-db` and `byo-ecs` interfaces. The root module supplies its ElastiCache subnets, ElastiCache subnet group, private subnet CIDR blocks, and availability zones to every entry.

```hcl
redis_configs = {
  current = {}

  next = {
    name = "fleet-next"
  }
}

active_redis_config_name = "current"
```

Each entry is an independent replication group that starts empty. Nothing is copied or synchronized between entries. See [Redis Blue-Green Cutovers](./byo-vpc/README.md#redis-blue-green-cutovers) in the `byo-vpc` documentation for the complete migration, cutover, rollback, and cleanup workflow.

# AWS GovCloud Compatibility

The root module, `byo-vpc`, its nested AWS modules, and non-CloudFront addons are intended to remain partition-aware so they can be used in AWS GovCloud (US) where the underlying AWS service is available.

`addons/cloudfront-software-installers` is intentionally out of scope for AWS GovCloud compatibility because CloudFront is not available inside the AWS GovCloud (US) partition. Any deployment that combines CloudFront with GovCloud resources is a cross-partition architecture and should be reviewed separately.

# KMS Coverage

This root module now exposes optional customer-managed KMS key (CMK) support for every KMS-capable surface that this stack manages directly or passes through to child modules.

At the root module level this includes:

* VPC flow log CloudWatch log groups
* Aurora storage encryption
* Aurora database password secret in Secrets Manager
* Aurora observability encryption for Performance Insights / CloudWatch Database Insights
* Aurora exported CloudWatch log groups
* ElastiCache at-rest encryption
* ElastiCache CloudWatch log groups for `cloudwatch-logs` delivery targets
* ECS cluster exec log groups, Fleet app log groups, Fleet private-key secret, and other nested Fleet/ECS KMS features through child-module passthroughs

Behavior rules are consistent across features:

* `cmk_enabled = true` means "use a customer-managed KMS key here."
* Set `cmk_enabled = false` or omit it to keep using the service-managed key.
* For KMS options that existed in published releases before this change, legacy `enabled` is deprecated but still accepted. Terraform plan/apply warns when it is used, and `cmk_enabled` takes precedence if both are set.
* If CMK use is enabled and no key ARN is provided, the module creates a CMK and alias.
* If a key ARN is provided, the module uses that key and does not create one.
* For provided keys, required IAM is managed where this repo owns an IAM principal, but external key policies must already allow the relevant AWS service to use the key.

# Aurora Database Insights

AWS has announced that the Performance Insights console reaches end of life on **June 30, 2026**. Aurora observability is moving toward CloudWatch Database Insights.

This module exposes Aurora observability through `rds_config.observability`:

* `database_insights_mode = null` means Terraform does not force Standard vs Advanced mode.
* `database_insights_mode = "standard"` explicitly keeps the cluster in Standard Database Insights mode.
* `database_insights_mode = "advanced"` enables Advanced Database Insights and therefore requires:
  * `performance_insights_enabled = true`
  * `monitoring_interval > 0`
  * `retention_period >= 465`

The observability CMK applies through Aurora's underlying Performance Insights encryption plane, which Database Insights builds on.

# Aurora Backtrack

This module also exposes Aurora MySQL backtracking through `rds_config.backtrack_window`.

* Set it to a value between `0` and `259200` seconds.
* Set `0` to disable backtracking explicitly.
* Leave it `null` to keep the default upstream behavior.

# S3 Bucket Policy: Deny Non-HTTPS

All S3 buckets created by this module automatically have a bucket policy that denies any requests made over plain HTTP. No configuration is required.

When `cloudfront_distribution_arn` is set in `software_installers`, the bucket policy automatically includes an allow statement for CloudFront to read objects. This means the `cloudfront-software-installers` addon no longer manages a bucket policy — it is fully handled here.

# VPC Flow Log Retention

The root module now exposes `flow_log_cloudwatch_log_group_retention_in_days` on the `vpc` variable to set CloudWatch log retention for VPC flow logs. It defaults to `null` (infinite retention).

```hcl
vpc = {
  enable_flow_log                                = true
  create_flow_log_cloudwatch_log_group           = true
  flow_log_cloudwatch_log_group_retention_in_days = 365
}
```

# S3 Gateway Endpoint

The root module creates an S3 gateway VPC endpoint by default and attaches it to the private subnet route tables. AWS adds a route for the regional S3 prefix list to each of those route tables. That route is more specific than the `0.0.0.0/0` NAT route, so S3 traffic from the private subnets (Fleet's software installer and carve buckets, and image layers from ECR) no longer goes through the NAT gateway and is no longer billed for NAT data processing. Gateway endpoints have no charge of their own.

Clients keep using the normal regional S3 DNS names, and those names still resolve to S3's public IP addresses. Only the route to those addresses changes. Buckets in other regions are not covered and still go through the NAT gateway.

To opt out, set:

```hcl
vpc = {
  enable_s3_gateway_endpoint = false
}
```

## Upgrade impact

Upgrading an existing deployment to a version with this endpoint has these effects:

* **One-time S3 connection reset.** Adding the endpoint routes changes the network path, and AWS drops TCP connections to S3 that are open from the private subnets at that moment. Those connections are not resumed. New requests use the endpoint right away, but S3 requests in flight during the apply, such as a large software installer upload or a carve upload, can fail and need to be retried. Apply during a low-traffic window. Removing the endpoint later (`enable_s3_gateway_endpoint = false`) causes the same one-time reset.
* **S3 sees private source IPs.** Requests through the endpoint reach S3 from the tasks' private VPC addresses, not from the NAT gateway's Elastic IP. Bucket policies or IAM policies that allow access with `aws:SourceIp` on the NAT Elastic IP will start denying these requests. Use `aws:SourceVpce` (the `s3_gateway_endpoint.id` output), `aws:SourceVpc`, or `aws:VpcSourceIp` instead.
* **Existing S3 gateway endpoints.** A route table can have only one S3 endpoint route. If an S3 gateway endpoint created outside this module is already associated with the private route tables, the apply fails. In most cases, set `enable_s3_gateway_endpoint = false` and keep the existing endpoint. Always do this when the existing endpoint is also associated with other route tables or has a custom endpoint policy: deleting it removes the S3 routes from every route table it serves, this module restores them only on its own private route tables, and subnets without a NAT route can lose S3 access entirely. The endpoint this module creates uses the default full-access endpoint policy. To move to the module-managed endpoint on purpose, first review the existing endpoint's policy, then remove only the module's private route tables from that endpoint through whatever manages it, leaving its other route tables attached, and then apply. Moving the route tables causes the connection reset described above.
* **Restricted egress rules.** Security groups and network ACLs still apply to S3 traffic through the endpoint. The module's default security group and network ACL rules allow it. If you have tightened security group egress, allow TCP 443 to the S3 prefix list (`s3_gateway_endpoint.prefix_list_id`). Network ACLs can't reference prefix lists and are stateless. If you use restrictive network ACLs, allow outbound TCP 443 to the regional S3 CIDR ranges in that prefix list, and inbound TCP ephemeral ports (1024-65535) from the same ranges for return traffic.

## DNS settings

The endpoint works with the module's default `enable_dns_hostnames = false`. A gateway endpoint selects traffic by destination IP through the route table, and resolving S3's public DNS names needs only `enable_dns_support`, which defaults to `true`. AWS documentation for S3 gateway endpoints says to enable both DNS attributes when using the Amazon DNS server. AWS enforces that only for gateway endpoints with a non-default DNS record IP type, which this module does not set. Set `enable_dns_hostnames = true` if you add an S3 interface endpoint with private DNS, a private hosted zone, or another feature that requires it.

# Migration Notes

* Existing environments remain unchanged unless you opt into new KMS or Database Insights settings. The S3 gateway endpoint is the exception: it is enabled by default. See [S3 Gateway Endpoint](#s3-gateway-endpoint) for its one-time upgrade impact.
* For provided CMKs, ensure the key policy already allows the relevant AWS service.
* Enabling KMS on existing CloudWatch log groups may require old log streams to be purged so all retained data is under the new key.

Use the repository-root helper script for CloudWatch Logs KMS cleanup:

```bash
# Dry run
DELETE_OLD_STREAMS=false ./scripts/cloudwatch_logs_kms_migration.sh <log-group-name> <region>

# Delete old streams
./scripts/cloudwatch_logs_kms_migration.sh <log-group-name> <region>
```

# Example

```hcl
module "fleet" {
  source = "github.com/fleetdm/fleet-terraform?depth=1&ref=tf-mod-root-v1.30.0"

  certificate_arn = module.acm.acm_certificate_arn

  vpc = {
    enable_flow_log                      = true
    create_flow_log_cloudwatch_log_group = true
    flow_log_cloudwatch_log_group_kms = {
      cmk_enabled = true
    }
  }

  rds_config = {
    storage_kms = {
      cmk_enabled = true
    }
    password_secret_kms = {
      cmk_enabled = true
    }
    observability = {
      database_insights_mode = "standard"
      kms = {
        cmk_enabled = true
      }
    }
  }

  redis_config = {
    at_rest_kms = {
      cmk_enabled = true
    }
  }
}
```

# Migrating from existing Dogfood code

The below code describes how to migrate from existing Dogfood code.

```hcl
moved {
  from = module.vpc
  to   = module.main.module.vpc
}

moved {
  from = module.aurora_mysql
  to   = module.main.module.byo-vpc.module.rds["current"]
}

moved {
  from = aws_elasticache_replication_group.default
  to   = module.main.module.byo-vpc.module.redis["current"].aws_elasticache_replication_group.default
}
```

This focuses on the resources that are "heavy" or store data. The ALB cannot be moved the same way because Dogfood uses `aws_alb` while the module uses `aws_lb`.

# Cache Engine: Redis vs Valkey

This module supports both Redis and [Valkey](https://valkey.io/) as the ElastiCache engine.

## Provider Requirements

When using this module, ensure your AWS provider version is `>= 5.73.0`.

## Using Valkey

```hcl
redis_config = {
  engine         = "valkey"
  engine_version = "7.2"
  family         = "valkey7"
  instance_type  = "cache.m5.large"
  cluster_size   = 3
}
```

## Using Redis

```hcl
redis_config = {
  engine         = "redis"
  engine_version = "7.1"
  family         = "redis7"
  instance_type  = "cache.m5.large"
  cluster_size   = 3
}
```

# How to improve this module

If this module does not fit your needs, open a ticket or contact Fleet. Variable changes should stay nullable when no sensible default exists and should be reflected all the way up the stack.

# How to update this readme

Edit `.header.md`, run `terraform init`, then run `terraform-docs markdown . > README.md`.

## Requirements

| Name | Version |
| ---- | ------- |
| <a name="requirement_terraform"></a> [terraform](#requirement\_terraform) | >= 1.12.0 |
| <a name="requirement_aws"></a> [aws](#requirement\_aws) | >= 6.37.0 |

## Providers

| Name | Version |
| ---- | ------- |
| <a name="provider_aws"></a> [aws](#provider\_aws) | >= 6.37.0 |

## Modules

| Name | Source | Version |
| ---- | ------ | ------- |
| <a name="module_byo-vpc"></a> [byo-vpc](#module\_byo-vpc) | ./byo-vpc | n/a |
| <a name="module_vpc"></a> [vpc](#module\_vpc) | terraform-aws-modules/vpc/aws | 5.1.2 |

## Resources

| Name | Type |
| ---- | ---- |
| [aws_kms_alias.vpc_flow_log_cloudwatch_log_group](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/kms_alias) | resource |
| [aws_kms_key.vpc_flow_log_cloudwatch_log_group](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/kms_key) | resource |
| [aws_vpc_endpoint.s3](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/vpc_endpoint) | resource |
| [aws_caller_identity.current](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/caller_identity) | data source |
| [aws_iam_policy_document.vpc_flow_log_cloudwatch_log_group_kms](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/iam_policy_document) | data source |
| [aws_partition.current](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/partition) | data source |
| [aws_region.current](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/region) | data source |

## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| <a name="input_active_rds_config_name"></a> [active\_rds\_config\_name](#input\_active\_rds\_config\_name) | Name of the rds\_configs entry used by Fleet. Defaults to the synthetic current entry when using legacy rds\_config. | `string` | `"current"` | no |
| <a name="input_active_redis_config_name"></a> [active\_redis\_config\_name](#input\_active\_redis\_config\_name) | Name of the redis\_configs entry used by Fleet. Defaults to the synthetic current entry when using legacy redis\_config. | `string` | `"current"` | no |
| <a name="input_alb_config"></a> [alb\_config](#input\_alb\_config) | n/a | <pre>object({<br/>    name               = optional(string, "fleet")<br/>    security_groups    = optional(list(string), [])<br/>    access_logs        = optional(map(string), {})<br/>    allowed_cidrs      = optional(list(string), ["0.0.0.0/0"])<br/>    allowed_ipv6_cidrs = optional(list(string), ["::/0"])<br/>    egress_cidrs       = optional(list(string), ["0.0.0.0/0"])<br/>    egress_ipv6_cidrs  = optional(list(string), ["::/0"])<br/>    fleet_target_group = optional(object({<br/>      protocol          = optional(string, "HTTP")<br/>      port              = optional(number, 80)<br/>      target_type       = optional(string, "ip")<br/>      create_attachment = optional(bool, false)<br/>      health_check = optional(object({<br/>        path                = optional(string, "/healthz")<br/>        matcher             = optional(string, "200")<br/>        port                = optional(string)<br/>        timeout             = optional(number, 10)<br/>        interval            = optional(number, 15)<br/>        healthy_threshold   = optional(number, 5)<br/>        unhealthy_threshold = optional(number, 5)<br/>      }), {})<br/>    }), {})<br/>    extra_target_groups        = optional(any, [])<br/>    https_listener_rules       = optional(any, [])<br/>    https_overrides            = optional(any, {})<br/>    xff_header_processing_mode = optional(string, null)<br/>    tls_policy                 = optional(string, "ELBSecurityPolicy-TLS13-1-2-Res-PQ-2025-09")<br/>    idle_timeout               = optional(number, 905)<br/>    internal                   = optional(bool, false)<br/>    enable_deletion_protection = optional(bool, false)<br/>  })</pre> | `{}` | no |
| <a name="input_certificate_arn"></a> [certificate\_arn](#input\_certificate\_arn) | n/a | `string` | n/a | yes |
| <a name="input_ecs_cluster"></a> [ecs\_cluster](#input\_ecs\_cluster) | The config for the terraform-aws-modules/ecs/aws module. For published KMS blocks, legacy `enabled` is deprecated and still accepted; prefer `cmk_enabled`. | <pre>object({<br/>    autoscaling_capacity_providers = optional(any, {})<br/>    cluster_configuration = optional(any, {<br/>      execute_command_configuration = {<br/>        logging = "OVERRIDE"<br/>        log_configuration = {<br/>          cloud_watch_log_group_name = "/aws/ecs/aws-ec2"<br/>        }<br/>      }<br/>    })<br/>    cluster_name = optional(string, "fleet")<br/>    cloudwatch_log_group = optional(object({<br/>      create            = optional(bool, true)<br/>      retention_in_days = optional(number, 90)<br/>      kms = optional(object({<br/>        cmk_enabled        = optional(bool, null)<br/>        enabled            = optional(bool, null)<br/>        kms_key_arn        = optional(string, null)<br/>        kms_alias          = optional(string, "fleet-ecs-cluster-logs")<br/>        extra_kms_policies = optional(list(any), [])<br/>        }), {<br/>        cmk_enabled        = null<br/>        enabled            = null<br/>        kms_key_arn        = null<br/>        kms_alias          = "fleet-ecs-cluster-logs"<br/>        extra_kms_policies = []<br/>      })<br/>      }), {<br/>      create            = true<br/>      retention_in_days = 90<br/>      kms = {<br/>        cmk_enabled = null<br/>        enabled     = null<br/>        kms_key_arn = null<br/>        kms_alias   = "fleet-ecs-cluster-logs"<br/>      }<br/>    })<br/>    cluster_settings = optional(any, {<br/>      "name" : "containerInsights",<br/>      "value" : "enabled",<br/>    })<br/>    create                                = optional(bool, true)<br/>    default_capacity_provider_use_fargate = optional(bool, true)<br/>    fargate_capacity_providers = optional(any, {<br/>      FARGATE = {<br/>        default_capacity_provider_strategy = {<br/>          weight = 100<br/>        }<br/>      }<br/>      FARGATE_SPOT = {<br/>        default_capacity_provider_strategy = {<br/>          weight = 0<br/>        }<br/>      }<br/>    })<br/>    tags = optional(map(string))<br/>  })</pre> | <pre>{<br/>  "autoscaling_capacity_providers": {},<br/>  "cloudwatch_log_group": {<br/>    "create": true,<br/>    "kms": {<br/>      "cmk_enabled": null,<br/>      "enabled": null,<br/>      "extra_kms_policies": [],<br/>      "kms_alias": "fleet-ecs-cluster-logs",<br/>      "kms_key_arn": null<br/>    },<br/>    "retention_in_days": 90<br/>  },<br/>  "cluster_configuration": {<br/>    "execute_command_configuration": {<br/>      "log_configuration": {<br/>        "cloud_watch_log_group_name": "/aws/ecs/aws-ec2"<br/>      },<br/>      "logging": "OVERRIDE"<br/>    }<br/>  },<br/>  "cluster_name": "fleet",<br/>  "cluster_settings": {<br/>    "name": "containerInsights",<br/>    "value": "enabled"<br/>  },<br/>  "create": true,<br/>  "default_capacity_provider_use_fargate": true,<br/>  "fargate_capacity_providers": {<br/>    "FARGATE": {<br/>      "default_capacity_provider_strategy": {<br/>        "weight": 100<br/>      }<br/>    },<br/>    "FARGATE_SPOT": {<br/>      "default_capacity_provider_strategy": {<br/>        "weight": 0<br/>      }<br/>    }<br/>  },<br/>  "tags": {}<br/>}</pre> | no |
| <a name="input_fleet_config"></a> [fleet\_config](#input\_fleet\_config) | The configuration object for Fleet itself. Fields that default to null will have their respective resources created if not specified. For published KMS blocks, legacy `enabled` is deprecated and still accepted; prefer `cmk_enabled`. | <pre>object({<br/>    task_mem = optional(number, null)<br/>    task_cpu = optional(number, null)<br/>    ephemeral_storage = optional(object({<br/>      size_in_gib = number<br/>    }), null)<br/>    mem                          = optional(number, 4096)<br/>    cpu                          = optional(number, 512)<br/>    pid_mode                     = optional(string, null)<br/>    command                      = optional(list(string), null)<br/>    private_key_delivery_method  = optional(string, "ecs")<br/>    image                        = optional(string, "fleetdm/fleet:v4.95.0")<br/>    family                       = optional(string, "fleet")<br/>    sidecars                     = optional(list(any), [])<br/>    depends_on                   = optional(list(any), [])<br/>    mount_points                 = optional(list(any), [])<br/>    volumes                      = optional(list(any), [])<br/>    extra_environment_variables  = optional(map(string), {})<br/>    extra_iam_policies           = optional(list(string), [])<br/>    extra_execution_iam_policies = optional(list(string), [])<br/>    extra_secrets                = optional(map(string), {})<br/>    security_group_name          = optional(string, "fleet")<br/>    iam_role_arn                 = optional(string, null)<br/>    repository_credentials       = optional(string, "")<br/>    private_key_secret_arn       = optional(string, null)<br/>    private_key_secret_name      = optional(string, "fleet-server-private-key")<br/>    private_key_secret_kms = optional(object({<br/>      cmk_enabled        = optional(bool, null)<br/>      enabled            = optional(bool, null)<br/>      kms_key_arn        = optional(string, null)<br/>      kms_alias          = optional(string, "fleet-server-private-key")<br/>      extra_kms_policies = optional(list(any), [])<br/>      }), {<br/>      cmk_enabled        = null<br/>      enabled            = null<br/>      kms_key_arn        = null<br/>      kms_alias          = "fleet-server-private-key"<br/>      extra_kms_policies = []<br/>    })<br/>    fargate_ephemeral_storage_kms = optional(object({<br/>      cmk_enabled        = optional(bool, null)<br/>      enabled            = optional(bool, null)<br/>      kms_key_arn        = optional(string, null)<br/>      kms_alias          = optional(string, "fleet-fargate-ephemeral-storage")<br/>      extra_kms_policies = optional(list(any), [])<br/>      }), {<br/>      cmk_enabled        = null<br/>      enabled            = null<br/>      kms_key_arn        = null<br/>      kms_alias          = "fleet-fargate-ephemeral-storage"<br/>      extra_kms_policies = []<br/>    })<br/>    server_tls_enabled = optional(bool, false)<br/>    service = optional(object({<br/>      name = optional(string, "fleet")<br/>      }), {<br/>      name = "fleet"<br/>    })<br/>    database = optional(object({<br/>      password_secret_arn         = optional(string, null)<br/>      password_secret_kms_key_arn = optional(string, null)<br/>      user                        = optional(string, null)<br/>      database                    = optional(string, null)<br/>      address                     = optional(string, null)<br/>      rr_address                  = optional(string, null)<br/>      }), {<br/>      password_secret_arn         = null<br/>      password_secret_kms_key_arn = null<br/>      user                        = null<br/>      database                    = null<br/>      address                     = null<br/>      rr_address                  = null<br/>    })<br/>    redis = optional(object({<br/>      address = string<br/>      use_tls = optional(bool, true)<br/>      }), {<br/>      address = null<br/>      use_tls = true<br/>    })<br/>    awslogs = optional(object({<br/>      name      = optional(string, null)<br/>      region    = optional(string, null)<br/>      create    = optional(bool, true)<br/>      prefix    = optional(string, "fleet")<br/>      retention = optional(number, 5)<br/>      kms = optional(object({<br/>        cmk_enabled        = optional(bool, null)<br/>        enabled            = optional(bool, null)<br/>        kms_key_arn        = optional(string, null)<br/>        kms_alias          = optional(string, "fleet-application-logs")<br/>        extra_kms_policies = optional(list(any), [])<br/>        }), {<br/>        cmk_enabled        = null<br/>        enabled            = null<br/>        kms_key_arn        = null<br/>        kms_alias          = "fleet-application-logs"<br/>        extra_kms_policies = []<br/>      })<br/>      }), {<br/>      name      = null<br/>      region    = null<br/>      create    = true<br/>      prefix    = "fleet"<br/>      retention = 5<br/>      kms = {<br/>        cmk_enabled        = null<br/>        enabled            = null<br/>        kms_key_arn        = null<br/>        kms_alias          = "fleet-application-logs"<br/>        extra_kms_policies = []<br/>      }<br/>    })<br/>    loadbalancer = optional(object({<br/>      arn = string<br/>      }), {<br/>      arn = null<br/>    })<br/>    extra_load_balancers = optional(list(any), [])<br/>    networking = optional(object({<br/>      subnets         = optional(list(string), null)<br/>      security_groups = optional(list(string), null)<br/>      ingress_sources = optional(object({<br/>        cidr_blocks      = optional(list(string), [])<br/>        ipv6_cidr_blocks = optional(list(string), [])<br/>        security_groups  = optional(list(string), [])<br/>        prefix_list_ids  = optional(list(string), [])<br/>        }), {<br/>        cidr_blocks      = []<br/>        ipv6_cidr_blocks = []<br/>        security_groups  = []<br/>        prefix_list_ids  = []<br/>      })<br/>      assign_public_ip = optional(bool, false)<br/>      }), {<br/>      subnets         = null<br/>      security_groups = null<br/>      ingress_sources = {<br/>        cidr_blocks      = []<br/>        ipv6_cidr_blocks = []<br/>        security_groups  = []<br/>        prefix_list_ids  = []<br/>      }<br/>      assign_public_ip = false<br/>    })<br/>    autoscaling = optional(object({<br/>      max_capacity                 = optional(number, 5)<br/>      min_capacity                 = optional(number, 1)<br/>      memory_tracking_target_value = optional(number, 80)<br/>      cpu_tracking_target_value    = optional(number, 80)<br/>      }), {<br/>      max_capacity                 = 5<br/>      min_capacity                 = 1<br/>      memory_tracking_target_value = 80<br/>      cpu_tracking_target_value    = 80<br/>    })<br/>    iam = optional(object({<br/>      role = optional(object({<br/>        name        = optional(string, "fleet-role")<br/>        policy_name = optional(string, "fleet-iam-policy")<br/>        }), {<br/>        name        = "fleet-role"<br/>        policy_name = "fleet-iam-policy"<br/>      })<br/>      execution = optional(object({<br/>        name        = optional(string, "fleet-execution-role")<br/>        policy_name = optional(string, "fleet-execution-role")<br/>        }), {<br/>        name        = "fleet-execution-role"<br/>        policy_name = "fleet-iam-policy-execution"<br/>      })<br/>      }), {<br/>      name = "fleetdm-execution-role"<br/>    })<br/>    software_installers = optional(object({<br/>      create_bucket                      = optional(bool, true)<br/>      bucket_name                        = optional(string, null)<br/>      bucket_prefix                      = optional(string, "fleet-software-installers-")<br/>      s3_object_prefix                   = optional(string, "")<br/>      cloudfront_distribution_arn        = optional(string, null)<br/>      enable_bucket_versioning           = optional(bool, false)<br/>      expire_noncurrent_versions         = optional(bool, true)<br/>      noncurrent_version_expiration_days = optional(number, 30)<br/>      create_kms_key                     = optional(bool, false)<br/>      kms_key_arn                        = optional(string, null)<br/>      kms_alias                          = optional(string, "fleet-software-installers")<br/>      extra_kms_policies                 = optional(list(any), [])<br/>      tags                               = optional(map(string), {})<br/>      }), {<br/>      create_bucket                      = true<br/>      bucket_name                        = null<br/>      bucket_prefix                      = "fleet-software-installers-"<br/>      s3_object_prefix                   = ""<br/>      cloudfront_distribution_arn        = null<br/>      enable_bucket_versioning           = false<br/>      expire_noncurrent_versions         = true<br/>      noncurrent_version_expiration_days = 30<br/>      create_kms_key                     = false<br/>      kms_key_arn                        = null<br/>      kms_alias                          = "fleet-software-installers"<br/>      extra_kms_policies                 = []<br/>      tags                               = {}<br/>    })<br/>  })</pre> | <pre>{<br/>  "autoscaling": {<br/>    "cpu_tracking_target_value": 80,<br/>    "max_capacity": 5,<br/>    "memory_tracking_target_value": 80,<br/>    "min_capacity": 1<br/>  },<br/>  "awslogs": {<br/>    "create": true,<br/>    "kms": {<br/>      "cmk_enabled": null,<br/>      "enabled": null,<br/>      "extra_kms_policies": [],<br/>      "kms_alias": "fleet-application-logs",<br/>      "kms_key_arn": null<br/>    },<br/>    "name": null,<br/>    "prefix": "fleet",<br/>    "region": null,<br/>    "retention": 5<br/>  },<br/>  "command": null,<br/>  "cpu": 512,<br/>  "database": {<br/>    "address": null,<br/>    "database": null,<br/>    "password_secret_arn": null,<br/>    "rr_address": null,<br/>    "user": null<br/>  },<br/>  "depends_on": [],<br/>  "ephemeral_storage": null,<br/>  "extra_environment_variables": {},<br/>  "extra_execution_iam_policies": [],<br/>  "extra_iam_policies": [],<br/>  "extra_load_balancers": [],<br/>  "extra_secrets": {},<br/>  "family": "fleet",<br/>  "fargate_ephemeral_storage_kms": {<br/>    "cmk_enabled": null,<br/>    "enabled": null,<br/>    "extra_kms_policies": [],<br/>    "kms_alias": "fleet-fargate-ephemeral-storage",<br/>    "kms_key_arn": null<br/>  },<br/>  "iam": {<br/>    "execution": {<br/>      "name": "fleet-execution-role",<br/>      "policy_name": "fleet-iam-policy-execution"<br/>    },<br/>    "role": {<br/>      "name": "fleet-role",<br/>      "policy_name": "fleet-iam-policy"<br/>    }<br/>  },<br/>  "iam_role_arn": null,<br/>  "image": "fleetdm/fleet:v4.95.0",<br/>  "loadbalancer": {<br/>    "arn": null<br/>  },<br/>  "mem": 4096,<br/>  "mount_points": [],<br/>  "networking": {<br/>    "assign_public_ip": false,<br/>    "ingress_sources": {<br/>      "cidr_blocks": [],<br/>      "ipv6_cidr_blocks": [],<br/>      "prefix_list_ids": [],<br/>      "security_groups": []<br/>    },<br/>    "security_groups": null,<br/>    "subnets": null<br/>  },<br/>  "pid_mode": null,<br/>  "private_key_delivery_method": "ecs",<br/>  "private_key_secret_arn": null,<br/>  "private_key_secret_kms": {<br/>    "cmk_enabled": null,<br/>    "enabled": null,<br/>    "extra_kms_policies": [],<br/>    "kms_alias": "fleet-server-private-key",<br/>    "kms_key_arn": null<br/>  },<br/>  "private_key_secret_name": "fleet-server-private-key",<br/>  "redis": {<br/>    "address": null,<br/>    "use_tls": true<br/>  },<br/>  "repository_credentials": "",<br/>  "security_group_name": "fleet",<br/>  "security_groups": null,<br/>  "server_tls_enabled": false,<br/>  "service": {<br/>    "name": "fleet"<br/>  },<br/>  "sidecars": [],<br/>  "software_installers": {<br/>    "bucket_name": null,<br/>    "bucket_prefix": "fleet-software-installers-",<br/>    "cloudfront_distribution_arn": null,<br/>    "create_bucket": true,<br/>    "create_kms_key": false,<br/>    "enable_bucket_versioning": false,<br/>    "expire_noncurrent_versions": true,<br/>    "extra_kms_policies": [],<br/>    "kms_alias": "fleet-software-installers",<br/>    "kms_key_arn": null,<br/>    "noncurrent_version_expiration_days": 30,<br/>    "s3_object_prefix": "",<br/>    "tags": {}<br/>  },<br/>  "task_cpu": null,<br/>  "task_mem": null,<br/>  "volumes": []<br/>}</pre> | no |
| <a name="input_kms_base_policy"></a> [kms\_base\_policy](#input\_kms\_base\_policy) | Optional base KMS key-policy statements to apply to module-created CMKs before module-required service access statements are merged in. If null, the module defaults to the historical root `kms:*` statement. | <pre>list(object({<br/>    sid    = string<br/>    effect = string<br/>    principals = object({<br/>      type        = string<br/>      identifiers = list(string)<br/>    })<br/>    actions   = list(string)<br/>    resources = list(string)<br/>    conditions = optional(list(object({<br/>      test     = string<br/>      variable = string<br/>      values   = list(string)<br/>    })), [])<br/>  }))</pre> | `null` | no |
| <a name="input_migration_config"></a> [migration\_config](#input\_migration\_config) | The configuration object for Fleet's migration task. | <pre>object({<br/>    mem = number<br/>    cpu = number<br/>  })</pre> | <pre>{<br/>  "cpu": 1024,<br/>  "mem": 2048<br/>}</pre> | no |
| <a name="input_rds_config"></a> [rds\_config](#input\_rds\_config) | The config for the terraform-aws-modules/rds-aurora/aws module. Deprecated: use rds\_configs instead. | <pre>object({<br/>    name                            = optional(string, "fleet")<br/>    engine_version                  = optional(string, "8.0.mysql_aurora.3.08.2")<br/>    instance_class                  = optional(string, "db.t4g.large")<br/>    subnets                         = optional(list(string), [])<br/>    allowed_security_groups         = optional(list(string), [])<br/>    allowed_cidr_blocks             = optional(list(string), [])<br/>    apply_immediately               = optional(bool, true)<br/>    monitoring_interval             = optional(number, 10)<br/>    backtrack_window                = optional(number, null)<br/>    db_parameter_group_name         = optional(string)<br/>    db_parameters                   = optional(map(string), {})<br/>    db_cluster_parameter_group_name = optional(string)<br/>    db_cluster_parameters           = optional(map(string), {})<br/>    enabled_cloudwatch_logs_exports = optional(list(string), [])<br/>    final_snapshot_identifier       = optional(string, null)<br/>    password_secret_kms = optional(object({<br/>      cmk_enabled        = optional(bool, false)<br/>      kms_key_arn        = optional(string, null)<br/>      kms_alias          = optional(string, "fleet-rds-password-secret")<br/>      extra_kms_policies = optional(list(any), [])<br/>      }), {<br/>      cmk_enabled        = false<br/>      kms_key_arn        = null<br/>      kms_alias          = "fleet-rds-password-secret"<br/>      extra_kms_policies = []<br/>    })<br/>    storage_kms = optional(object({<br/>      cmk_enabled        = optional(bool, false)<br/>      kms_key_arn        = optional(string, null)<br/>      kms_alias          = optional(string, "fleet-rds-storage")<br/>      extra_kms_policies = optional(list(any), [])<br/>      }), {<br/>      cmk_enabled        = false<br/>      kms_key_arn        = null<br/>      kms_alias          = "fleet-rds-storage"<br/>      extra_kms_policies = []<br/>    })<br/>    observability = optional(object({<br/>      performance_insights_enabled = optional(bool, true)<br/>      retention_period             = optional(number, null)<br/>      database_insights_mode       = optional(string, null)<br/>      kms = optional(object({<br/>        cmk_enabled        = optional(bool, false)<br/>        kms_key_arn        = optional(string, null)<br/>        kms_alias          = optional(string, "fleet-rds-performance-insights")<br/>        extra_kms_policies = optional(list(any), [])<br/>        }), {<br/>        cmk_enabled        = false<br/>        kms_key_arn        = null<br/>        kms_alias          = "fleet-rds-performance-insights"<br/>        extra_kms_policies = []<br/>      })<br/>      }), {<br/>      performance_insights_enabled = true<br/>      retention_period             = null<br/>      database_insights_mode       = null<br/>      kms = {<br/>        cmk_enabled        = false<br/>        kms_key_arn        = null<br/>        kms_alias          = "fleet-rds-performance-insights"<br/>        extra_kms_policies = []<br/>      }<br/>    })<br/>    cloudwatch_log_group = optional(object({<br/>      retention_in_days = optional(number, null)<br/>      skip_destroy      = optional(bool, false)<br/>      kms = optional(object({<br/>        cmk_enabled        = optional(bool, false)<br/>        kms_key_arn        = optional(string, null)<br/>        kms_alias          = optional(string, "fleet-rds-logs")<br/>        extra_kms_policies = optional(list(any), [])<br/>        }), {<br/>        cmk_enabled        = false<br/>        kms_key_arn        = null<br/>        kms_alias          = "fleet-rds-logs"<br/>        extra_kms_policies = []<br/>      })<br/>      }), {<br/>      retention_in_days = null<br/>      skip_destroy      = false<br/>      kms = {<br/>        cmk_enabled        = false<br/>        kms_key_arn        = null<br/>        kms_alias          = "fleet-rds-logs"<br/>        extra_kms_policies = []<br/>      }<br/>    })<br/>    master_username              = optional(string, "fleet")<br/>    database_name                = optional(string, "fleet")<br/>    snapshot_identifier          = optional(string)<br/>    cluster_tags                 = optional(map(string), {})<br/>    preferred_maintenance_window = optional(string, "thu:23:00-fri:00:00")<br/>    skip_final_snapshot          = optional(bool, true)<br/>    backup_retention_period      = optional(number, 7)<br/>    replicas                     = optional(number, 2)<br/>    serverless                   = optional(bool, false)<br/>    serverless_min_capacity      = optional(number, 2)<br/>    serverless_max_capacity      = optional(number, 10)<br/>    restore_to_point_in_time     = optional(map(string), {})<br/>  })</pre> | <pre>{<br/>  "allowed_cidr_blocks": [],<br/>  "allowed_security_groups": [],<br/>  "apply_immediately": true,<br/>  "backtrack_window": null,<br/>  "backup_retention_period": 7,<br/>  "cloudwatch_log_group": {<br/>    "kms": {<br/>      "cmk_enabled": false,<br/>      "extra_kms_policies": [],<br/>      "kms_alias": "fleet-rds-logs",<br/>      "kms_key_arn": null<br/>    },<br/>    "retention_in_days": null,<br/>    "skip_destroy": false<br/>  },<br/>  "cluster_tags": {},<br/>  "database_name": "fleet",<br/>  "db_cluster_parameter_group_name": null,<br/>  "db_cluster_parameters": {},<br/>  "db_parameter_group_name": null,<br/>  "db_parameters": {},<br/>  "enabled_cloudwatch_logs_exports": [],<br/>  "engine_version": "8.0.mysql_aurora.3.08.2",<br/>  "final_snapshot_identifier": null,<br/>  "instance_class": "db.t4g.large",<br/>  "master_username": "fleet",<br/>  "monitoring_interval": 10,<br/>  "name": "fleet",<br/>  "observability": {<br/>    "database_insights_mode": null,<br/>    "kms": {<br/>      "cmk_enabled": false,<br/>      "extra_kms_policies": [],<br/>      "kms_alias": "fleet-rds-performance-insights",<br/>      "kms_key_arn": null<br/>    },<br/>    "performance_insights_enabled": true,<br/>    "retention_period": null<br/>  },<br/>  "password_secret_kms": {<br/>    "cmk_enabled": false,<br/>    "extra_kms_policies": [],<br/>    "kms_alias": "fleet-rds-password-secret",<br/>    "kms_key_arn": null<br/>  },<br/>  "preferred_maintenance_window": "thu:23:00-fri:00:00",<br/>  "replicas": 2,<br/>  "restore_to_point_in_time": {},<br/>  "serverless": false,<br/>  "serverless_max_capacity": 10,<br/>  "serverless_min_capacity": 2,<br/>  "skip_final_snapshot": true,<br/>  "snapshot_identifier": null,<br/>  "storage_kms": {<br/>    "cmk_enabled": false,<br/>    "extra_kms_policies": [],<br/>    "kms_alias": "fleet-rds-storage",<br/>    "kms_key_arn": null<br/>  },<br/>  "subnets": []<br/>}</pre> | no |
| <a name="input_rds_configs"></a> [rds\_configs](#input\_rds\_configs) | Map of named Aurora cluster configurations for blue-green cutovers. When set, rds\_config is ignored. | <pre>map(object({<br/>    name                            = optional(string, "fleet")<br/>    engine_version                  = optional(string, "8.0.mysql_aurora.3.08.2")<br/>    instance_class                  = optional(string, "db.t4g.large")<br/>    subnets                         = optional(list(string), [])<br/>    allowed_security_groups         = optional(list(string), [])<br/>    allowed_cidr_blocks             = optional(list(string), [])<br/>    apply_immediately               = optional(bool, true)<br/>    monitoring_interval             = optional(number, 10)<br/>    backtrack_window                = optional(number, null)<br/>    db_parameter_group_name         = optional(string)<br/>    db_parameters                   = optional(map(string), {})<br/>    db_cluster_parameter_group_name = optional(string)<br/>    db_cluster_parameters           = optional(map(string), {})<br/>    enabled_cloudwatch_logs_exports = optional(list(string), [])<br/>    final_snapshot_identifier       = optional(string, null)<br/>    password_secret_kms = optional(object({<br/>      cmk_enabled        = optional(bool, false)<br/>      kms_key_arn        = optional(string, null)<br/>      kms_alias          = optional(string, "fleet-rds-password-secret")<br/>      extra_kms_policies = optional(list(any), [])<br/>      }), {<br/>      cmk_enabled        = false<br/>      kms_key_arn        = null<br/>      kms_alias          = "fleet-rds-password-secret"<br/>      extra_kms_policies = []<br/>    })<br/>    storage_kms = optional(object({<br/>      cmk_enabled        = optional(bool, false)<br/>      kms_key_arn        = optional(string, null)<br/>      kms_alias          = optional(string, "fleet-rds-storage")<br/>      extra_kms_policies = optional(list(any), [])<br/>      }), {<br/>      cmk_enabled        = false<br/>      kms_key_arn        = null<br/>      kms_alias          = "fleet-rds-storage"<br/>      extra_kms_policies = []<br/>    })<br/>    observability = optional(object({<br/>      performance_insights_enabled = optional(bool, true)<br/>      retention_period             = optional(number, null)<br/>      database_insights_mode       = optional(string, null)<br/>      kms = optional(object({<br/>        cmk_enabled        = optional(bool, false)<br/>        kms_key_arn        = optional(string, null)<br/>        kms_alias          = optional(string, "fleet-rds-performance-insights")<br/>        extra_kms_policies = optional(list(any), [])<br/>        }), {<br/>        cmk_enabled        = false<br/>        kms_key_arn        = null<br/>        kms_alias          = "fleet-rds-performance-insights"<br/>        extra_kms_policies = []<br/>      })<br/>      }), {<br/>      performance_insights_enabled = true<br/>      retention_period             = null<br/>      database_insights_mode       = null<br/>      kms = {<br/>        cmk_enabled        = false<br/>        kms_key_arn        = null<br/>        kms_alias          = "fleet-rds-performance-insights"<br/>        extra_kms_policies = []<br/>      }<br/>    })<br/>    cloudwatch_log_group = optional(object({<br/>      retention_in_days = optional(number, null)<br/>      skip_destroy      = optional(bool, false)<br/>      kms = optional(object({<br/>        cmk_enabled        = optional(bool, false)<br/>        kms_key_arn        = optional(string, null)<br/>        kms_alias          = optional(string, "fleet-rds-logs")<br/>        extra_kms_policies = optional(list(any), [])<br/>        }), {<br/>        cmk_enabled        = false<br/>        kms_key_arn        = null<br/>        kms_alias          = "fleet-rds-logs"<br/>        extra_kms_policies = []<br/>      })<br/>      }), {<br/>      retention_in_days = null<br/>      skip_destroy      = false<br/>      kms = {<br/>        cmk_enabled        = false<br/>        kms_key_arn        = null<br/>        kms_alias          = "fleet-rds-logs"<br/>        extra_kms_policies = []<br/>      }<br/>    })<br/>    master_username              = optional(string, "fleet")<br/>    database_name                = optional(string, "fleet")<br/>    snapshot_identifier          = optional(string)<br/>    cluster_tags                 = optional(map(string), {})<br/>    preferred_maintenance_window = optional(string, "thu:23:00-fri:00:00")<br/>    skip_final_snapshot          = optional(bool, true)<br/>    backup_retention_period      = optional(number, 7)<br/>    replicas                     = optional(number, 2)<br/>    serverless                   = optional(bool, false)<br/>    serverless_min_capacity      = optional(number, 2)<br/>    serverless_max_capacity      = optional(number, 10)<br/>    restore_to_point_in_time     = optional(map(string), {})<br/>  }))</pre> | `null` | no |
| <a name="input_redis_config"></a> [redis\_config](#input\_redis\_config) | The config for the cloudposse/elasticache-redis/aws module. Deprecated: use redis\_configs instead. | <pre>object({<br/>    name                          = optional(string, "fleet")<br/>    replication_group_id          = optional(string)<br/>    elasticache_subnet_group_name = optional(string)<br/>    allowed_security_group_ids    = optional(list(string), [])<br/>    subnets                       = optional(list(string))<br/>    availability_zones            = optional(list(string))<br/>    cluster_size                  = optional(number, 3)<br/>    instance_type                 = optional(string, "cache.m5.large")<br/>    apply_immediately             = optional(bool, true)<br/>    automatic_failover_enabled    = optional(bool, false)<br/>    engine                        = optional(string, "redis")<br/>    engine_version                = optional(string, "7.1")<br/>    family                        = optional(string, "redis7")<br/>    at_rest_encryption_enabled    = optional(bool, true)<br/>    at_rest_kms = optional(object({<br/>      cmk_enabled        = optional(bool, false)<br/>      kms_key_arn        = optional(string, null)<br/>      kms_alias          = optional(string, "fleet-redis-at-rest")<br/>      extra_kms_policies = optional(list(any), [])<br/>      }), {<br/>      cmk_enabled        = false<br/>      kms_key_arn        = null<br/>      kms_alias          = "fleet-redis-at-rest"<br/>      extra_kms_policies = []<br/>    })<br/>    transit_encryption_enabled = optional(bool, true)<br/>    parameter = optional(list(object({<br/>      name  = string<br/>      value = string<br/>    })), [])<br/>    cloudwatch_log_group = optional(object({<br/>      retention_in_days = optional(number, null)<br/>      skip_destroy      = optional(bool, false)<br/>      kms = optional(object({<br/>        cmk_enabled        = optional(bool, false)<br/>        kms_key_arn        = optional(string, null)<br/>        kms_alias          = optional(string, "fleet-redis-logs")<br/>        extra_kms_policies = optional(list(any), [])<br/>        }), {<br/>        cmk_enabled        = false<br/>        kms_key_arn        = null<br/>        kms_alias          = "fleet-redis-logs"<br/>        extra_kms_policies = []<br/>      })<br/>      }), {<br/>      retention_in_days = null<br/>      skip_destroy      = false<br/>      kms = {<br/>        cmk_enabled = false<br/>        kms_key_arn = null<br/>        kms_alias   = "fleet-redis-logs"<br/>      }<br/>    })<br/>    log_delivery_configuration = optional(list(map(any)), [])<br/>    tags                       = optional(map(string), {})<br/>  })</pre> | <pre>{<br/>  "allowed_security_group_ids": [],<br/>  "apply_immediately": true,<br/>  "at_rest_encryption_enabled": true,<br/>  "at_rest_kms": {<br/>    "cmk_enabled": false,<br/>    "extra_kms_policies": [],<br/>    "kms_alias": "fleet-redis-at-rest",<br/>    "kms_key_arn": null<br/>  },<br/>  "automatic_failover_enabled": false,<br/>  "availability_zones": null,<br/>  "cloudwatch_log_group": {<br/>    "kms": {<br/>      "cmk_enabled": false,<br/>      "extra_kms_policies": [],<br/>      "kms_alias": "fleet-redis-logs",<br/>      "kms_key_arn": null<br/>    },<br/>    "retention_in_days": null,<br/>    "skip_destroy": false<br/>  },<br/>  "cluster_size": 3,<br/>  "elasticache_subnet_group_name": null,<br/>  "engine": "redis",<br/>  "engine_version": "7.1",<br/>  "family": "redis7",<br/>  "instance_type": "cache.m5.large",<br/>  "log_delivery_configuration": [],<br/>  "name": "fleet",<br/>  "parameter": [],<br/>  "replication_group_id": null,<br/>  "subnets": null,<br/>  "tags": {},<br/>  "transit_encryption_enabled": true<br/>}</pre> | no |
| <a name="input_redis_configs"></a> [redis\_configs](#input\_redis\_configs) | Map of named ElastiCache replication group configurations for blue-green cutovers. When set, redis\_config is ignored. | <pre>map(object({<br/>    name                          = optional(string, "fleet")<br/>    replication_group_id          = optional(string)<br/>    elasticache_subnet_group_name = optional(string)<br/>    allowed_security_group_ids    = optional(list(string), [])<br/>    subnets                       = optional(list(string))<br/>    availability_zones            = optional(list(string))<br/>    cluster_size                  = optional(number, 3)<br/>    instance_type                 = optional(string, "cache.m5.large")<br/>    apply_immediately             = optional(bool, true)<br/>    automatic_failover_enabled    = optional(bool, false)<br/>    engine                        = optional(string, "redis")<br/>    engine_version                = optional(string, "7.1")<br/>    family                        = optional(string, "redis7")<br/>    at_rest_encryption_enabled    = optional(bool, true)<br/>    at_rest_kms = optional(object({<br/>      cmk_enabled        = optional(bool, false)<br/>      kms_key_arn        = optional(string, null)<br/>      kms_alias          = optional(string, "fleet-redis-at-rest")<br/>      extra_kms_policies = optional(list(any), [])<br/>      }), {<br/>      cmk_enabled        = false<br/>      kms_key_arn        = null<br/>      kms_alias          = "fleet-redis-at-rest"<br/>      extra_kms_policies = []<br/>    })<br/>    transit_encryption_enabled = optional(bool, true)<br/>    parameter = optional(list(object({<br/>      name  = string<br/>      value = string<br/>    })), [])<br/>    cloudwatch_log_group = optional(object({<br/>      retention_in_days = optional(number, null)<br/>      skip_destroy      = optional(bool, false)<br/>      kms = optional(object({<br/>        cmk_enabled        = optional(bool, false)<br/>        kms_key_arn        = optional(string, null)<br/>        kms_alias          = optional(string, "fleet-redis-logs")<br/>        extra_kms_policies = optional(list(any), [])<br/>        }), {<br/>        cmk_enabled        = false<br/>        kms_key_arn        = null<br/>        kms_alias          = "fleet-redis-logs"<br/>        extra_kms_policies = []<br/>      })<br/>      }), {<br/>      retention_in_days = null<br/>      skip_destroy      = false<br/>      kms = {<br/>        cmk_enabled = false<br/>        kms_key_arn = null<br/>        kms_alias   = "fleet-redis-logs"<br/>      }<br/>    })<br/>    log_delivery_configuration = optional(list(map(any)), [])<br/>    tags                       = optional(map(string), {})<br/>  }))</pre> | `null` | no |
| <a name="input_vpc"></a> [vpc](#input\_vpc) | n/a | <pre>object({<br/>    name                = optional(string, "fleet")<br/>    cidr                = optional(string, "10.10.0.0/16")<br/>    azs                 = optional(list(string), ["us-east-2a", "us-east-2b", "us-east-2c"])<br/>    private_subnets     = optional(list(string), ["10.10.1.0/24", "10.10.2.0/24", "10.10.3.0/24"])<br/>    public_subnets      = optional(list(string), ["10.10.11.0/24", "10.10.12.0/24", "10.10.13.0/24"])<br/>    database_subnets    = optional(list(string), ["10.10.21.0/24", "10.10.22.0/24", "10.10.23.0/24"])<br/>    elasticache_subnets = optional(list(string), ["10.10.31.0/24", "10.10.32.0/24", "10.10.33.0/24"])<br/><br/>    create_database_subnet_group                    = optional(bool, false)<br/>    create_database_subnet_route_table              = optional(bool, true)<br/>    create_elasticache_subnet_group                 = optional(bool, true)<br/>    create_elasticache_subnet_route_table           = optional(bool, true)<br/>    enable_vpn_gateway                              = optional(bool, false)<br/>    one_nat_gateway_per_az                          = optional(bool, false)<br/>    single_nat_gateway                              = optional(bool, true)<br/>    enable_nat_gateway                              = optional(bool, true)<br/>    enable_s3_gateway_endpoint                      = optional(bool, true)<br/>    enable_dns_hostnames                            = optional(bool, false)<br/>    enable_dns_support                              = optional(bool, true)<br/>    enable_flow_log                                 = optional(bool, false)<br/>    create_flow_log_cloudwatch_log_group            = optional(bool, false)<br/>    create_flow_log_cloudwatch_iam_role             = optional(bool, false)<br/>    flow_log_max_aggregation_interval               = optional(number, 600)<br/>    flow_log_cloudwatch_log_group_name_prefix       = optional(string, "/aws/vpc-flow-log/")<br/>    flow_log_cloudwatch_log_group_name_suffix       = optional(string, "")<br/>    flow_log_cloudwatch_log_group_retention_in_days = optional(number, null)<br/>    flow_log_cloudwatch_log_group_kms = optional(object({<br/>      cmk_enabled        = optional(bool, false)<br/>      kms_key_arn        = optional(string, null)<br/>      kms_alias          = optional(string, "fleet-vpc-flow-logs")<br/>      extra_kms_policies = optional(list(any), [])<br/>      }), {<br/>      cmk_enabled        = false<br/>      kms_key_arn        = null<br/>      kms_alias          = "fleet-vpc-flow-logs"<br/>      extra_kms_policies = []<br/>    })<br/>    vpc_flow_log_tags = optional(map(string), {})<br/><br/>    manage_default_network_acl = optional(bool, true)<br/>    default_network_acl_ingress = optional(list(map(string)), [<br/>      {<br/>        rule_no    = 100<br/>        action     = "allow"<br/>        from_port  = 0<br/>        to_port    = 0<br/>        protocol   = "-1"<br/>        cidr_block = "0.0.0.0/0"<br/>      },<br/>      {<br/>        rule_no         = 101<br/>        action          = "allow"<br/>        from_port       = 0<br/>        to_port         = 0<br/>        protocol        = "-1"<br/>        ipv6_cidr_block = "::/0"<br/>    }])<br/>    default_network_acl_egress = optional(list(map(string)), [<br/>      {<br/>        rule_no    = 100<br/>        action     = "allow"<br/>        from_port  = 0<br/>        to_port    = 0<br/>        protocol   = "-1"<br/>        cidr_block = "0.0.0.0/0"<br/>      },<br/>      {<br/>        rule_no         = 101<br/>        action          = "allow"<br/>        from_port       = 0<br/>        to_port         = 0<br/>        protocol        = "-1"<br/>        ipv6_cidr_block = "::/0"<br/>    }])<br/>  })</pre> | <pre>{<br/>  "azs": [<br/>    "us-east-2a",<br/>    "us-east-2b",<br/>    "us-east-2c"<br/>  ],<br/>  "cidr": "10.10.0.0/16",<br/>  "create_database_subnet_group": false,<br/>  "create_database_subnet_route_table": true,<br/>  "create_elasticache_subnet_group": true,<br/>  "create_elasticache_subnet_route_table": true,<br/>  "create_flow_log_cloudwatch_iam_role": false,<br/>  "create_flow_log_cloudwatch_log_group": false,<br/>  "database_subnets": [<br/>    "10.10.21.0/24",<br/>    "10.10.22.0/24",<br/>    "10.10.23.0/24"<br/>  ],<br/>  "default_network_acl_egress": [<br/>    {<br/>      "action": "allow",<br/>      "cidr_block": "0.0.0.0/0",<br/>      "from_port": 0,<br/>      "protocol": "-1",<br/>      "rule_no": 100,<br/>      "to_port": 0<br/>    },<br/>    {<br/>      "action": "allow",<br/>      "from_port": 0,<br/>      "ipv6_cidr_block": "::/0",<br/>      "protocol": "-1",<br/>      "rule_no": 101,<br/>      "to_port": 0<br/>    }<br/>  ],<br/>  "default_network_acl_ingress": [<br/>    {<br/>      "action": "allow",<br/>      "cidr_block": "0.0.0.0/0",<br/>      "from_port": 0,<br/>      "protocol": "-1",<br/>      "rule_no": 100,<br/>      "to_port": 0<br/>    },<br/>    {<br/>      "action": "allow",<br/>      "from_port": 0,<br/>      "ipv6_cidr_block": "::/0",<br/>      "protocol": "-1",<br/>      "rule_no": 101,<br/>      "to_port": 0<br/>    }<br/>  ],<br/>  "elasticache_subnets": [<br/>    "10.10.31.0/24",<br/>    "10.10.32.0/24",<br/>    "10.10.33.0/24"<br/>  ],<br/>  "enable_dns_hostnames": false,<br/>  "enable_dns_support": true,<br/>  "enable_flow_log": false,<br/>  "enable_nat_gateway": true,<br/>  "enable_s3_gateway_endpoint": true,<br/>  "enable_vpn_gateway": false,<br/>  "flow_log_cloudwatch_log_group_kms": {<br/>    "cmk_enabled": false,<br/>    "extra_kms_policies": [],<br/>    "kms_alias": "fleet-vpc-flow-logs",<br/>    "kms_key_arn": null<br/>  },<br/>  "flow_log_cloudwatch_log_group_name_prefix": "/aws/vpc-flow-log/",<br/>  "flow_log_cloudwatch_log_group_name_suffix": "",<br/>  "flow_log_cloudwatch_log_group_retention_in_days": null,<br/>  "flow_log_max_aggregation_interval": 600,<br/>  "manage_default_network_acl": true,<br/>  "name": "fleet",<br/>  "one_nat_gateway_per_az": false,<br/>  "private_subnets": [<br/>    "10.10.1.0/24",<br/>    "10.10.2.0/24",<br/>    "10.10.3.0/24"<br/>  ],<br/>  "public_subnets": [<br/>    "10.10.11.0/24",<br/>    "10.10.12.0/24",<br/>    "10.10.13.0/24"<br/>  ],<br/>  "single_nat_gateway": true,<br/>  "vpc_flow_log_tags": {}<br/>}</pre> | no |

## Outputs

| Name | Description |
| ---- | ----------- |
| <a name="output_byo-vpc"></a> [byo-vpc](#output\_byo-vpc) | n/a |
| <a name="output_s3_gateway_endpoint"></a> [s3\_gateway\_endpoint](#output\_s3\_gateway\_endpoint) | The S3 gateway VPC endpoint attached to the private route tables, or null when vpc.enable\_s3\_gateway\_endpoint is false. Use .id for aws:SourceVpce bucket policy conditions and .prefix\_list\_id for security group rules. |
| <a name="output_vpc"></a> [vpc](#output\_vpc) | n/a |
