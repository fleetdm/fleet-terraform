resource "kubernetes_service_account" "fleet-sa" {
  metadata {
    name      = "fleet"
    namespace = data.kubernetes_namespace.fleet.metadata[0].name

    labels = {
      app = "fleet"
    }
    annotations = local.gke.workload_identity_email != "" ? merge(local.service_account_annotations, { "iam.gke.io/gcp-service-account" = local.gke.workload_identity_email }) : local.service_account_annotations
  }

  # OpenShift adds its own pull secret to every service account.
  lifecycle {
    ignore_changes = [
      metadata[0].annotations["openshift.io/internal-registry-pull-secret-ref"],
      image_pull_secret,
      secret
    ]
  }
}

resource "kubernetes_role" "fleet-role" {
  metadata {
    name      = "fleet"
    namespace = data.kubernetes_namespace.fleet.metadata[0].name
  }

  rule {
    api_groups = [""]
    resources  = ["secrets"]
    resource_names = concat([
      local.database.secret_name,
      local.cache.secret_name,
      local.fleet.secret_name,
      local.osquery.secret_name
    ], local.image_pull_secrets[*].name)
    verbs = ["get"]
  }
  depends_on = [
    resource.kubernetes_service_account.fleet-sa
  ]
}

resource "kubernetes_role_binding" "fleet-role-binding" {
  metadata {
    name      = "fleet"
    namespace = data.kubernetes_namespace.fleet.metadata[0].name
  }

  role_ref {
    api_group = "rbac.authorization.k8s.io"
    kind      = "Role"
    name      = resource.kubernetes_role.fleet-role.metadata[0].name
  }

  subject {
    kind      = "ServiceAccount"
    name      = resource.kubernetes_service_account.fleet-sa.metadata[0].name
    namespace = data.kubernetes_namespace.fleet.metadata[0].name
  }
  depends_on = [
    resource.kubernetes_role.fleet-role
  ]
}