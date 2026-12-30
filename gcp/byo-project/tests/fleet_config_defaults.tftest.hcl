// fleet_config fields that have a default can be omitted one by one: setting
// only installers_bucket_name (which has no usable default) plans, and every
// omitted field falls back to its default. Plan only; every provider is mocked
// and nothing contacts Google Cloud.

mock_provider "google" {
  mock_data "google_compute_zones" {
    defaults = {
      names = ["us-central1-a", "us-central1-b", "us-central1-c"]
    }
  }
}
mock_provider "google-beta" {}
mock_provider "null" {}
mock_provider "random" {}
mock_provider "terracurl" {
  mock_data "terracurl_request" {
    defaults = { status_code = "404", response = "{}" }
  }
}
mock_provider "time" {}

variables {
  project_id      = "fleet-test-project"
  dns_zone_name   = "example.com."
  dns_record_name = "fleet.example.com."
  fleet_config = {
    installers_bucket_name = "fleet-test-installers"
  }
}

run "omitted_fields_use_defaults" {
  command = plan

  assert {
    condition     = google_storage_bucket.software_installers.name == "fleet-test-installers"
    error_message = "installers_bucket_name must still name the installers bucket."
  }

  // The default Fleet version changes on every release, so only check the repo.
  assert {
    condition     = startswith(nonsensitive(module.fleet_lifecycle.service.template[0].containers[0].image), "fleetdm/fleet:")
    error_message = "Omitting image_tag must deploy the default Fleet image."
  }

  assert {
    condition     = nonsensitive(module.fleet_lifecycle.service.template[0].containers[0].resources[0].limits) == tomap({ cpu = "1000m", memory = "4096Mi" })
    error_message = "Omitting fleet_cpu and fleet_memory must use 1000m and 4096Mi."
  }

  assert {
    condition = (
      nonsensitive(var.fleet_config.min_instance_count) == 1 &&
      nonsensitive(var.fleet_config.max_instance_count) == 5 &&
      nonsensitive(var.fleet_config.debug_logging) == false &&
      nonsensitive(var.fleet_config.exec_migration) == true &&
      nonsensitive(var.fleet_config.use_h2c) == false &&
      length(nonsensitive(var.fleet_config.extra_env_vars)) == 0 &&
      length(nonsensitive(var.fleet_config.extra_secret_env_vars)) == 0
    )
    error_message = "Omitted fleet_config fields must match the defaults used when fleet_config is not set."
  }
}

run "set_field_keeps_other_defaults" {
  command = plan

  variables {
    fleet_config = {
      installers_bucket_name = "fleet-test-installers"
      fleet_memory           = "8192Mi"
    }
  }

  assert {
    condition     = nonsensitive(module.fleet_lifecycle.service.template[0].containers[0].resources[0].limits) == tomap({ cpu = "1000m", memory = "8192Mi" })
    error_message = "Setting fleet_memory must not change the default fleet_cpu."
  }
}
