# Terraform AWS Fleet Database Migration Module

This Terraform module provides a mechanism to trigger database migrations for a Fleet application running on AWS ECS. It is designed to integrate into an infrastructure deployment pipeline, ensuring that database schema changes are applied gracefully, typically during application upgrades.

The core functionality relies on a `null_resource` which executes a local script (`migrate.sh`) when specific triggers change (primarily the `task_definition_revision`). This script is expected to handle the actual migration process, which usually involves:

1.  Scaling down the main Fleet application ECS service.
2.  Running a one-off ECS task using the *new* task definition revision (which contains the updated application code capable of performing the migration). This task executes the necessary Fleet migration command (e.g., `fleetctl prepare db`).
3.  Scaling the main Fleet application ECS service back up once the migration is complete.

## Usage

```hcl
module "fleet_migration" {
  source = "./path/to/this/module" # Or Git source

  ecs_cluster              = "my-fleet-cluster"
  ecs_service              = "my-fleet-service"
  task_definition          = "arn:aws:ecs:us-west-2:123456789012:task-definition/my-fleet-app" # Base ARN without revision
  task_definition_revision = 5 # The *new* revision to migrate *to*
  min_capacity             = 0 # Scale down to this during migration
  max_capacity             = 5 # Set maximum target scale after migration
  desired_count            = 2 # Scale back up to this after migration
  subnets                  = ["subnet-xxxxxxxxxxxxxxxxx", "subnet-yyyyyyyyyyyyyyyyy"]
  security_groups          = ["sg-xxxxxxxxxxxxxxxxx"]

  # Optional: Specify if a separate vulnerability processing service needs coordination
  # vuln_service             = "my-fleet-vuln-service"

  # Optional: Provide an IAM Role ARN for the local-exec script to assume
  # assume_role_arn          = "arn:aws:iam::123456789012:role/MyMigrationRole"
  # assume_role_session_name = "TerraformFleetMigration"

  # Optional: Maximum time in seconds to wait for the migration task (default 600).
  # Increase to 1800+ for large production databases with heavy schema migrations.
  # timeout_seconds          = 600

  # Optional: Maximum time in seconds to wait for a scaled-down service's tasks to stop
  # before migrations run (default 900). Increase if the load balancer's deregistration
  # delay is longer than the default 300s.
  # scale_down_timeout_seconds = 900

  # Optional: Show a "Fleet is updating" page (HTTP 503) while the service is scaled down,
  # instead of the load balancer's default 502/503 pages. See "Maintenance page" below.
  # maintenance_page_listener_arn  = "arn:aws:elasticloadbalancing:us-west-2:123456789012:listener/app/my-fleet/abc/def"
  # maintenance_page_host_headers  = ["fleet.example.com"]
  # maintenance_page_rule_priority = 50
  # maintenance_page_html          = file("my-maintenance.html") # Defaults to the bundled maintenance.html

  # Ensure this module depends on the resource that creates/updates the task definition revision
  # For example:
  # depends_on = [aws_ecs_task_definition.fleet_app]
}
```

## Workflow

1.  When `var.task_definition_revision` changes, Terraform triggers the `null_resource`.
2.  The `local-exec` provisioner executes the `migrate.sh` script located within the module's directory.
3.  It passes essential AWS and ECS details (region, cluster, service, task definition, revision, network configuration, scaling parameters, optional role ARN) as command-line arguments or environment variables to the script.
4.  The `migrate.sh` script (which you must provide and maintain) performs the migration steps against the Fleet database, using the provided parameters to interact with AWS ECS.

## Maintenance page

While the Fleet service is scaled down, the load balancer has nothing to forward to and answers browsers with its own bare "502 Bad Gateway" or "503 Service Temporarily Unavailable" page. Setting `maintenance_page_listener_arn` to the load balancer's HTTPS listener replaces that with a branded "Fleet is updating" page for the duration of the migration. Leaving it unset, null, or empty disables the page.

