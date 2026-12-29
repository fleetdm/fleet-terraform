# Logging Destination: Firehose
This addon provides a Kinesis Firehose logging destination for Fleet.

## S3 Bucket Policy: Deny Non-HTTPS

This module automatically attaches a bucket policy to each S3 bucket (osquery-results, osquery-status, audit) that denies any requests made over plain HTTP. No configuration is required.

## Optional Features

All optional features below default to disabled. Enabling any feature that adds create-only attributes to a Firehose delivery stream (buffering, prefix, SSE) will require the stream to be recreated.

### Firehose Buffering and S3 Prefixes

Set `firehose_buffering_size` and `firehose_buffering_interval` to control how Firehose batches data before writing to S3. Set `firehose_s3_prefix` and `firehose_s3_error_output_prefix` to control the S3 key paths (e.g., time-partitioned paths like `results/year=!{timestamp:yyyy}/month=!{timestamp:MM}/day=!{timestamp:dd}/`).

### Firehose Server-Side Encryption

Set `firehose_sse_enabled = true` to encrypt delivery streams with a customer-managed KMS key. Provide `kms_key_arn` to use an existing key, or leave it empty to have the module create one.

### CloudWatch Logging

Set `firehose_cloudwatch_logging_enabled = true` to create CloudWatch log groups for each delivery stream and grant the Firehose service `logs:PutLogEvents` permissions.

### S3 Bucket Keys

Set `s3_bucket_key_enabled = true` to enable S3 bucket keys, which reduce the number of KMS API calls and lower costs.

### S3 Versioning and Lifecycle Rules

Each bucket variable (`osquery_results_s3_bucket`, `osquery_status_s3_bucket`, `audit_s3_bucket`) accepts two optional attributes:

- `versioning_status` — `null` (default) leaves versioning unmanaged, as in earlier versions of this module. `"Enabled"` or `"Suspended"` creates an `aws_s3_bucket_versioning` resource for that bucket.
- `lifecycle_rules` — extra lifecycle rules for that bucket. They are added after the module-managed `expire` rule (which `expires_days` controls). A rule with `id = "expire"` replaces the module-managed rule instead. Each rule supports `status`, `filter` (`prefix`, `object_size_greater_than`, `object_size_less_than`, `tags`), `expiration` (`days`, `date`, `expired_object_delete_marker`), `transitions`, `noncurrent_version_expiration`, `noncurrent_version_transitions`, and `abort_incomplete_multipart_upload_days`.

S3 allows only one lifecycle configuration per bucket, and this module owns it, so add custom rules here rather than in a separate `aws_s3_bucket_lifecycle_configuration`.

Leaving both attributes unset leaves every managed resource unchanged. The `fleet_s3_firehose_*_config` outputs gain fields, but existing fields such as `bucket_name` are unchanged. Things to know before you enable versioning:

- On a versioned bucket, the `expire` rule adds delete markers instead of deleting objects. Add a `noncurrent_version_expiration` rule so old versions are removed and storage doesn't grow without limit.
- S3 can't turn versioning off once it is on, only suspend it. Setting `versioning_status` back to `null` destroys the Terraform resource, which suspends versioning on the bucket.

#### Example: replicating a bucket

Replication needs versioning on both the source and destination buckets. The `fleet_s3_firehose_*_config` outputs include `bucket_name`, `bucket_arn`, `bucket_region` and `versioning_status`. Because the output references the module's versioning resource, anything that reads it waits until source versioning is applied.

Every object this module writes is SSE-KMS-encrypted: with the module's key when `s3_kms_encryption_enabled = true`, otherwise with the AWS managed `aws/s3` key. S3 does not replicate SSE-KMS objects unless the rule opts in with `source_selection_criteria.sse_kms_encrypted_objects`. The rule must also name a destination key (`replica_kms_key_id`), and the replication role needs `kms:Decrypt` on the source key and `kms:Encrypt` on the destination key. This applies to same-account replication too.

