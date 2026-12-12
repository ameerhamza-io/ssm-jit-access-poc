variable "name" { type = string }
variable "account_id" { type = string }
variable "region" { type = string }
variable "log_transition_days" { type = number }
variable "log_expiration_days" { type = number }

# ---------------------------------------------------------------------------
# KMS customer managed key
#  - encrypts the audit bucket (SSE-KMS)
#  - encrypts Session Manager session data
#  - encrypts RDP recordings while they are processed
#  - encrypts the Windows demo password (SSM SecureString)
# The JIT tag below is REQUIRED for keys used by just-in-time node access.
# ---------------------------------------------------------------------------
data "aws_iam_policy_document" "kms" {
  statement {
    sid       = "EnableIAMPolicies"
    actions   = ["kms:*"]
    resources = ["*"]
    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${var.account_id}:root"]
    }
  }

  # RDP recording service writes to the SSE-KMS bucket.
  statement {
    sid       = "AllowSsmGuiConnectViaS3"
    actions   = ["kms:GenerateDataKey*", "kms:Decrypt"]
    resources = ["*"]
    principals {
      type        = "Service"
      identifiers = ["ssm-guiconnect.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [var.account_id]
    }
    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values   = ["s3.${var.region}.amazonaws.com"]
    }
  }
}

resource "aws_kms_key" "this" {
  description             = "${var.name} - SSM JIT demo (sessions, recordings, audit bucket)"
  enable_key_rotation     = true
  deletion_window_in_days = 7
  policy                  = data.aws_iam_policy_document.kms.json

  tags = {
    Name                                      = "${var.name}-key"
    SystemsManagerJustInTimeNodeAccessManaged = "true"
  }
}

resource "aws_kms_alias" "this" {
  name          = "alias/${var.name}"
  target_key_id = aws_kms_key.this.key_id
}

# ---------------------------------------------------------------------------
# Audit bucket: Linux session logs + Windows RDP recordings
# ---------------------------------------------------------------------------
resource "aws_s3_bucket" "audit" {
  bucket        = "${var.name}-audit-${var.account_id}-${var.region}"
  force_destroy = true # demo only: lets `terraform destroy` remove logs/recordings
}

resource "aws_s3_bucket_ownership_controls" "audit" {
  bucket = aws_s3_bucket.audit.id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_public_access_block" "audit" {
  bucket                  = aws_s3_bucket.audit.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_versioning" "audit" {
  bucket = aws_s3_bucket.audit.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "audit" {
  bucket = aws_s3_bucket.audit.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = "aws:kms"
      kms_master_key_id = aws_kms_key.this.arn
    }
    bucket_key_enabled = true
  }
}

# Logs and recordings -> Glacier Instant Retrieval after N days, deleted after M days.
# (The RDP recording API only takes a bucket, not a prefix, so the rule covers the whole bucket.)
# Note: by default S3 does not transition objects smaller than 128 KB.
resource "aws_s3_bucket_lifecycle_configuration" "audit" {
  bucket = aws_s3_bucket.audit.id

  rule {
    id     = "archive-then-expire-session-evidence"
    status = "Enabled"

    filter {}

    transition {
      days          = var.log_transition_days
      storage_class = "GLACIER_IR"
    }

    expiration {
      days = var.log_expiration_days
    }

    noncurrent_version_expiration {
      noncurrent_days = 30
    }

    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }

  depends_on = [aws_s3_bucket_versioning.audit]
}

data "aws_iam_policy_document" "audit" {
  statement {
    sid       = "DenyInsecureTransport"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [aws_s3_bucket.audit.arn, "${aws_s3_bucket.audit.arn}/*"]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }

  # Fleet Manager / JIT RDP recording uploads.
  statement {
    sid       = "AllowSsmGuiConnectRecordings"
    actions   = ["s3:PutObject"]
    resources = [aws_s3_bucket.audit.arn, "${aws_s3_bucket.audit.arn}/*"]
    principals {
      type        = "Service"
      identifiers = ["ssm-guiconnect.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [var.account_id]
    }
  }
}

resource "aws_s3_bucket_policy" "audit" {
  bucket     = aws_s3_bucket.audit.id
  policy     = data.aws_iam_policy_document.audit.json
  depends_on = [aws_s3_bucket_public_access_block.audit]
}

output "kms_key_arn" { value = aws_kms_key.this.arn }
output "kms_key_id" { value = aws_kms_key.this.key_id }
output "bucket_name" { value = aws_s3_bucket.audit.bucket }
output "bucket_arn" { value = aws_s3_bucket.audit.arn }
