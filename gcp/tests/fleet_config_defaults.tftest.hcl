# fleet_config fields that have a default can be omitted one by one: setting
# only installers_bucket_name (which has no usable default) plans the full
# stack (module.fleet is NOT overridden). How the defaults reach the Fleet
# service is asserted in byo-project/tests/fleet_config_defaults.tftest.hcl,
# since a root test cannot address child-module resources.
#
# Every provider is mocked. Run from the gcp/ directory:
#
#   terraform init -backend=false
#   terraform test

mock_provider "google" {
  mock_data "google_compute_zones" {
    defaults = {
      names = ["us-central1-a", "us-central1-b"]
    }
  }
}

mock_provider "google-beta" {
  mock_data "google_compute_zones" {
    defaults = {
      names = ["us-central1-a", "us-central1-b"]
    }
  }
}
mock_provider "random" {}
mock_provider "null" {}
mock_provider "time" {}
mock_provider "terracurl" {}

variables {
  create_project  = false
  project_id      = "fleet-existing-1234"
  dns_zone_name   = "example.com."
  dns_record_name = "fleet.example.com."
  fleet_config = {
    installers_bucket_name = "fleet-test-installers"
  }
}

run "omitted_fields_use_defaults" {
  command = plan

  assert {
    condition     = output.software_installers_bucket_name == "fleet-test-installers"
    error_message = "installers_bucket_name must still name the installers bucket."
  }

  # The default Fleet version changes on every release, so only check the repo.
  assert {
    condition = (
      startswith(nonsensitive(var.fleet_config.image_tag), "fleetdm/fleet:") &&
      nonsensitive(var.fleet_config.fleet_cpu) == "1000m" &&
      nonsensitive(var.fleet_config.fleet_memory) == "4096Mi" &&
      nonsensitive(var.fleet_config.debug_logging) == false &&
      nonsensitive(var.fleet_config.min_instance_count) == 1 &&
      nonsensitive(var.fleet_config.max_instance_count) == 5 &&
      nonsensitive(var.fleet_config.exec_migration) == true &&
      nonsensitive(var.fleet_config.use_h2c) == false &&
      length(nonsensitive(var.fleet_config.extra_env_vars)) == 0 &&
      length(nonsensitive(var.fleet_config.extra_secret_env_vars)) == 0
    )
    error_message = "Omitted fleet_config fields must match the defaults used when fleet_config is not set."
  }
}