The example below replicates the osquery results bucket to a bucket in another Region in the same account. It expects an `aws.replica` provider alias for the destination Region.

```hcl
module "firehose-logging" {
  source = "github.com/fleetdm/fleet-terraform//addons/logging-destination-firehose?depth=1&ref=tf-mod-addon-logging-destination-firehose-v1.5.0"

  s3_kms_encryption_enabled = local.use_customer_managed_s3_key

  osquery_results_s3_bucket = {
    name              = "fleet-osquery-results-archive"
    expires_days      = 1
    versioning_status = "Enabled"
    lifecycle_rules = [
      {
        id                                     = "noncurrent-cleanup"
        noncurrent_version_expiration          = { noncurrent_days = 1 }
        expiration                             = { expired_object_delete_marker = true }
        abort_incomplete_multipart_upload_days = 1
      },
    ]
  }
}

locals {
  # Drives both the bucket encryption setting and the key the replication role
  # may decrypt. Don't infer it from module.firehose-logging.kms_key_arn: that
  # output is also set when only firehose_sse_enabled is on.
  use_customer_managed_s3_key = false

  # Referencing this output makes everything below wait for the module's
  # versioning resource, which must exist before replication is configured.
  source_bucket = module.firehose-logging.fleet_s3_firehose_osquery_results_config

  # Source objects are always SSE-KMS: the module's CMK when
  # s3_kms_encryption_enabled = true, otherwise the AWS managed aws/s3 key.
  source_kms_key_arn = local.use_customer_managed_s3_key ? module.firehose-logging.kms_key_arn : data.aws_kms_key.aws_s3[0].arn
}

# Looking up the alias with DescribeKey also creates the aws/s3 key if this
# account and Region haven't used it yet.
data "aws_kms_key" "aws_s3" {
  count  = local.use_customer_managed_s3_key ? 0 : 1
  key_id = "alias/aws/s3"
}

# Destination: a versioned bucket and a customer managed key in the replica Region.
resource "aws_kms_key" "replica" {
  provider            = aws.replica
  description         = "Fleet osquery results replica"
  enable_key_rotation = true
}

resource "aws_s3_bucket" "replica" {
  provider = aws.replica
  bucket   = "fleet-osquery-results-archive-replica"
}

resource "aws_s3_bucket_versioning" "replica" {
  provider = aws.replica
  bucket   = aws_s3_bucket.replica.id
  versioning_configuration {
    status = "Enabled"
  }
}

# Replication role.
data "aws_iam_policy_document" "replication_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["s3.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "replication" {
  name               = "fleet-osquery-results-replication"
  assume_role_policy = data.aws_iam_policy_document.replication_assume.json
}

data "aws_iam_policy_document" "replication" {
  statement {
    actions   = ["s3:GetReplicationConfiguration", "s3:ListBucket"]
    resources = [local.source_bucket.bucket_arn]
  }
  statement {
    actions   = ["s3:GetObjectVersionForReplication", "s3:GetObjectVersionAcl", "s3:GetObjectVersionTagging"]
    resources = ["${local.source_bucket.bucket_arn}/*"]
  }
  statement {
    actions   = ["s3:ReplicateObject", "s3:ReplicateDelete", "s3:ReplicateTags"]
    resources = ["${aws_s3_bucket.replica.arn}/*"]
  }
  statement {
    actions   = ["kms:Decrypt"]
    resources = [local.source_kms_key_arn]
    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values   = ["s3.${local.source_bucket.bucket_region}.amazonaws.com"]
    }
  }
  statement {
    actions   = ["kms:Encrypt"]
    resources = [aws_kms_key.replica.arn]
    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values   = ["s3.${aws_s3_bucket.replica.region}.amazonaws.com"]
    }
  }
}

resource "aws_iam_role_policy" "replication" {
  role   = aws_iam_role.replication.id
  policy = data.aws_iam_policy_document.replication.json
}

resource "aws_s3_bucket_replication_configuration" "osquery_results" {
  bucket = local.source_bucket.bucket_name
  role   = aws_iam_role.replication.arn

  rule {
    id     = "replicate-all"
    status = "Enabled"
    filter {}

    delete_marker_replication {
      status = "Disabled"
    }

    # S3 skips SSE-KMS objects unless the rule opts in, and every object
    # this module writes is SSE-KMS.
    source_selection_criteria {
      sse_kms_encrypted_objects {
        status = "Enabled"
      }
    }

    destination {
      bucket = aws_s3_bucket.replica.arn
      encryption_configuration {
        replica_kms_key_id = aws_kms_key.replica.arn
      }
    }
  }

  # Both buckets must be versioned first; the source side is covered by
  # referencing the module output above.
  depends_on = [aws_iam_role_policy.replication, aws_s3_bucket_versioning.replica]
}
```

