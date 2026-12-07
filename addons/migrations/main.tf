data "aws_region" "current" {}

locals {
  # null and "" both disable the maintenance page.
  maintenance_page_listener_arn = var.maintenance_page_listener_arn == null ? "" : var.maintenance_page_listener_arn

  maintenance_page_html = var.maintenance_page_html != null ? var.maintenance_page_html : trimspace(file("${path.module}/maintenance.html"))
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
      condition     = local.maintenance_page_listener_arn == "" || length(local.maintenance_page_html) <= 1024
      error_message = "The maintenance page HTML must be 1024 characters or fewer."
    }
  }

  provisioner "local-exec" {
    command = "/bin/bash ${path.module}/migrate.sh REGION=${data.aws_region.current.region} VULN_SERVICE=${var.vuln_service} ECS_CLUSTER=${var.ecs_cluster} TASK_DEFINITION=${var.task_definition} TASK_DEFINITION_REVISION=${var.task_definition_revision} SUBNETS=${jsonencode(var.subnets)} SECURITY_GROUPS=${jsonencode(var.security_groups)} ECS_SERVICE=${var.ecs_service} MIN_CAPACITY=${var.min_capacity} MAX_CAPACITY=${var.max_capacity} DESIRED_COUNT=${var.desired_count} ASSUME_ROLE_ARN=${var.assume_role_arn} ASSUME_ROLE_SESSION_NAME=${var.assume_role_session_name} TIMEOUT_SECONDS=${var.timeout_seconds} SCALE_DOWN_TIMEOUT_SECONDS=${var.scale_down_timeout_seconds}"

    # Passed through the environment because the JSON and HTML contain spaces and quotes
    # that would not survive the KEY=VALUE arguments above.
    environment = {
      MAINTENANCE_LISTENER_ARN  = local.maintenance_page_listener_arn
      MAINTENANCE_RULE_PRIORITY = var.maintenance_page_rule_priority
      MAINTENANCE_CONDITIONS    = local.maintenance_page_conditions
      # The page HTML is not passed when the maintenance page is disabled.
      MAINTENANCE_ACTIONS = local.maintenance_page_listener_arn == "" ? "" : jsonencode([{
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

# Removes the maintenance page rule after each migration run.  Kept apart from null_resource.main
# so a failed removal fails the apply without marking the migrations to run again: the next
# apply re-runs only this.  Always created, because count cannot depend on a listener ARN that
# is unknown until apply; it does nothing when the maintenance page is disabled.
resource "null_resource" "maintenance_page_cleanup" {
  triggers = {
    migration_run = null_resource.main.id
  }

  provisioner "local-exec" {
    command = local.maintenance_page_listener_arn == "" ? ":" : "/bin/bash ${path.module}/remove-maintenance-page.sh '${local.maintenance_page_listener_arn}' '${var.ecs_cluster}' '${var.ecs_service}' '${var.maintenance_page_rule_priority}'"

    environment = {
      ASSUME_ROLE_ARN          = var.assume_role_arn
      ASSUME_ROLE_SESSION_NAME = var.assume_role_session_name
    }
  }
}
