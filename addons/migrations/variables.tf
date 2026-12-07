variable "ecs_cluster" {
  type     = string
  nullable = false
}

variable "ecs_service" {
  type     = string
  nullable = false
}

variable "min_capacity" {
  type     = number
  nullable = false
}

variable "max_capacity" {
  type     = number
  nullable = false
}

variable "desired_count" {
  type     = number
  nullable = false
}

variable "task_definition" {
  type     = string
  nullable = false
}

variable "task_definition_revision" {
  type     = number
  nullable = false
}

variable "subnets" {
  type     = list(string)
  nullable = false
}

variable "security_groups" {
  type     = list(string)
  nullable = false
}

variable "vuln_service" {
  default = ""
}
variable "assume_role_arn" {
  description = "ARN of the IAM role to assume for ECS permissions"
  type        = string
  default     = ""
}

variable "assume_role_session_name" {
  description = "Session name to use when assuming the IAM role"
  type        = string
  default     = ""
}

variable "timeout_seconds" {
  description = "Maximum time in seconds to wait for the migration ECS task to complete. Default 600 (10 min). Increase to 1800+ for large production databases."
  type        = number
  default     = 600
}

variable "scale_down_timeout_seconds" {
  description = "Maximum time in seconds to wait for a scaled-down ECS service's tasks to stop before migrations run. Default 900 (15 min), which covers the load balancer's default 300s deregistration delay."
  type        = number
  default     = 900
}

variable "maintenance_page_listener_arn" {
  description = "ARN of the load balancer's HTTPS listener. When set, a temporary rule on this listener answers requests with a \"Fleet is updating\" page (HTTP 503) while the service is scaled down for migrations, instead of the load balancer's default 502/503 pages. Leave unset, null, or empty to disable."
  type        = string
  default     = ""
}

variable "maintenance_page_host_headers" {
  description = "Host headers the maintenance page rule matches, e.g. [\"fleet.example.com\"]. Leave empty to match every request on the listener."
  type        = list(string)
  default     = []
}

variable "maintenance_page_rule_priority" {
  description = "Priority of the temporary maintenance page rule. Must be unused by anything else and lower (evaluated earlier) than the listener rules that forward to Fleet."
  type        = number
  default     = 50
}

variable "maintenance_page_html" {
  description = "HTML body of the maintenance page. Leave null to use the bundled maintenance.html. Limited to 1024 characters."
  type        = string
  default     = null
}
