resource "kubernetes_deployment" "fleet" {
  /* 
        if local.jobmigration = true
        don't run this block
        if local.jobmigration = false
        run this block 
    */
  metadata {
    name      = "fleet"
    namespace = data.kubernetes_namespace.fleet.metadata[0].name
    labels = {
      app = "fleet"
    }
  }

  spec {
    replicas               = local.replicas
    revision_history_limit = local.revision_history_limit

    selector {
      match_labels = {
        app       = "fleet"
        component = "fleet-server"
      }
    }

    strategy {
      type = "RollingUpdate"
      rolling_update {
        max_unavailable = "25%"
        max_surge       = "25%"
      }
    }

    template {
      metadata {
        labels = {
          app       = "fleet"
          component = "fleet-server"
        }
        annotations = local.pod_annotations
      }

      spec {
        service_account_name = resource.kubernetes_service_account.fleet-sa.metadata[0].name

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
          name              = "fleet"
          image             = "${local.image_repository}:${local.image_tag}"
          image_pull_policy = local.image_pull_policy

          command = ["/usr/bin/fleet"]
          args    = ["serve"]

          dynamic "env" {
            for_each = [
              { name = "FLEET_VULNERABILITIES_DATABASES_PATH", value = "/tmp/vuln" },
              { name = "FLEET_SERVER_ADDRESS", value = "0.0.0.0:${local.fleet.listen_port}" },
              { name = "FLEET_AUTH_BCRYPT_COST", value = local.fleet.auth.b_crypto_cost },
              { name = "FLEET_AUTH_SALT_KEY_SIZE", value = local.fleet.auth.salt_key_size },
              { name = "FLEET_APP_TOKEN_KEY_SIZE", value = local.fleet.app.token_key_size },
              { name = "FLEET_APP_TOKEN_VALIDITY_PERIOD", value = local.fleet.app.invite_token_validity_period },
              { name = "FLEET_SESSION_KEY_SIZE", value = local.fleet.session.key_size },
              { name = "FLEET_SESSION_DURATION", value = local.fleet.session.duration },
              { name = "FLEET_LOGGING_DEBUG", value = local.fleet.logging.debug },
              { name = "FLEET_LOGGING_JSON", value = local.fleet.logging.json },
              { name = "FLEET_LOGGING_DISABLE_BANNER", value = local.fleet.logging.disable_banner },
              { name = "FLEET_SERVER_TLS", value = local.fleet.tls.enabled }
            ]

            content {
              name  = env.value.name
              value = env.value.value
            }
          }

          dynamic "env" {
            for_each = local.fleet.tls.enabled ? [
              { name = "FLEET_SERVER_TLS_COMPATIBILITY", value = local.fleet.tls.compatibility },
              { name = "FLEET_SERVER_CERT", value = "/secrets/tls/${local.fleet.tls.cert_secret_key}" },
              { name = "FLEET_SERVER_KEY", value = "/secrets/tls/${local.fleet.tls.key_secret_key}" }
            ] : []

            content {
              name  = env.value.name
              value = env.value.value
            }
          }

          dynamic "env" {
            for_each = local.fleet.mdm.windows.wstep_identity_cert_key != "" ? [
              { name = "FLEET_MDM_WINDOWS_WSTEP_IDENTITY_CERT_BYTES", key = local.fleet.mdm.windows.wstep_identity_cert_key },
              { name = "FLEET_MDM_WINDOWS_WSTEP_IDENTITY_KEY_BYTES", key = local.fleet.mdm.windows.wstep_identity_key_key }
            ] : []

            content {
              name = env.value.name
              value_from {
                secret_key_ref {
                  name = local.fleet.secret_name
                  key  = env.value.key
                }
              }
            }
          }

          dynamic "env" {
            for_each = local.fleet.software_installers.s3.bucket_name != "" ? [
              { name = "FLEET_S3_SOFTWARE_INSTALLERS_BUCKET", value = local.fleet.software_installers.s3.bucket_name },
              { name = "FLEET_S3_SOFTWARE_INSTALLERS_PREFIX", value = local.fleet.software_installers.s3.prefix },
              { name = "FLEET_S3_SOFTWARE_INSTALLERS_ENDPOINT_URL", value = local.fleet.software_installers.s3.endpoint_url },
              { name = "FLEET_S3_SOFTWARE_INSTALLERS_FORCE_S3_PATH_STYLE", value = local.fleet.software_installers.s3.force_s3_path_style },
              { name = "FLEET_S3_SOFTWARE_INSTALLERS_GCS_IAM_AUTH", value = local.fleet.software_installers.s3.gcs_iam_auth },
              { name = "FLEET_S3_SOFTWARE_INSTALLERS_REGION", value = local.fleet.software_installers.s3.region }
            ] : []

            content {
              name  = env.value.name
              value = env.value.value
            }
          }

          dynamic "env" {
            for_each = local.fleet.software_installers.s3.access_key_id != "" ? [
              { name = "FLEET_S3_SOFTWARE_INSTALLERS_ACCESS_KEY_ID", value = local.fleet.software_installers.s3.access_key_id }
            ] : []

            content {
              name  = env.value.name
              value = env.value.value
            }
          }

          dynamic "env" {
            for_each = local.fleet.software_installers.s3.access_key_id != "" ? [
              {
                name = "FLEET_S3_SOFTWARE_INSTALLERS_SECRET_ACCESS_KEY",
                value_from = {
                  secret_key_ref = {
                    name = local.fleet.secret_name
                    key  = local.fleet.software_installers.s3.secret_key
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
            for_each = local.fleet.software_installers.s3.access_key_id == "" ? [
              { name = "FLEET_S3_SOFTWARE_INSTALLERS_STS_ASSUME_ROLE_ARN", value = local.fleet.software_installers.s3.sts_assume_role_arn }
            ] : []

            content {
              name  = env.value.name
              value = env.value.value
            }
          }

          dynamic "env" {
            for_each = local.fleet.carving.s3.bucket_name != "" ? [
              { name = "FLEET_S3_BUCKET", value = local.fleet.carving.s3.bucket_name },
              { name = "FLEET_S3_PREFIX", value = local.fleet.carving.s3.prefix },
              { name = "FLEET_S3_ENDPOINT_URL", value = local.fleet.carving.s3.endpoint_url },
              { name = "FLEET_S3_FORCE_S3_PATH_STYLE", value = local.fleet.carving.s3.force_s3_path_style },
              { name = "FLEET_S3_CARVES_GCS_IAM_AUTH", value = local.fleet.carving.s3.gcs_iam_auth },
              { name = "FLEET_S3_CARVES_REGION", value = local.fleet.carving.s3.region }
            ] : []

            content {
              name  = env.value.name
              value = env.value.value
            }
          }

          dynamic "env" {
            for_each = local.fleet.carving.s3.access_key_id != "" ? [
              { name = "FLEET_S3_ACCESS_KEY_ID", value = local.fleet.carving.s3.access_key_id }
            ] : []

            content {
              name  = env.value.name
              value = env.value.value
            }
          }

          dynamic "env" {
            for_each = local.fleet.carving.s3.access_key_id != "" ? [
              {
                name = "FLEET_S3_SECRET_ACCESS_KEY",
                value_from = {
                  secret_key_ref = {
                    name = local.fleet.secret_name
                    key  = local.fleet.carving.s3.secret_key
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
            for_each = local.fleet.carving.s3.access_key_id == "" ? [
              { name = "FLEET_S3_STS_ASSUME_ROLE_ARN", value = local.fleet.carving.s3.sts_assume_role_arn }
            ] : []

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
            for_each = [
              { name = "FLEET_OSQUERY_NODE_KEY_SIZE", value = local.osquery.node_key_size },
              { name = "FLEET_OSQUERY_LABEL_UPDATE_INTERVAL", value = local.osquery.label_update_interval },
              { name = "FLEET_OSQUERY_DETAIL_UPDATE_INTERVAL", value = local.osquery.detail_update_interval },
              { name = "FLEET_OSQUERY_STATUS_LOG_PLUGIN", value = local.osquery.logging.status_plugin },
              { name = "FLEET_OSQUERY_RESULT_LOG_PLUGIN", value = local.osquery.logging.result_plugin }
            ]

            content {
              name  = env.value.name
              value = env.value.value
            }
          }

          dynamic "env" {
            for_each = local.osquery.logging.status_plugin == "filesystem" ? [
              { name = "FLEET_FILESYSTEM_STATUS_LOG_FILE", value = "/logs/${local.osquery.logging.filesystem.status_log_file}" }
            ] : []

            content {
              name  = env.value.name
              value = env.value.value
            }
          }

          dynamic "env" {
            for_each = local.osquery.logging.result_plugin == "filesystem" ? [
              { name = "FLEET_FILESYSTEM_RESULT_LOG_FILE", value = "/logs/${local.osquery.logging.filesystem.result_log_file}" }
            ] : []

            content {
              name  = env.value.name
              value = env.value.value
            }
          }

          dynamic "env" {
            for_each = local.osquery.logging.status_plugin == "filesystem" || local.osquery.logging.result_plugin == "filesystem" ? [
              { name = "FLEET_FILESYSTEM_ENABLE_LOG_ROTATION", value = local.osquery.logging.filesystem.enable_rotation },
              { name = "FLEET_FILESYSTEM_ENABLE_LOG_COMPRESSION", value = local.osquery.logging.filesystem.enable_compression }
            ] : []

            content {
              name  = env.value.name
              value = env.value.value
            }
          }

          dynamic "env" {
            for_each = local.osquery.logging.status_plugin == "firehose" || local.osquery.logging.result_plugin == "firehose" ? [
              { name = "FLEET_FIREHOSE_REGION", value = local.osquery.logging.firehose.region }
            ] : []

            content {
              name  = env.value.name
              value = env.value.value
            }
          }

          dynamic "env" {
            for_each = local.osquery.logging.status_plugin == "firehose" ? [
              { name = "FLEET_FIREHOSE_STATUS_STREAM", value = local.osquery.logging.firehose.status_stream }
            ] : []

            content {
              name  = env.value.name
              value = env.value.value
            }
          }

          dynamic "env" {
            for_each = local.osquery.logging.result_plugin == "firehose" ? [
              { name = "FLEET_FIREHOSE_RESULT_STREAM", value = local.osquery.logging.firehose.result_stream }
            ] : []

            content {
              name  = env.value.name
              value = env.value.value
            }
          }

          dynamic "env" {
            for_each = local.osquery.logging.firehose.access_key_id != "" ? [
              { name = "FLEET_FIREHOSE_ACCESS_KEY_ID", value = local.osquery.logging.firehose.access_key_id }
            ] : []

            content {
              name  = env.value.name
              value = env.value.value
            }
          }

          dynamic "env" {
            for_each = local.osquery.logging.firehose.access_key_id != "" ? [
              {
                name = "FLEET_FIREHOSE_SECRET_ACCESS_KEY",
                value_from = {
                  secret_key_ref = {
                    name = local.osquery.secret_name
                    key  = local.osquery.logging.firehose.secret_key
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
            for_each = local.osquery.logging.firehose.access_key_id == "" ? [
              { name = "FLEET_FIREHOSE_STS_ASSUME_ROLE_ARN", value = local.osquery.logging.firehose.sts_assume_role_arn }
            ] : []

            content {
              name  = env.value.name
              value = env.value.value
            }
          }

          dynamic "env" {
            for_each = local.osquery.logging.status_plugin == "kinesis" || local.osquery.logging.result_plugin == "kinesis" ? [
              { name = "FLEET_KINESIS_REGION", value = local.osquery.logging.kinesis.region }
            ] : []

            content {
              name  = env.value.name
              value = env.value.value
            }
          }

          dynamic "env" {
            for_each = local.osquery.logging.status_plugin == "kinesis" ? [
              { name = "FLEET_KINESIS_STATUS_STREAM", value = local.osquery.logging.kinesis.status_stream }
            ] : []

            content {
              name  = env.value.name
              value = env.value.value
            }
          }

          dynamic "env" {
            for_each = local.osquery.logging.result_plugin == "kinesis" ? [
              { name = "FLEET_KINESIS_RESULT_STREAM", value = local.osquery.logging.kinesis.result_stream }
            ] : []

            content {
              name  = env.value.name
              value = env.value.value
            }
          }

          dynamic "env" {
            for_each = local.osquery.logging.kinesis.access_key_id != "" ? [
              { name = "FLEET_KINESIS_ACCESS_KEY_ID", value = local.osquery.logging.kinesis.access_key_id }
            ] : []

            content {
              name  = env.value.name
              value = env.value.value
            }
          }

          dynamic "env" {
            for_each = local.osquery.logging.kinesis.access_key_id != "" ? [
              {
                name = "FLEET_KINESIS_SECRET_ACCESS_KEY",
                value_from = {
                  secret_key_ref = {
                    name = local.osquery.secret_name
                    key  = local.osquery.logging.kinesis.secret_key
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
            for_each = local.osquery.logging.kinesis.access_key_id == "" ? [
              { name = "FLEET_KINESIS_STS_ASSUME_ROLE_ARN", value = local.osquery.logging.kinesis.sts_assume_role_arn }
            ] : []

            content {
              name  = env.value.name
              value = env.value.value
            }
          }

          dynamic "env" {
            for_each = local.osquery.logging.status_plugin == "lambda" || local.osquery.logging.result_plugin == "lambda" ? [
              { name = "FLEET_LAMBDA_REGION", value = local.osquery.logging.lambda.region }
            ] : []

            content {
              name  = env.value.name
              value = env.value.value
            }
          }

          dynamic "env" {
            for_each = local.osquery.logging.status_plugin == "lambda" ? [
              { name = "FLEET_LAMBDA_STATUS_FUNCTION", value = local.lambda_status_function }
            ] : []

            content {
              name  = env.value.name
              value = env.value.value
            }
          }

          dynamic "env" {
            for_each = local.osquery.logging.result_plugin == "lambda" ? [
              { name = "FLEET_LAMBDA_RESULT_FUNCTION", value = local.lambda_result_function }
            ] : []

            content {
              name  = env.value.name
              value = env.value.value
            }
          }

          dynamic "env" {
            for_each = local.osquery.logging.lambda.access_key_id != "" ? [
              { name = "FLEET_LAMBDA_ACCESS_KEY_ID", value = local.osquery.logging.lambda.access_key_id }
            ] : []

            content {
              name  = env.value.name
              value = env.value.value
            }
          }

          dynamic "env" {
            for_each = local.osquery.logging.lambda.access_key_id != "" ? [
              {
                name = "FLEET_LAMBDA_SECRET_ACCESS_KEY",
                value_from = {
                  secret_key_ref = {
                    name = local.osquery.secret_name
                    key  = local.osquery.logging.lambda.secret_key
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
            for_each = local.osquery.logging.lambda.access_key_id == "" ? [
              { name = "FLEET_LAMBDA_STS_ASSUME_ROLE_ARN", value = local.osquery.logging.lambda.sts_assume_role_arn }
            ] : []

            content {
              name  = env.value.name
              value = env.value.value
            }
          }

          dynamic "env" {
            for_each = local.osquery.logging.status_plugin == "pubsub" || local.osquery.logging.result_plugin == "pubsub" ? [
              { name = "FLEET_PUBSUB_PROJECT", value = local.osquery.logging.pubsub.project }
            ] : []

            content {
              name  = env.value.name
              value = env.value.value
            }
          }

          dynamic "env" {
            for_each = local.osquery.logging.status_plugin == "pubsub" ? [
              { name = "FLEET_PUBSUB_STATUS_TOPIC", value = local.osquery.logging.pubsub.status_topic }
            ] : []

            content {
              name  = env.value.name
              value = env.value.value
            }
          }

          dynamic "env" {
            for_each = local.osquery.logging.result_plugin == "pubsub" ? [
              { name = "FLEET_PUBSUB_RESULT_TOPIC", value = local.osquery.logging.pubsub.result_topic }
            ] : []

            content {
              name  = env.value.name
              value = env.value.value
            }
          }

          dynamic "env" {
            for_each = local.vuln_processing.dedicated ? [
              { name = "FLEET_VULNERABILITIES_DISABLE_SCHEDULE", value = local.vuln_processing.dedicated }
            ] : []

            content {
              name  = env.value.name
              value = env.value.value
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
            read_only_root_filesystem  = local.fleet.security_context.read_only_root_filesystem
            privileged                 = "false"
            allow_privilege_escalation = "false"
            capabilities {
              drop = ["ALL"]
            }
          }

          port {
            name           = "fleet"
            container_port = local.fleet.listen_port
            protocol       = "TCP"
          }

          liveness_probe {
            http_get {
              path   = "healthz"
              port   = local.fleet.listen_port
              scheme = local.fleet.tls.enabled ? "HTTPS" : "HTTP"
            }
            failure_threshold = "3"
            period_seconds    = "3"
            success_threshold = "1"
            timeout_seconds   = "1"
          }

          readiness_probe {
            http_get {
              path   = "healthz"
              port   = local.fleet.listen_port
              scheme = local.fleet.tls.enabled ? "HTTPS" : "HTTP"
            }
            failure_threshold = "3"
            period_seconds    = "10"
            success_threshold = "1"
            timeout_seconds   = "1"
          }

          resources {
            limits = {
              cpu    = local.resources.limits.cpu
              memory = local.resources.limits.memory
            }
            requests = {
              cpu    = local.resources.requests.cpu
              memory = local.resources.requests.memory
            }
          }

          volume_mount {
            name       = "tmp"
            mount_path = "/tmp"
          }

          dynamic "volume_mount" {
            for_each = local.fleet.tls.enabled ? [
              { name = "fleet-tls", read_only = true, mount_path = "/secrets/tls" }
            ] : []

            content {
              name       = volume_mount.value.name
              read_only  = volume_mount.value.read_only
              mount_path = volume_mount.value.mount_path
            }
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
            for_each = local.osquery.logging.status_plugin == "filesystem" || local.osquery.logging.result_plugin == "filesystem" ? [
              { name = "osquery-logs", mount_path = "/logs" }
            ] : []

            content {
              name       = volume_mount.value.name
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

          dynamic "volume_mount" {
            for_each = local.fleet.extra_volume_mounts

            content {
              name       = volume_mount.value.name
              mount_path = volume_mount.value.mount_path
              read_only  = lookup(volume_mount.value, "read_only", null)
              sub_path   = lookup(volume_mount.value, "sub_path", null)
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
              run_as_group              = container.value.security_context.run_as_group
              run_as_user               = container.value.security_context.run_as_user
              run_as_non_root           = container.value.security_context.run_as_non_root
            }
          }
        }

        host_pid     = false
        host_network = false
        host_ipc     = false

        volume {
          name = "tmp"
          empty_dir {}
        }

        dynamic "volume" {
          for_each = local.fleet.tls.enabled ? [
            {
              name        = "fleet-tls",
              secret_name = local.fleet.tls.unique_tls_secret ? local.fleet.tls.secret_name : local.fleet.secret_name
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
          for_each = local.osquery.logging.status_plugin == "filesystem" || local.osquery.logging.result_plugin == "filesystem" ? [
            {
              name       = "osquery-logs",
              size_limit = local.osquery.logging.filesystem.volume_size
            }
          ] : []

          content {
            name = volume.value.name
            empty_dir {
              size_limit = volume.value.size_limit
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

        dynamic "volume" {
          for_each = local.fleet.extra_volumes

          content {
            name = volume.value.name
            dynamic "empty_dir" {
              for_each = lookup(volume.value, "empty_dir", null) != null ? [volume.value.empty_dir] : []
              content {}
            }
            dynamic "secret" {
              for_each = lookup(volume.value, "secret_name", null) != null ? [volume.value.secret_name] : []
              content {
                secret_name = secret.value
              }
            }
            dynamic "config_map" {
              for_each = lookup(volume.value, "config_map_name", null) != null ? [volume.value.config_map_name] : []
              content {
                name = config_map.value
              }
            }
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
  depends_on = [
    resource.kubernetes_job.migration
  ]
}
