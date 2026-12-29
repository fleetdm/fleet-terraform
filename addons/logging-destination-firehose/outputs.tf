output "fleet_extra_environment_variables" {
  value = {
    FLEET_FIREHOSE_STATUS_STREAM    = aws_kinesis_firehose_delivery_stream.osquery_status.name
    FLEET_FIREHOSE_RESULT_STREAM    = aws_kinesis_firehose_delivery_stream.osquery_results.name
    FLEET_FIREHOSE_AUDIT_STREAM     = aws_kinesis_firehose_delivery_stream.audit.name
    FLEET_FIREHOSE_REGION           = data.aws_region.current.region
    FLEET_OSQUERY_STATUS_LOG_PLUGIN = "firehose"
    FLEET_OSQUERY_RESULT_LOG_PLUGIN = "firehose"
    FLEET_ACTIVITY_AUDIT_LOG_PLUGIN = "firehose"
    FLEET_ACTIVITY_ENABLE_AUDIT_LOG = "true"
  }
}

output "fleet_extra_iam_policies" {
  value = [
    aws_iam_policy.firehose-logging.arn
  ]
}

output "fleet_s3_firehose_osquery_results_config" {
  value = {
    bucket_name   = aws_s3_bucket.osquery-results.bucket
    bucket_arn    = aws_s3_bucket.osquery-results.arn
    bucket_region = aws_s3_bucket.osquery-results.region
    # Referencing this output (e.g. from an aws_s3_bucket_replication_configuration)
    # waits for the versioning resource, which S3 replication requires.
    versioning_status = try(aws_s3_bucket_versioning.osquery-results[0].versioning_configuration[0].status, null)
  }
  description = "S3 bucket details - osquery-results. bucket_arn, bucket_region and versioning_status are provided for wiring up replication or other external consumers."
}

output "fleet_s3_firehose_osquery_status_config" {
  value = {
    bucket_name   = aws_s3_bucket.osquery-status.bucket
    bucket_arn    = aws_s3_bucket.osquery-status.arn
    bucket_region = aws_s3_bucket.osquery-status.region
    # Referencing this output (e.g. from an aws_s3_bucket_replication_configuration)
    # waits for the versioning resource, which S3 replication requires.
    versioning_status = try(aws_s3_bucket_versioning.osquery-status[0].versioning_configuration[0].status, null)
  }
  description = "S3 bucket details - osquery-status. bucket_arn, bucket_region and versioning_status are provided for wiring up replication or other external consumers."
}

output "fleet_s3_firehose_audit_config" {
  value = {
    bucket_name   = aws_s3_bucket.audit.bucket
    bucket_arn    = aws_s3_bucket.audit.arn
    bucket_region = aws_s3_bucket.audit.region
    # Referencing this output (e.g. from an aws_s3_bucket_replication_configuration)
    # waits for the versioning resource, which S3 replication requires.
    versioning_status = try(aws_s3_bucket_versioning.audit[0].versioning_configuration[0].status, null)
  }
  description = "S3 bucket details - audit. bucket_arn, bucket_region and versioning_status are provided for wiring up replication or other external consumers."
}

output "kms_key_arn" {
  description = "ARN of the KMS key used for Firehose SSE and S3 encryption. Null when no CMK feature is enabled."
  value       = local.kms_key_in_use ? local.kms_key_arn : null
}

output "kms_key_alias" {
  description = "Alias of the auto-created KMS key (e.g. \"alias/fleet-firehose\"). Null when the module does not create the key."
  value       = local.create_kms_key ? "alias/${local.kms_alias_name}" : null
}
