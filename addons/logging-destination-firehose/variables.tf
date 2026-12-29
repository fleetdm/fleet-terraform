variable "prefix" {
  type    = string
  default = ""
}

variable "osquery_results_s3_bucket" {
  description = <<-EOT
    S3 bucket settings for the osquery results bucket.
    - name: bucket name.
    - expires_days: days until current objects expire (module-managed "expire" lifecycle rule).
    - versioning_status: null (default) leaves versioning unmanaged/disabled. "Enabled" or "Suspended"
      creates an aws_s3_bucket_versioning resource. Versioning is required on the source bucket for S3 replication.
    - lifecycle_rules: extra lifecycle rules appended after the module-managed "expire" rule. A rule with
      id = "expire" replaces the module-managed rule instead of being appended.
  EOT
  type = object({
    name              = optional(string, "fleet-osquery-results-archive")
    expires_days      = optional(number, 1)
    versioning_status = optional(string)
    lifecycle_rules = optional(list(object({
      id     = string
      status = optional(string, "Enabled")
      filter = optional(object({
        prefix                   = optional(string)
        object_size_greater_than = optional(number)
        object_size_less_than    = optional(number)
        tags                     = optional(map(string))
      }), {})
      expiration = optional(object({
        days                         = optional(number)
        date                         = optional(string)
        expired_object_delete_marker = optional(bool)
      }))
      transitions = optional(list(object({
        days          = optional(number)
        date          = optional(string)
        storage_class = string
      })), [])
      noncurrent_version_expiration = optional(object({
        noncurrent_days           = number
        newer_noncurrent_versions = optional(number)
      }))
      noncurrent_version_transitions = optional(list(object({
        noncurrent_days           = number
        newer_noncurrent_versions = optional(number)
        storage_class             = string
      })), [])
      abort_incomplete_multipart_upload_days = optional(number)
    })), [])
  })
  default = {
    name         = "fleet-osquery-results-archive"
    expires_days = 1
  }

  validation {
    condition     = contains(["Enabled", "Suspended"], coalesce(var.osquery_results_s3_bucket.versioning_status, "Enabled"))
    error_message = "osquery_results_s3_bucket.versioning_status must be null, \"Enabled\", or \"Suspended\"."
  }

  validation {
    condition     = length(var.osquery_results_s3_bucket.lifecycle_rules) == length(distinct([for r in var.osquery_results_s3_bucket.lifecycle_rules : r.id]))
    error_message = "osquery_results_s3_bucket.lifecycle_rules ids must be unique."
  }

  validation {
    condition     = alltrue([for r in var.osquery_results_s3_bucket.lifecycle_rules : contains(["Enabled", "Disabled"], r.status)])
    error_message = "osquery_results_s3_bucket.lifecycle_rules[*].status must be \"Enabled\" or \"Disabled\"."
  }
}

variable "osquery_status_s3_bucket" {
  description = <<-EOT
    S3 bucket settings for the osquery status bucket.
    - name: bucket name.
    - expires_days: days until current objects expire (module-managed "expire" lifecycle rule).
    - versioning_status: null (default) leaves versioning unmanaged/disabled. "Enabled" or "Suspended"
      creates an aws_s3_bucket_versioning resource. Versioning is required on the source bucket for S3 replication.
    - lifecycle_rules: extra lifecycle rules appended after the module-managed "expire" rule. A rule with
      id = "expire" replaces the module-managed rule instead of being appended.
  EOT
  type = object({
    name              = optional(string, "fleet-osquery-status-archive")
    expires_days      = optional(number, 1)
    versioning_status = optional(string)
    lifecycle_rules = optional(list(object({
      id     = string
      status = optional(string, "Enabled")
      filter = optional(object({
        prefix                   = optional(string)
        object_size_greater_than = optional(number)
        object_size_less_than    = optional(number)
        tags                     = optional(map(string))
      }), {})
      expiration = optional(object({
        days                         = optional(number)
        date                         = optional(string)
        expired_object_delete_marker = optional(bool)
      }))
      transitions = optional(list(object({
        days          = optional(number)
        date          = optional(string)
        storage_class = string
      })), [])
      noncurrent_version_expiration = optional(object({
        noncurrent_days           = number
        newer_noncurrent_versions = optional(number)
      }))
      noncurrent_version_transitions = optional(list(object({
        noncurrent_days           = number
        newer_noncurrent_versions = optional(number)
        storage_class             = string
      })), [])
      abort_incomplete_multipart_upload_days = optional(number)
    })), [])
  })
  default = {
    name         = "fleet-osquery-status-archive"
    expires_days = 1
  }

  validation {
    condition     = contains(["Enabled", "Suspended"], coalesce(var.osquery_status_s3_bucket.versioning_status, "Enabled"))
    error_message = "osquery_status_s3_bucket.versioning_status must be null, \"Enabled\", or \"Suspended\"."
  }

  validation {
    condition     = length(var.osquery_status_s3_bucket.lifecycle_rules) == length(distinct([for r in var.osquery_status_s3_bucket.lifecycle_rules : r.id]))
    error_message = "osquery_status_s3_bucket.lifecycle_rules ids must be unique."
  }

  validation {
    condition     = alltrue([for r in var.osquery_status_s3_bucket.lifecycle_rules : contains(["Enabled", "Disabled"], r.status)])
    error_message = "osquery_status_s3_bucket.lifecycle_rules[*].status must be \"Enabled\" or \"Disabled\"."
  }
}