*   Before scaling down, `migrate.sh` adds a temporary fixed-response rule (HTTP 503, `text/html`) to the listener, and finishes once the scaled-up tasks pass the target group's health checks. A separate `null_resource` then removes the rule with `remove-maintenance-page.sh`.
*   If the removal fails, the apply fails and only that cleanup runs again on the next apply; the migrations do not. If the migration itself fails, the page stays up until the next successful apply or a manual removal.
*   The cleanup uses the current `maintenance_page_listener_arn`, `maintenance_page_rule_priority`, `ecs_cluster`, and `ecs_service`. Finish a failed cleanup before changing any of them, or before disabling the page; otherwise the retry looks in the wrong place, reports success, and leaves the old rule up. In that case, remove it by hand with the old values.
*   The rule is created with the AWS CLI rather than Terraform, so it never appears in state or in a plan. It is tagged `fleet-terraform:managed-by=<ecs_cluster>/<ecs_service>`, identifying the deployment that owns it.
*   `maintenance_page_rule_priority` must be unused by anything else and lower than the priority of the rules that forward to Fleet. If this deployment's own tagged rule already holds that priority (left by an interrupted run), the script reuses it on the next apply. After an interrupted run, verify in ECS that the previous one-off migration task is no longer running before retrying. The rule tag identifies the deployment, not the task's status. It refuses to run if any other rule holds that priority.
*   API clients and agents still receive a 503 during the window, as they do without the page.
*   The page is `maintenance.html` unless `maintenance_page_html` is set. A load balancer fixed response is limited to 1,024 characters, so the bundled page loads its illustration and font from external URLs and falls back to plain text if they are unreachable.
*   To remove the rule by hand, run `bash remove-maintenance-page.sh <listener-arn> <ecs-cluster> <ecs-service> [priority, default 50]` with the same AWS CLI credentials. Set `ASSUME_ROLE_ARN` (and optionally `ASSUME_ROLE_SESSION_NAME`) to assume a role first, as the module does with `assume_role_arn`. It deletes the rule at that priority only if its tag names that cluster and service, and succeeds if there is nothing to remove.

## Prerequisites

*   **`bash` shell:** Must be available in the environment where Terraform is executed.
*   **AWS CLI:** Must be installed and configured with credentials in the environment where Terraform is executed. The credentials need permissions to perform ECS actions (DescribeServices, UpdateService, RunTask, ListTasks, DescribeTasks), Elastic Load Balancing actions when the maintenance page is enabled (DescribeRules, DescribeTags, CreateRule, AddTags, DeleteRule, DescribeTargetHealth), and potentially STS AssumeRole if `assume_role_arn` is provided.
*   **`migrate.sh` script:** A script named `migrate.sh` *must* exist within this module's directory (`path.module`). This script contains the actual logic for scaling services and running the migration task. **This module only triggers the script; it does not contain the migration logic itself.**
*   **Existing Resources:** The specified ECS Cluster, Service, Task Definition (base ARN), Subnets, and Security Groups must exist.

## Important Considerations

*   **`local-exec`:** This provisioner runs commands on the machine executing Terraform. Ensure this machine has the necessary tools (bash, AWS CLI) and network access/credentials to interact with your AWS environment. This might require specific configuration in CI/CD pipelines.
*   **IAM Permissions:** The credentials used by `local-exec` (either default AWS credentials or the assumed role specified by `assume_role_arn`) require sufficient IAM permissions to manage the specified ECS services and tasks.
*   **State:** The `null_resource` uses the `task_definition_revision` in its `triggers` map. This ensures that Terraform re-runs the provisioner if (and only if) the revision number changes between applies.

## Requirements

