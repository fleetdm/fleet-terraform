variable "cookie_max_age" {
  type    = string
  default = "1h"
}

variable "alb_target_group_arn" {
  type = string
}

variable "alb_access_logs" {
  type    = map(string)
  default = {}
}

# variable "public_alb_security_group_id" {
#   type = string
# }

variable "idp_metadata_url" {
  type = string
}

variable "customer_prefix" {
  type        = string
  description = "customer prefix to use to namespace all resources"
  default     = "fleet"
}

variable "ecs_cluster" {
  type = string
}

variable "ecs_execution_iam_role_arn" {
  type = string
}

variable "ecs_iam_role_arn" {
  type = string
}

variable "proxy_containers" {
  type    = number
  default = 1
}

variable "logging_options" {
  type = object({
    awslogs-group         = string
    awslogs-region        = string
    awslogs-stream-prefix = string
  })
}

variable "saml_auth_proxy_image" {
  type    = string
  default = "itzg/saml-auth-proxy:1.17.3@sha256:9316411a4e455b3eab44a3be0a5b01d20166f5b363c11226de2c3562ba35aecb"
}

variable "security_groups" {
  type     = list(string)
  nullable = false
}

variable "base_url" {
  type = string
}

variable "subnets" {
  type     = list(string)
  nullable = false
}

variable "vpc_id" {
  type     = string
  nullable = false
}

variable "log_retention_in_days" {
  type    = number
  default = 365
}
