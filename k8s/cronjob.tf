resource "kubernetes_cron_job_v1" "fleet_vuln_processing_cron_job" {
  count = local.vuln_processing.dedicated ? 1 : 0

  metadata {
    name      = "fleet-vulnprocessing"
    namespace = data.kubernetes_namespace.fleet.metadata[0].name
  }
  spec {
    schedule           = local.vuln_processing.schedule
    concurrency_policy = "Forbid"

    job_template {
      metadata {
        labels = {
          app = "fleet"
        }
      }

      spec {
        ttl_seconds_after_finished = local.vuln_processing.ttl_seconds_after_finished
        template {
          metadata {
            labels = {
              app = "fleet"
            }
            annotations = local.pod_annotations
          }
          spec {
            share_process_namespace = "true"
            restart_policy          = local.vuln_processing.restart_policy
            service_account_name    = resource.kubernetes_service_account.fleet-sa.metadata[0].name

            dynamic "init_container" {
              for_each = local.additional_cas_enabled ? [1] : []

              content {
                name              = "install-trusted-cas"
                image             = "${local.image_repository}:${local.image_tag}"
                image_pull_policy = local.image_pull_policy

                security_context {
                  run_as_user                = 0
                  run_as_non_root            = false
                  allow_privilege_escalation = false
                }

                command = ["sh", "-c", <<-EOT
                  set -e
                  apk add ca-certificates
                  echo "Installing trusted CA certificates..."
                  for dir in /custom-ca/*; do
                    if [ -d "$dir" ]; then
                      cp "$dir"/*.crt /usr/local/share/ca-certificates/
                    fi
                  done
                  update-ca-certificates
                EOT
                ]

                dynamic "volume_mount" {
                  for_each = local.fleet.additional_cas.config_maps

                  content {
                    name       = "ca-configmap-${volume_mount.value.name}"
                    mount_path = "/custom-ca/configmap-${volume_mount.value.name}"
                    read_only  = true
                  }
                }

                dynamic "volume_mount" {
                  for_each = local.fleet.additional_cas.secrets

                  content {
                    name       = "ca-secret-${volume_mount.value.name}"
                    mount_path = "/custom-ca/secret-${volume_mount.value.name}"
                    read_only  = true
                  }
                }

                volume_mount {
                  name       = "ca-certs"
                  mount_path = "/etc/ssl/certs"
                }
              }
            }

            container {
              name              = "fleet-vulnprocessing"
              image             = "${local.image_repository}:${local.image_tag}"
              image_pull_policy = local.image_pull_policy

              command = ["/bin/sh", "-c"]
              args = local.gke.cloud_sql.enable_proxy ? [
                "/usr/bin/fleet vuln_processing; sql_proxy_pid=$(pgrep cloud_sql_proxy) && kill -INT $sql_proxy_pid;"
                ] : [
                "/usr/bin/fleet vuln_processing;"
              ]

              dynamic "env" {
                for_each = [
                  { name = "FLEET_VULNERABILITIES_DATABASES_PATH", value = "/tmp/vuln" },
                  { name = "FLEET_LOGGING_DEBUG", value = local.fleet.logging.debug },
                  { name = "FLEET_LOGGING_JSON", value = local.fleet.logging.json },
                  { name = "FLEET_LOGGING_DISABLE_BANNER", value = local.fleet.logging.disable_banner }
                ]

                content {
                  name  = env.value.name
                  value = env.value.value
                }
              }

              dynamic "env" {
                for_each = local.fleet.license.secret_name != "" ? [
                  {
                    name = "FLEET_LICENSE_KEY",
                    value_from = {
                      secret_key_ref = {
                        name = local.fleet.license.secret_name
                        key  = local.fleet.license.license_key
                      }
                    }
                  }
                ] : []

                content {
                  name = env.value.name
                  value_from {
                    secret_key_ref {
                      name = env.value.value_from.secret_key_ref.name
                      key  = env.value.value_from.secret_key_ref.key
                    }
                  }
                }
              }

              dynamic "env" {
                for_each = [
                  { name = "FLEET_MYSQL_ADDRESS", value = local.database.address },
                  { name = "FLEET_MYSQL_DATABASE", value = local.database.database },
                  { name = "FLEET_MYSQL_USERNAME", value = local.database.username },
                  { name = "FLEET_MYSQL_MAX_OPEN_CONNS", value = local.database.max_open_conns },
                  { name = "FLEET_MYSQL_MAX_IDLE_CONNS", value = local.database.max_idle_conns },
                  { name = "FLEET_MYSQL_CONN_MAX_LIFETIME", value = local.database.conn_max_lifetime }
                ]

                content {
                  name  = env.value.name
                  value = env.value.value
                }
              }

              env {
                name = "FLEET_MYSQL_PASSWORD"

                value_from {
                  secret_key_ref {
                    name = local.database.secret_name
                    key  = local.database.password_key
                  }
                }
              }

              dynamic "env" {
                for_each = local.database.tls.enabled && local.database.tls.ca_cert_key != "" ? [
                  { name = "FLEET_MYSQL_TLS_CA", value = "/secrets/mysql/${local.database.tls.ca_cert_key}" }
                ] : []

                content {
                  name  = env.value.name
                  value = env.value.value
                }
              }

              dynamic "env" {
                for_each = local.database.tls.enabled && local.database.tls.cert_key != "" ? [
                  { name = "FLEET_MYSQL_TLS_CERT", value = "/secrets/mysql/${local.database.tls.cert_key}" }
                ] : []

                content {
                  name  = env.value.name
                  value = env.value.value
                }
              }

              dynamic "env" {
                for_each = local.database.tls.enabled && local.database.tls.key_key != "" ? [
                  { name = "FLEET_MYSQL_TLS_KEY", value = "/secrets/mysql/${local.database.tls.key_key}" }
                ] : []

                content {
                  name  = env.value.name
                  value = env.value.value
                }
              }

              dynamic "env" {
                for_each = local.database.tls.enabled ? [
                  { name = "FLEET_MYSQL_TLS_CONFIG", value = local.database.tls.config },
                  { name = "FLEET_MYSQL_TLS_SERVER_NAME", value = local.database.tls.server_name }
                ] : []

                content {
                  name  = env.value.name
                  value = env.value.value
                }
              }

              dynamic "env" {
                for_each = local.database_read_replica.enabled ? [
                  { name = "FLEET_MYSQL_READ_REPLICA_ADDRESS", value = local.database_read_replica.address },
                  { name = "FLEET_MYSQL_READ_REPLICA_DATABASE", value = local.database_read_replica.database },
                  { name = "FLEET_MYSQL_READ_REPLICA_USERNAME", value = local.database_read_replica.username },
                  { name = "FLEET_MYSQL_READ_REPLICA_PASSWORD_PATH", value = local.database_read_replica.password_path },
                  { name = "FLEET_MYSQL_READ_REPLICA_MAX_OPEN_CONNS", value = local.database_read_replica.max_open_conns },
                  { name = "FLEET_MYSQL_READ_REPLICA_MAX_IDLE_CONNS", value = local.database_read_replica.max_idle_conns },
                  { name = "FLEET_MYSQL_READ_REPLICA_CONN_MAX_LIFETIME", value = local.database_read_replica.conn_max_lifetime }
                ] : []

                content {
                  name  = env.value.name
                  value = env.value.value
                }
              }

              dynamic "env" {
                for_each = local.database_read_replica.enabled && local.database_read_replica.password_path == "" ? [
                  {
                    name = "FLEET_MYSQL_READ_REPLICA_PASSWORD",
                    value_from = {
                      secret_key_ref = {
                        name = local.database_read_replica.secret_name
                        key  = local.database_read_replica.password_key
                      }
                    }
                  }
                ] : []

                content {
                  name = env.value.name
                  value_from {
                    secret_key_ref {
                      name = env.value.value_from.secret_key_ref.name
                      key  = env.value.value_from.secret_key_ref.key
                    }
                  }
                }
              }

              dynamic "env" {
                for_each = local.read_replica_tls_enabled && try(local.database_read_replica.tls.ca_cert_key, "") != "" ? [
                  { name = "FLEET_MYSQL_READ_REPLICA_TLS_CA", value = "/secrets/mysql/${local.database_read_replica.tls.ca_cert_key}" }
                ] : []

                content {
                  name  = env.value.name
                  value = env.value.value
                }
              }

              dynamic "env" {
                for_each = local.read_replica_tls_enabled && try(local.database_read_replica.tls.cert_key, "") != "" ? [
                  { name = "FLEET_MYSQL_READ_REPLICA_TLS_CERT", value = "/secrets/mysql/${local.database_read_replica.tls.cert_key}" }
                ] : []

                content {
                  name  = env.value.name
                  value = env.value.value
                }
              }

              dynamic "env" {
                for_each = local.read_replica_tls_enabled && try(local.database_read_replica.tls.key_key, "") != "" ? [
                  { name = "FLEET_MYSQL_READ_REPLICA_TLS_KEY", value = "/secrets/mysql/${local.database_read_replica.tls.key_key}" }
                ] : []

                content {
                  name  = env.value.name
                  value = env.value.value
                }
              }

              dynamic "env" {
                for_each = local.read_replica_tls_enabled ? [
                  { name = "FLEET_MYSQL_READ_REPLICA_TLS_CONFIG", value = local.database_read_replica.tls.config },
                  { name = "FLEET_MYSQL_READ_REPLICA_TLS_SERVER_NAME", value = local.database_read_replica.tls.server_name }
                ] : []

                content {
                  name  = env.value.name
                  value = env.value.value
                }
              }

              dynamic "env" {
                for_each = [
                  { name = "FLEET_REDIS_ADDRESS", value = local.cache.address },
                  { name = "FLEET_REDIS_DATABASE", value = local.cache.database }
                ]

                content {
                  name  = env.value.name
                  value = env.value.value
                }
              }

              dynamic "env" {
                for_each = local.cache.use_password ? [
                  {
                    name = "FLEET_REDIS_PASSWORD",
                    value_from = {
                      secret_key_ref = {
                        name = local.cache.secret_name
                        key  = local.cache.password_key
                      }
                    }
                  }
                ] : []

                content {
                  name = env.value.name
                  value_from {
                    secret_key_ref {
                      name = env.value.value_from.secret_key_ref.name
                      key  = env.value.value_from.secret_key_ref.key
                    }
                  }
                }
              }

              dynamic "env" {
                for_each = local.environment_variables

                content {
                  name  = env.value.name
                  value = env.value.value
                }
              }

              dynamic "env_from" {
                for_each = local.environment_from_config_maps

                content {
                  config_map_ref {
                    name = env_from.value.name
                  }
                }
              }

              dynamic "env_from" {
                for_each = local.environment_from_secrets

                content {
                  secret_ref {
                    name = env_from.value.name
                  }
                }
              }

              security_context {
                run_as_user                = local.fleet.security_context.run_as_user
                run_as_group               = local.fleet.security_context.run_as_group
                run_as_non_root            = local.fleet.security_context.run_as_non_root
                read_only_root_filesystem  = "true"
                privileged                 = "false"
                allow_privilege_escalation = "false"

                dynamic "capabilities" {
                  for_each = local.gke.cloud_sql.enable_proxy ? [
                    { name = "add", values = ["SYS_PTRACE"] }
                    ] : [
                    { name = "drop", values = ["ALL"] }
                  ]

                  content {
                    add  = capabilities.value.name == "add" ? capabilities.value.values : []
                    drop = capabilities.value.name == "drop" ? capabilities.value.values : []
                  }
                }
              }

              resources {
                limits = {
                  cpu    = local.vuln_processing.resources.limits.cpu
                  memory = local.vuln_processing.resources.limits.memory
                }
                requests = {
                  cpu    = local.vuln_processing.resources.requests.cpu
                  memory = local.vuln_processing.resources.requests.memory
                }
              }

              volume_mount {
                name       = "tmp"
                mount_path = "/tmp"
              }

              dynamic "volume_mount" {
                for_each = local.mount_mysql_tls ? [
                  { name = "mysql-tls", read_only = true, mount_path = "/secrets/mysql" }
                ] : []

                content {
                  name       = volume_mount.value.name
                  read_only  = volume_mount.value.read_only
                  mount_path = volume_mount.value.mount_path
                }
              }

              dynamic "volume_mount" {
                for_each = local.additional_cas_enabled ? [
                  { name = "ca-certs", mount_path = "/etc/ssl/certs" }
                ] : []

                content {
                  name       = volume_mount.value.name
                  mount_path = volume_mount.value.mount_path
                }
              }
            }

            dynamic "container" {
              for_each = local.gke.cloud_sql.enable_proxy ? [
                {
                  name    = "cloudql-proxy",
                  image   = "${local.gke.cloud_sql.image_repository}:${local.gke.cloud_sql.image_tag}",
                  command = ["/cloud_sql_proxy", "-verbose=${local.gke.cloud_sql.verbose}", "-instances=${local.gke.cloud_sql.instance_name}=tcp:3306"]
                  resources = {
                    limits = {
                      cpu    = "0.5",
                      memory = "150Mi"
                    },
                    requests = {
                      cpu    = "0.1",
                      memory = "50Mi"
                    }
                  }
                  security_context = {
                    allow_privilege_escalation = false,
                    capabilities = {
                      drop = ["ALL"]
                    },
                    privileged                = false,
                    read_only_root_filesystem = true,
                    run_as_user               = local.fleet.security_context.run_as_user,
                    run_as_group              = local.fleet.security_context.run_as_group,
                    run_as_non_root           = local.fleet.security_context.run_as_non_root
                  }
                }
              ] : []

              content {
                name    = container.value.name
                image   = container.value.image
                command = container.value.command
                resources {
                  limits = {
                    cpu    = container.value.resources.limits.cpu
                    memory = container.value.resources.limits.memory
                  }
                  requests = {
                    cpu    = container.value.resources.requests.cpu
                    memory = container.value.resources.requests.memory
                  }
                }
                security_context {
                  allow_privilege_escalation = container.value.security_context.allow_privilege_escalation
                  capabilities {
                    drop = container.value.security_context.capabilities.drop
                  }
                  privileged                = container.value.security_context.privileged
                  read_only_root_filesystem = container.value.security_context.read_only_root_filesystem
                  run_as_user               = container.value.security_context.run_as_user
                  run_as_group              = container.value.security_context.run_as_group
                  run_as_non_root           = container.value.security_context.run_as_non_root
                }
              }
            }

            volume {
              name = "tmp"
              empty_dir {}
            }

            dynamic "volume" {
              for_each = local.mount_mysql_tls ? [
                {
                  name        = "mysql-tls",
                  secret_name = local.database.secret_name
                }
              ] : []

              content {
                name = volume.value.name
                secret {
                  secret_name = volume.value.secret_name
                }
              }
            }

            dynamic "volume" {
              for_each = local.additional_cas_enabled ? local.fleet.additional_cas.config_maps : []

              content {
                name = "ca-configmap-${volume.value.name}"
                config_map {
                  name = volume.value.name
                }
              }
            }

            dynamic "volume" {
              for_each = local.additional_cas_enabled ? local.fleet.additional_cas.secrets : []

              content {
                name = "ca-secret-${volume.value.name}"
                secret {
                  secret_name = volume.value.name
                }
              }
            }

            dynamic "volume" {
              for_each = local.additional_cas_enabled ? [{ name = "ca-certs" }] : []

              content {
                name = volume.value.name
                empty_dir {}
              }
            }

            dynamic "affinity" {
              for_each = local.pod_affinity_enabled || local.pod_anti_affinity_enabled ? [1] : []

              content {
                dynamic "pod_affinity" {
                  for_each = local.pod_affinity_enabled ? [local.pod_affinity] : []

                  content {
                    dynamic "required_during_scheduling_ignored_during_execution" {
                      for_each = pod_affinity.value.required
                      iterator = rule

                      content {
                        label_selector {
                          match_labels = try(rule.value.label_selector.match_labels, null)

                          dynamic "match_expressions" {
                            for_each = try(rule.value.label_selector.match_expressions, [])
                            iterator = expression

                            content {
                              key      = expression.value.key
                              operator = expression.value.operator
                              values   = try(expression.value.values, null)
                            }
                          }
                        }
                        topology_key = rule.value.topology_key
                      }
                    }

                    dynamic "preferred_during_scheduling_ignored_during_execution" {
                      for_each = pod_affinity.value.preferred
                      iterator = rule

                      content {
                        weight = rule.value.weight

                        pod_affinity_term {
                          label_selector {
                            match_labels = try(rule.value.label_selector.match_labels, null)

                            dynamic "match_expressions" {
                              for_each = try(rule.value.label_selector.match_expressions, [])
                              iterator = expression

                              content {
                                key      = expression.value.key
                                operator = expression.value.operator
                                values   = try(expression.value.values, null)
                              }
                            }
                          }
                          topology_key = rule.value.topology_key
                        }
                      }
                    }
                  }
                }

                dynamic "pod_anti_affinity" {
                  for_each = local.pod_anti_affinity_enabled ? [local.pod_anti_affinity] : []

                  content {
                    dynamic "required_during_scheduling_ignored_during_execution" {
                      for_each = pod_anti_affinity.value.required
                      iterator = rule

                      content {
                        label_selector {
                          match_labels = try(rule.value.label_selector.match_labels, null)

                          dynamic "match_expressions" {
                            for_each = try(rule.value.label_selector.match_expressions, [])
                            iterator = expression

                            content {
                              key      = expression.value.key
                              operator = expression.value.operator
                              values   = try(expression.value.values, null)
                            }
                          }
                        }
                        topology_key = rule.value.topology_key
                      }
                    }

                    dynamic "preferred_during_scheduling_ignored_during_execution" {
                      for_each = pod_anti_affinity.value.preferred
                      iterator = rule

                      content {
                        weight = rule.value.weight

                        pod_affinity_term {
                          label_selector {
                            match_labels = try(rule.value.label_selector.match_labels, null)

                            dynamic "match_expressions" {
                              for_each = try(rule.value.label_selector.match_expressions, [])
                              iterator = expression

                              content {
                                key      = expression.value.key
                                operator = expression.value.operator
                                values   = try(expression.value.values, null)
                              }
                            }
                          }
                          topology_key = rule.value.topology_key
                        }
                      }
                    }
                  }
                }
              }
            }

            dynamic "toleration" {
              for_each = local.tolerations

              content {
                key      = toleration.value.key
                operator = toleration.value.operator
                value    = toleration.value.value
                effect   = toleration.value.effect
              }
            }

            node_selector = local.node_selector

            dynamic "image_pull_secrets" {
              for_each = var.image_pull_secrets

              content {
                name = image_pull_secrets.value["name"]
              }
            }
          }
        }
      }
    }
  }
  depends_on = [
    resource.kubernetes_job.migration,
    resource.kubernetes_service_account.fleet-sa
  ]
}