| Name | Version |
| ---- | ------- |
| <a name="requirement_terraform"></a> [terraform](#requirement\_terraform) | >= 1.2.0 |
| <a name="requirement_aws"></a> [aws](#requirement\_aws) | >= 6.0.0 |
| <a name="requirement_null"></a> [null](#requirement\_null) | >= 2.1.0 |

## Providers

| Name | Version |
| ---- | ------- |
| <a name="provider_aws"></a> [aws](#provider\_aws) | >= 6.0.0 |
| <a name="provider_null"></a> [null](#provider\_null) | >= 2.1.0 |

## Modules

No modules.

## Resources

| Name | Type |
| ---- | ---- |
| [null_resource.main](https://registry.terraform.io/providers/hashicorp/null/latest/docs/resources/resource) | resource |
| [null_resource.maintenance_page_cleanup](https://registry.terraform.io/providers/hashicorp/null/latest/docs/resources/resource) | resource |
| [aws_region.current](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/region) | data source |

## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| <a name="input_assume_role_arn"></a> [assume\_role\_arn](#input\_assume\_role\_arn) | ARN of the IAM role to assume for ECS permissions | `string` | `""` | no |
| <a name="input_assume_role_session_name"></a> [assume\_role\_session\_name](#input\_assume\_role\_session\_name) | Session name to use when assuming the IAM role | `string` | `""` | no |
| <a name="input_desired_count"></a> [desired\_count](#input\_desired\_count) | n/a | `number` | n/a | yes |
| <a name="input_ecs_cluster"></a> [ecs\_cluster](#input\_ecs\_cluster) | n/a | `string` | n/a | yes |
| <a name="input_ecs_service"></a> [ecs\_service](#input\_ecs\_service) | n/a | `string` | n/a | yes |
| <a name="input_maintenance_page_host_headers"></a> [maintenance\_page\_host\_headers](#input\_maintenance\_page\_host\_headers) | Host headers the maintenance page rule matches, e.g. ["fleet.example.com"]. Leave empty to match every request on the listener. | `list(string)` | `[]` | no |
| <a name="input_maintenance_page_html"></a> [maintenance\_page\_html](#input\_maintenance\_page\_html) | HTML body of the maintenance page. Leave null to use the bundled maintenance.html. Limited to 1024 characters. | `string` | `null` | no |
| <a name="input_maintenance_page_listener_arn"></a> [maintenance\_page\_listener\_arn](#input\_maintenance\_page\_listener\_arn) | ARN of the load balancer's HTTPS listener. When set, a temporary rule on this listener answers requests with a "Fleet is updating" page (HTTP 503) while the service is scaled down for migrations, instead of the load balancer's default 502/503 pages. Leave unset, null, or empty to disable. | `string` | `""` | no |
| <a name="input_maintenance_page_rule_priority"></a> [maintenance\_page\_rule\_priority](#input\_maintenance\_page\_rule\_priority) | Priority of the temporary maintenance page rule. Must be unused by anything else and lower (evaluated earlier) than the listener rules that forward to Fleet. | `number` | `50` | no |
| <a name="input_max_capacity"></a> [max\_capacity](#input\_max\_capacity) | n/a | `number` | n/a | yes |
| <a name="input_min_capacity"></a> [min\_capacity](#input\_min\_capacity) | n/a | `number` | n/a | yes |
| <a name="input_scale_down_timeout_seconds"></a> [scale\_down\_timeout\_seconds](#input\_scale\_down\_timeout\_seconds) | Maximum time in seconds to wait for a scaled-down ECS service's tasks to stop before migrations run. Default 900 (15 min), which covers the load balancer's default 300s deregistration delay. | `number` | `900` | no |
| <a name="input_security_groups"></a> [security\_groups](#input\_security\_groups) | n/a | `list(string)` | n/a | yes |
| <a name="input_subnets"></a> [subnets](#input\_subnets) | n/a | `list(string)` | n/a | yes |
| <a name="input_task_definition"></a> [task\_definition](#input\_task\_definition) | n/a | `string` | n/a | yes |
| <a name="input_task_definition_revision"></a> [task\_definition\_revision](#input\_task\_definition\_revision) | n/a | `number` | n/a | yes |
| <a name="input_timeout_seconds"></a> [timeout\_seconds](#input\_timeout\_seconds) | Maximum time in seconds to wait for the migration ECS task to complete. Default 600 (10 min). Increase to 1800+ for large production databases. | `number` | `600` | no |
| <a name="input_vuln_service"></a> [vuln\_service](#input\_vuln\_service) | n/a | `string` | `""` | no |

## Outputs

No outputs.