variable "audit_s3_bucket" {
  description = <<-EOT
    S3 bucket settings for the audit bucket.
    - name: bucket name.
    - expires_days: days until current objects expire (module-managed "expire" lifecycle rule).
    - versioning_status: null (default) leaves versioning unmanaged/disabled. "Enabled" or "Suspended"
      creates an aws_s3_bucket_versioning resource. Versioning is required on the source bucket for S3 replication.
    - lifecycle_rules: extra lifecycle rules appended after the module-managed "expire" rule. A rule with
      id = "expire" replaces the module-managed rule instead of being appended.
  EOT
  type = object({
    name              = optional(string, "fleet-audit-archive")
    expires_days      = optional(number, 1)
    versioning_status = optional(string)
    lifecycle_rules = optional(list(object({
      id     = string
      status = optional(string, "Enabled")
      filter = optional(object({
        prefix                   = optional(string)
        object_size_greater_than = optional(number)
        object_size_less_than    = optional(number)
        tags                     = optional(map(string))
      }), {})
      expiration = optional(object({
        days                         = optional(number)
        date                         = optional(string)
        expired_object_delete_marker = optional(bool)
      }))
      transitions = optional(list(object({
        days          = optional(number)
        date          = optional(string)
        storage_class = string
      })), [])
      noncurrent_version_expiration = optional(object({
        noncurrent_days           = number
        newer_noncurrent_versions = optional(number)
      }))
      noncurrent_version_transitions = optional(list(object({
        noncurrent_days           = number
        newer_noncurrent_versions = optional(number)
        storage_class             = string
      })), [])
      abort_incomplete_multipart_upload_days = optional(number)
    })), [])
  })
  default = {
    name         = "fleet-audit-archive"
    expires_days = 1
  }

  validation {
    condition     = contains(["Enabled", "Suspended"], coalesce(var.audit_s3_bucket.versioning_status, "Enabled"))
    error_message = "audit_s3_bucket.versioning_status must be null, \"Enabled\", or \"Suspended\"."
  }

  validation {
    condition     = length(var.audit_s3_bucket.lifecycle_rules) == length(distinct([for r in var.audit_s3_bucket.lifecycle_rules : r.id]))
    error_message = "audit_s3_bucket.lifecycle_rules ids must be unique."
  }

  validation {
    condition     = alltrue([for r in var.audit_s3_bucket.lifecycle_rules : contains(["Enabled", "Disabled"], r.status)])
    error_message = "audit_s3_bucket.lifecycle_rules[*].status must be \"Enabled\" or \"Disabled\"."
  }
}

variable "compression_format" {
  default = "UNCOMPRESSED"
}

variable "firehose_buffering_size" {
  description = "Firehose buffering size in MB. Set to null (default) to use the AWS default (4 MB)."
  type        = number
  default     = null
}

variable "firehose_buffering_interval" {
  description = "Firehose buffering interval in seconds. Set to null (default) to use the AWS default (60 s)."
  type        = number
  default     = null
}

variable "firehose_s3_prefix" {
  description = "S3 key prefix for Firehose delivery streams. Set to null (default) for no prefix."
  type        = string
  default     = null
}

variable "firehose_s3_error_output_prefix" {
  description = "S3 key prefix for Firehose error output. Set to null (default) for no error prefix."
  type        = string
  default     = null
}

variable "firehose_sse_enabled" {
  description = "Enable server-side encryption on Firehose delivery streams with a customer-managed KMS key."
  type        = bool
  default     = false
}

variable "s3_kms_encryption_enabled" {
  description = "Enable S3 server-side encryption with the customer-managed KMS key (same key used for Firehose SSE). When false, S3 uses the AWS-managed S3 key."
  type        = bool
  default     = false
}

variable "kms_key_arn" {
  description = "ARN of an existing KMS key to use for Firehose SSE and S3 encryption. If not set and a key is needed (firehose_sse_enabled or s3_kms_encryption_enabled), a key is created automatically."
  type        = string
  default     = ""
}

variable "firehose_cloudwatch_logging_enabled" {
  description = "Enable CloudWatch logging for Firehose delivery streams. Creates log groups and grants logs:PutLogEvents permissions."
  type        = bool
  default     = false
}

variable "s3_bucket_key_enabled" {
  description = "Enable S3 bucket keys for server-side encryption to reduce KMS API costs. Set to false (default) to leave unchanged."
  type        = bool
  default     = false
}

variable "kms_base_policy" {
  description = "Base KMS key policy statements for the auto-created CMK. When null (default), a root-account kms:* statement is used. Only valid when the module creates the CMK (kms_key_arn is empty)."
  type = list(object({
    sid    = string
    effect = string
    principals = object({
      type        = string
      identifiers = list(string)
    })
    actions   = list(string)
    resources = list(string)
    conditions = optional(list(object({
      test     = string
      variable = string
      values   = list(string)
    })), [])
  }))
  default = null
}

variable "kms_extra_policies" {
  description = "Extra KMS key policy statements for the auto-created CMK. Only valid when the module creates the CMK (kms_key_arn is empty)."
  type        = any
  default     = []
}