Notes:

- **Cross-account:** the source key can stay `aws/s3`, because the replication role is in the source account. The destination key must be a customer managed key whose key policy lets the source account's replication role use it (AWS managed keys can't be used across accounts). The destination bucket policy must allow the role `s3:ReplicateObject`, `s3:ReplicateDelete` and `s3:ReplicateTags` on the bucket's objects, and `s3:GetBucketVersioning` and `s3:PutBucketVersioning` on the bucket. To keep replicas owned by the destination account, also set `access_control_translation` and `account` in `destination` and grant `s3:ObjectOwnerOverrideToBucketOwner`.
- **Module-created key with a custom `kms_base_policy`:** the default key policy lets IAM policies in the account grant access, which the example relies on. If you override it, make sure the replication role can still `kms:Decrypt`. Add a statement with `kms_extra_policies` if needed.
- **Bucket keys:** with `s3_bucket_key_enabled = true`, the KMS encryption context is the bucket ARN, not the object ARN. That matters only if you add `kms:EncryptionContext:aws:s3:arn` conditions to the role policy; the example doesn't.
- **Delete markers:** S3 doesn't replicate delete markers created by lifecycle rules, so the source's `expire` rule never removes replicas. Give the replica bucket its own lifecycle rules for retention.
- **Existing objects:** replication only copies objects written after it is enabled. Use S3 Batch Replication for older objects.

### S3 Bucket Layout

This module manages three separate S3 buckets — one each for osquery results, osquery status, and audit logs. A single shared bucket option is not currently exposed.

### Variable Naming

New optional variables use a prefix to indicate scope: `firehose_` for Firehose delivery stream settings, `s3_` for S3 bucket settings, and `kms_` for shared KMS key configuration.

## Requirements

