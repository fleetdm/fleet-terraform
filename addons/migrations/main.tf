data "aws_region" "current" {}

locals {
  maintenance_page_html = trimspace(file("${path.module}/maintenance.html"))
  maintenance_page_conditions = length(var.maintenance_page_host_headers) > 0 ? jsonencode([
    { Field = "host-header", HostHeaderConfig = { Values = var.maintenance_page_host_headers } }
    ]) : jsonencode([
    { Field = "path-pattern", PathPatternConfig = { Values = ["/*"] } }
  ])
}

resource "null_resource" "main" {
  triggers = {
    task_definition_revision = var.task_definition_revision
  }

  lifecycle {
    precondition {
      # Hard limit on the body of an ALB fixed-response action.
      condition     = length(local.maintenance_page_html) <= 1024
      error_message = "maintenance.html must be 1024 characters or fewer."
    }
  }

  provisioner "local-exec" {
    command = "/bin/bash ${path.module}/migrate.sh REGION=${data.aws_region.current.region} VULN_SERVICE=${var.vuln_service} ECS_CLUSTER=${var.ecs_cluster} TASK_DEFINITION=${var.task_definition} TASK_DEFINITION_REVISION=${var.task_definition_revision} SUBNETS=${jsonencode(var.subnets)} SECURITY_GROUPS=${jsonencode(var.security_groups)} ECS_SERVICE=${var.ecs_service} MIN_CAPACITY=${var.min_capacity} MAX_CAPACITY=${var.max_capacity} DESIRED_COUNT=${var.desired_count} ASSUME_ROLE_ARN=${var.assume_role_arn} ASSUME_ROLE_SESSION_NAME=${var.assume_role_session_name} TIMEOUT_SECONDS=${var.timeout_seconds} SCALE_DOWN_TIMEOUT_SECONDS=${var.scale_down_timeout_seconds}"

    # Passed through the environment because the JSON and HTML contain spaces and quotes
    # that would not survive the KEY=VALUE arguments above.
    environment = {
      MAINTENANCE_LISTENER_ARN  = var.maintenance_page_listener_arn
      MAINTENANCE_RULE_PRIORITY = var.maintenance_page_rule_priority
      MAINTENANCE_CONDITIONS    = local.maintenance_page_conditions
      MAINTENANCE_ACTIONS = jsonencode([{
        Type = "fixed-response"
        FixedResponseConfig = {
          StatusCode  = "503"
          ContentType = "text/html"
          MessageBody = local.maintenance_page_html
        }
      }])
    }
  }
}
