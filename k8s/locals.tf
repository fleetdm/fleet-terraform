locals {
  namespace                    = var.namespace
  hostname                     = var.hostname
  replicas                     = var.replicas
  revision_history_limit       = var.revision_history_limit
  image_repository             = var.image_repository
  image_tag                    = var.image_tag
  image_pull_policy            = var.image_pull_policy
  image_pull_secrets           = var.image_pull_secrets
  pod_annotations              = var.pod_annotations
  service_annotations          = var.service_annotations
  service_account_annotations  = var.service_account_annotations
  resources                    = var.resources
  vuln_processing              = var.vuln_processing
  node_selector                = var.node_selector
  tolerations                  = var.tolerations
  ingress                      = var.ingress
  fleet                        = var.fleet
  osquery                      = var.osquery
  database                     = var.database
  database_read_replica        = var.database_read_replica
  cache                        = var.cache
  gke                          = var.gke
  environment_from_config_maps = var.environment_from_config_maps
  environment_from_secrets     = var.environment_from_secrets
  additional_cas_enabled       = local.fleet.additional_cas.enabled && (length(local.fleet.additional_cas.config_maps) > 0 || length(local.fleet.additional_cas.secrets) > 0)
  service_port                 = local.fleet.service_port != null ? local.fleet.service_port : local.fleet.listen_port
  read_replica_tls_enabled     = local.database_read_replica.enabled && try(local.database_read_replica.tls.enabled, false)
  # The primary and the read replica both read their TLS files from database.secret_name.
  mount_mysql_tls = local.database.tls.enabled || local.read_replica_tls_enabled

  # Empty values are skipped so they can't override a value from environment_from_secrets.
  environment_variables = [for env in var.environment_variables : env if try(env.value, null) != null && try(env.value, "") != ""]

  lambda_status_function = local.osquery.logging.lambda.status_function != "" ? local.osquery.logging.lambda.status_function : local.osquery.logging.lambda.status_stream
  lambda_result_function = local.osquery.logging.lambda.result_function != "" ? local.osquery.logging.lambda.result_function : local.osquery.logging.lambda.result_stream

  pod_affinity = {
    required  = var.affinity_rules.required_during_scheduling_ignored_during_execution
    preferred = var.affinity_rules.preferred_during_scheduling_ignored_during_execution
  }
  pod_anti_affinity = {
    required  = var.anti_affinity_rules.required_during_scheduling_ignored_during_execution
    preferred = var.anti_affinity_rules.preferred_during_scheduling_ignored_during_execution
  }
  pod_affinity_enabled      = length(local.pod_affinity.required) + length(local.pod_affinity.preferred) > 0
  pod_anti_affinity_enabled = length(local.pod_anti_affinity.required) + length(local.pod_anti_affinity.preferred) > 0
}