| Name | Version |
| ---- | ------- |
| <a name="requirement_terraform"></a> [terraform](#requirement\_terraform) | >= 1.3.7 |
| <a name="requirement_aws"></a> [aws](#requirement\_aws) | >= 6.22.0 |

## Providers

| Name | Version |
| ---- | ------- |
| <a name="provider_aws"></a> [aws](#provider\_aws) | 6.53.0 |

## Modules

No modules.

## Resources

| Name | Type |
| ---- | ---- |
| [aws_cloudwatch_log_group.firehose](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cloudwatch_log_group) | resource |
| [aws_cloudwatch_log_stream.firehose](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cloudwatch_log_stream) | resource |
| [aws_iam_policy.firehose-audit](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_policy) | resource |
| [aws_iam_policy.firehose-logging](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_policy) | resource |
| [aws_iam_policy.firehose-results](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_policy) | resource |
| [aws_iam_policy.firehose-status](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_policy) | resource |
| [aws_iam_role.firehose-audit](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role) | resource |
| [aws_iam_role.firehose-results](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role) | resource |
| [aws_iam_role.firehose-status](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role) | resource |
| [aws_iam_role_policy_attachment.firehose-audit](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy_attachment) | resource |
| [aws_iam_role_policy_attachment.firehose-results](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy_attachment) | resource |
| [aws_iam_role_policy_attachment.firehose-status](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy_attachment) | resource |
| [aws_kinesis_firehose_delivery_stream.audit](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/kinesis_firehose_delivery_stream) | resource |
| [aws_kinesis_firehose_delivery_stream.osquery_results](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/kinesis_firehose_delivery_stream) | resource |
| [aws_kinesis_firehose_delivery_stream.osquery_status](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/kinesis_firehose_delivery_stream) | resource |
| [aws_kms_alias.firehose](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/kms_alias) | resource |
| [aws_kms_key.firehose](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/kms_key) | resource |
| [aws_kms_key_policy.firehose](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/kms_key_policy) | resource |
| [aws_s3_bucket.audit](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket) | resource |
| [aws_s3_bucket.osquery-results](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket) | resource |
| [aws_s3_bucket.osquery-status](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket) | resource |
| [aws_s3_bucket_lifecycle_configuration.audit](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket_lifecycle_configuration) | resource |
| [aws_s3_bucket_lifecycle_configuration.osquery-results](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket_lifecycle_configuration) | resource |
| [aws_s3_bucket_lifecycle_configuration.osquery-status](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket_lifecycle_configuration) | resource |
| [aws_s3_bucket_policy.deny_insecure_transport_audit](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket_policy) | resource |
| [aws_s3_bucket_policy.deny_insecure_transport_osquery_results](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket_policy) | resource |
| [aws_s3_bucket_policy.deny_insecure_transport_osquery_status](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket_policy) | resource |
| [aws_s3_bucket_public_access_block.audit](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket_public_access_block) | resource |
| [aws_s3_bucket_public_access_block.osquery-results](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket_public_access_block) | resource |
| [aws_s3_bucket_public_access_block.osquery-status](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket_public_access_block) | resource |
| [aws_s3_bucket_server_side_encryption_configuration.audit](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket_server_side_encryption_configuration) | resource |
| [aws_s3_bucket_server_side_encryption_configuration.osquery-results](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket_server_side_encryption_configuration) | resource |
| [aws_s3_bucket_server_side_encryption_configuration.osquery-status](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket_server_side_encryption_configuration) | resource |
| [aws_s3_bucket_versioning.audit](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket_versioning) | resource |
| [aws_s3_bucket_versioning.osquery-results](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket_versioning) | resource |
| [aws_s3_bucket_versioning.osquery-status](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket_versioning) | resource |
| [aws_caller_identity.current](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/caller_identity) | data source |
| [aws_iam_policy_document.audit_policy_doc](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/iam_policy_document) | data source |
| [aws_iam_policy_document.deny_insecure_transport_audit](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/iam_policy_document) | data source |
| [aws_iam_policy_document.deny_insecure_transport_osquery_results](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/iam_policy_document) | data source |
| [aws_iam_policy_document.deny_insecure_transport_osquery_status](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/iam_policy_document) | data source |
| [aws_iam_policy_document.firehose-logging](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/iam_policy_document) | data source |
| [aws_iam_policy_document.firehose_kms](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/iam_policy_document) | data source |
| [aws_iam_policy_document.osquery_firehose_assume_role](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/iam_policy_document) | data source |
| [aws_iam_policy_document.osquery_results_policy_doc](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/iam_policy_document) | data source |
| [aws_iam_policy_document.osquery_status_policy_doc](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/iam_policy_document) | data source |
| [aws_partition.current](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/partition) | data source |
| [aws_region.current](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/region) | data source |

## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| <a name="input_audit_s3_bucket"></a> [audit\_s3\_bucket](#input\_audit\_s3\_bucket) | S3 bucket settings for the audit bucket.<br/>- name: bucket name.<br/>- expires\_days: days until current objects expire (module-managed "expire" lifecycle rule).<br/>- versioning\_status: null (default) leaves versioning unmanaged/disabled. "Enabled" or "Suspended"<br/>  creates an aws\_s3\_bucket\_versioning resource. Versioning is required on the source bucket for S3 replication.<br/>- lifecycle\_rules: extra lifecycle rules appended after the module-managed "expire" rule. A rule with<br/>  id = "expire" replaces the module-managed rule instead of being appended. | <pre>object({<br/>    name              = optional(string, "fleet-audit-archive")<br/>    expires_days      = optional(number, 1)<br/>    versioning_status = optional(string)<br/>    lifecycle_rules = optional(list(object({<br/>      id     = string<br/>      status = optional(string, "Enabled")<br/>      filter = optional(object({<br/>        prefix                   = optional(string)<br/>        object_size_greater_than = optional(number)<br/>        object_size_less_than    = optional(number)<br/>        tags                     = optional(map(string))<br/>      }), {})<br/>      expiration = optional(object({<br/>        days                         = optional(number)<br/>        date                         = optional(string)<br/>        expired_object_delete_marker = optional(bool)<br/>      }))<br/>      transitions = optional(list(object({<br/>        days          = optional(number)<br/>        date          = optional(string)<br/>        storage_class = string<br/>      })), [])<br/>      noncurrent_version_expiration = optional(object({<br/>        noncurrent_days           = number<br/>        newer_noncurrent_versions = optional(number)<br/>      }))<br/>      noncurrent_version_transitions = optional(list(object({<br/>        noncurrent_days           = number<br/>        newer_noncurrent_versions = optional(number)<br/>        storage_class             = string<br/>      })), [])<br/>      abort_incomplete_multipart_upload_days = optional(number)<br/>    })), [])<br/>  })</pre> | <pre>{<br/>  "expires_days": 1,<br/>  "name": "fleet-audit-archive"<br/>}</pre> | no |
| <a name="input_compression_format"></a> [compression\_format](#input\_compression\_format) | n/a | `string` | `"UNCOMPRESSED"` | no |
| <a name="input_firehose_buffering_interval"></a> [firehose\_buffering\_interval](#input\_firehose\_buffering\_interval) | Firehose buffering interval in seconds. Set to null (default) to use the AWS default (60 s). | `number` | `null` | no |
| <a name="input_firehose_buffering_size"></a> [firehose\_buffering\_size](#input\_firehose\_buffering\_size) | Firehose buffering size in MB. Set to null (default) to use the AWS default (4 MB). | `number` | `null` | no |
| <a name="input_firehose_cloudwatch_logging_enabled"></a> [firehose\_cloudwatch\_logging\_enabled](#input\_firehose\_cloudwatch\_logging\_enabled) | Enable CloudWatch logging for Firehose delivery streams. Creates log groups and grants logs:PutLogEvents permissions. | `bool` | `false` | no |
| <a name="input_firehose_s3_error_output_prefix"></a> [firehose\_s3\_error\_output\_prefix](#input\_firehose\_s3\_error\_output\_prefix) | S3 key prefix for Firehose error output. Set to null (default) for no error prefix. | `string` | `null` | no |
| <a name="input_firehose_s3_prefix"></a> [firehose\_s3\_prefix](#input\_firehose\_s3\_prefix) | S3 key prefix for Firehose delivery streams. Set to null (default) for no prefix. | `string` | `null` | no |
| <a name="input_firehose_sse_enabled"></a> [firehose\_sse\_enabled](#input\_firehose\_sse\_enabled) | Enable server-side encryption on Firehose delivery streams with a customer-managed KMS key. | `bool` | `false` | no |
| <a name="input_kms_base_policy"></a> [kms\_base\_policy](#input\_kms\_base\_policy) | Base KMS key policy statements for the auto-created CMK. When null (default), a root-account kms:* statement is used. Only valid when the module creates the CMK (kms\_key\_arn is empty). | <pre>list(object({<br/>    sid    = string<br/>    effect = string<br/>    principals = object({<br/>      type        = string<br/>      identifiers = list(string)<br/>    })<br/>    actions   = list(string)<br/>    resources = list(string)<br/>    conditions = optional(list(object({<br/>      test     = string<br/>      variable = string<br/>      values   = list(string)<br/>    })), [])<br/>  }))</pre> | `null` | no |
| <a name="input_kms_extra_policies"></a> [kms\_extra\_policies](#input\_kms\_extra\_policies) | Extra KMS key policy statements for the auto-created CMK. Only valid when the module creates the CMK (kms\_key\_arn is empty). | `any` | `[]` | no |
| <a name="input_kms_key_arn"></a> [kms\_key\_arn](#input\_kms\_key\_arn) | ARN of an existing KMS key to use for Firehose SSE and S3 encryption. If not set and a key is needed (firehose\_sse\_enabled or s3\_kms\_encryption\_enabled), a key is created automatically. | `string` | `""` | no |
| <a name="input_osquery_results_s3_bucket"></a> [osquery\_results\_s3\_bucket](#input\_osquery\_results\_s3\_bucket) | S3 bucket settings for the osquery results bucket.<br/>- name: bucket name.<br/>- expires\_days: days until current objects expire (module-managed "expire" lifecycle rule).<br/>- versioning\_status: null (default) leaves versioning unmanaged/disabled. "Enabled" or "Suspended"<br/>  creates an aws\_s3\_bucket\_versioning resource. Versioning is required on the source bucket for S3 replication.<br/>- lifecycle\_rules: extra lifecycle rules appended after the module-managed "expire" rule. A rule with<br/>  id = "expire" replaces the module-managed rule instead of being appended. | <pre>object({<br/>    name              = optional(string, "fleet-osquery-results-archive")<br/>    expires_days      = optional(number, 1)<br/>    versioning_status = optional(string)<br/>    lifecycle_rules = optional(list(object({<br/>      id     = string<br/>      status = optional(string, "Enabled")<br/>      filter = optional(object({<br/>        prefix                   = optional(string)<br/>        object_size_greater_than = optional(number)<br/>        object_size_less_than    = optional(number)<br/>        tags                     = optional(map(string))<br/>      }), {})<br/>      expiration = optional(object({<br/>        days                         = optional(number)<br/>        date                         = optional(string)<br/>        expired_object_delete_marker = optional(bool)<br/>      }))<br/>      transitions = optional(list(object({<br/>        days          = optional(number)<br/>        date          = optional(string)<br/>        storage_class = string<br/>      })), [])<br/>      noncurrent_version_expiration = optional(object({<br/>        noncurrent_days           = number<br/>        newer_noncurrent_versions = optional(number)<br/>      }))<br/>      noncurrent_version_transitions = optional(list(object({<br/>        noncurrent_days           = number<br/>        newer_noncurrent_versions = optional(number)<br/>        storage_class             = string<br/>      })), [])<br/>      abort_incomplete_multipart_upload_days = optional(number)<br/>    })), [])<br/>  })</pre> | <pre>{<br/>  "expires_days": 1,<br/>  "name": "fleet-osquery-results-archive"<br/>}</pre> | no |
| <a name="input_osquery_status_s3_bucket"></a> [osquery\_status\_s3\_bucket](#input\_osquery\_status\_s3\_bucket) | S3 bucket settings for the osquery status bucket.<br/>- name: bucket name.<br/>- expires\_days: days until current objects expire (module-managed "expire" lifecycle rule).<br/>- versioning\_status: null (default) leaves versioning unmanaged/disabled. "Enabled" or "Suspended"<br/>  creates an aws\_s3\_bucket\_versioning resource. Versioning is required on the source bucket for S3 replication.<br/>- lifecycle\_rules: extra lifecycle rules appended after the module-managed "expire" rule. A rule with<br/>  id = "expire" replaces the module-managed rule instead of being appended. | <pre>object({<br/>    name              = optional(string, "fleet-osquery-status-archive")<br/>    expires_days      = optional(number, 1)<br/>    versioning_status = optional(string)<br/>    lifecycle_rules = optional(list(object({<br/>      id     = string<br/>      status = optional(string, "Enabled")<br/>      filter = optional(object({<br/>        prefix                   = optional(string)<br/>        object_size_greater_than = optional(number)<br/>        object_size_less_than    = optional(number)<br/>        tags                     = optional(map(string))<br/>      }), {})<br/>      expiration = optional(object({<br/>        days                         = optional(number)<br/>        date                         = optional(string)<br/>        expired_object_delete_marker = optional(bool)<br/>      }))<br/>      transitions = optional(list(object({<br/>        days          = optional(number)<br/>        date          = optional(string)<br/>        storage_class = string<br/>      })), [])<br/>      noncurrent_version_expiration = optional(object({<br/>        noncurrent_days           = number<br/>        newer_noncurrent_versions = optional(number)<br/>      }))<br/>      noncurrent_version_transitions = optional(list(object({<br/>        noncurrent_days           = number<br/>        newer_noncurrent_versions = optional(number)<br/>        storage_class             = string<br/>      })), [])<br/>      abort_incomplete_multipart_upload_days = optional(number)<br/>    })), [])<br/>  })</pre> | <pre>{<br/>  "expires_days": 1,<br/>  "name": "fleet-osquery-status-archive"<br/>}</pre> | no |
| <a name="input_prefix"></a> [prefix](#input\_prefix) | n/a | `string` | `""` | no |
| <a name="input_s3_bucket_key_enabled"></a> [s3\_bucket\_key\_enabled](#input\_s3\_bucket\_key\_enabled) | Enable S3 bucket keys for server-side encryption to reduce KMS API costs. Set to false (default) to leave unchanged. | `bool` | `false` | no |
| <a name="input_s3_kms_encryption_enabled"></a> [s3\_kms\_encryption\_enabled](#input\_s3\_kms\_encryption\_enabled) | Enable S3 server-side encryption with the customer-managed KMS key (same key used for Firehose SSE). When false, S3 uses the AWS-managed S3 key. | `bool` | `false` | no |

## Outputs

| Name | Description |
| ---- | ----------- |
| <a name="output_fleet_extra_environment_variables"></a> [fleet\_extra\_environment\_variables](#output\_fleet\_extra\_environment\_variables) | n/a |
| <a name="output_fleet_extra_iam_policies"></a> [fleet\_extra\_iam\_policies](#output\_fleet\_extra\_iam\_policies) | n/a |
| <a name="output_fleet_s3_firehose_audit_config"></a> [fleet\_s3\_firehose\_audit\_config](#output\_fleet\_s3\_firehose\_audit\_config) | S3 bucket details - audit. bucket\_arn, bucket\_region and versioning\_status are provided for wiring up replication or other external consumers. |
| <a name="output_fleet_s3_firehose_osquery_results_config"></a> [fleet\_s3\_firehose\_osquery\_results\_config](#output\_fleet\_s3\_firehose\_osquery\_results\_config) | S3 bucket details - osquery-results. bucket\_arn, bucket\_region and versioning\_status are provided for wiring up replication or other external consumers. |
| <a name="output_fleet_s3_firehose_osquery_status_config"></a> [fleet\_s3\_firehose\_osquery\_status\_config](#output\_fleet\_s3\_firehose\_osquery\_status\_config) | S3 bucket details - osquery-status. bucket\_arn, bucket\_region and versioning\_status are provided for wiring up replication or other external consumers. |
| <a name="output_kms_key_alias"></a> [kms\_key\_alias](#output\_kms\_key\_alias) | Alias of the auto-created KMS key (e.g. "alias/fleet-firehose"). Null when the module does not create the key. |
| <a name="output_kms_key_arn"></a> [kms\_key\_arn](#output\_kms\_key\_arn) | ARN of the KMS key used for Firehose SSE and S3 encryption. Null when no CMK feature is enabled. |
