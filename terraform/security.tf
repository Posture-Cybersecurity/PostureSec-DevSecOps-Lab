# ==============================================================
# INC-007 lab hardening (owner-approved scope, 2026-12-02):
#   - CMK for worker-node EBS volumes (wired into the launch template)
#   - CMK for logs: EKS control-plane log group + CloudTrail
#   - CloudTrail: multi-region management events, validated, KMS, private bucket
#   - GuardDuty in us-east-1
#   - workload permissions boundary on every role Terraform creates
# ==============================================================

locals {
  account_id        = data.aws_caller_identity.current.account_id
  partition         = data.aws_partition.current.partition
  deployer_role_arn = "arn:${local.partition}:iam::${local.account_id}:role/posturesec-tf-deployer-lab"
  cluster_admins = merge(
    { deployer = local.deployer_role_arn },
    var.allow_root_caller ? { root = "arn:${local.partition}:iam::${local.account_id}:root" } : {}
  )
  trail_name   = "posturesec-${var.environment}-trail"
  trail_arn    = "arn:${local.partition}:cloudtrail:${var.aws_region}:${local.account_id}:trail/${local.trail_name}"
  trail_bucket = "posturesec-cloudtrail-${local.account_id}"
  # Built as strings (not from resources) so the KMS key policy can name them without a cycle.
  trail_log_group     = "/aws/cloudtrail/${local.trail_name}"
  trail_log_group_arn = "arn:${local.partition}:logs:${var.aws_region}:${local.account_id}:log-group:${local.trail_log_group}"
  access_log_bucket   = "posturesec-s3-access-logs-${local.account_id}"
  # Key ARNs built from the key POLICY resources so consumers wait for the policy.
  # aws_kms_key_policy.key_id reads back as the bare key id, and CloudWatch Logs
  # rejects a bare id ("KMS Key Id could not be found"), hence the full ARN.
  kms_key_arn_prefix = "arn:${local.partition}:kms:${var.aws_region}:${local.account_id}:key/"
  ebs_kms_key_arn    = "${local.kms_key_arn_prefix}${aws_kms_key_policy.ebs.key_id}"
  logs_kms_key_arn   = "${local.kms_key_arn_prefix}${aws_kms_key_policy.logs.key_id}"
}

# Managed OUTSIDE Terraform (deploy/iam/workload-boundary.json) so the deployer
# cannot widen the boundary it is forced to attach.
data "aws_iam_policy" "workload_boundary" {
  name = "posturesec-workload-boundary"
}

data "aws_iam_role" "autoscaling_slr" {
  name = "AWSServiceRoleForAutoScaling"
}

# ---------------- KMS: worker EBS volumes ----------------
resource "aws_kms_key" "ebs" {
  description             = "PostureSec ${var.environment} EKS worker EBS volumes"
  enable_key_rotation     = true
  deletion_window_in_days = 30
}

data "aws_iam_policy_document" "ebs_kms" {
  statement {
    sid       = "AccountAdministration"
    actions   = ["kms:*"]
    resources = [aws_kms_key.ebs.arn]
    principals {
      type        = "AWS"
      identifiers = ["arn:${local.partition}:iam::${local.account_id}:root"]
    }
  }
  # EC2 Auto Scaling launches the node instances, so its service-linked role
  # must be able to use the key and create grants for the attached volumes.
  statement {
    sid       = "AutoScalingUseKey"
    actions   = ["kms:Encrypt", "kms:Decrypt", "kms:ReEncrypt*", "kms:GenerateDataKey*", "kms:DescribeKey"]
    resources = [aws_kms_key.ebs.arn]
    principals {
      type        = "AWS"
      identifiers = [data.aws_iam_role.autoscaling_slr.arn]
    }
  }
  statement {
    sid       = "AutoScalingGrantsForAwsResources"
    actions   = ["kms:CreateGrant"]
    resources = [aws_kms_key.ebs.arn]
    principals {
      type        = "AWS"
      identifiers = [data.aws_iam_role.autoscaling_slr.arn]
    }
    condition {
      test     = "Bool"
      variable = "kms:GrantIsForAWSResource"
      values   = ["true"]
    }
  }
}

resource "aws_kms_key_policy" "ebs" {
  key_id = aws_kms_key.ebs.key_id
  policy = data.aws_iam_policy_document.ebs_kms.json
}

resource "aws_kms_alias" "ebs" {
  name          = "alias/posture/${var.environment}/ebs"
  target_key_id = aws_kms_key.ebs.key_id
}

# ---------------- KMS: logs (EKS control plane + CloudTrail) ----------------
resource "aws_kms_key" "logs" {
  description             = "PostureSec ${var.environment} logs (EKS control plane, CloudTrail)"
  enable_key_rotation     = true
  deletion_window_in_days = 30
}

data "aws_iam_policy_document" "logs_kms" {
  statement {
    sid       = "AccountAdministration"
    actions   = ["kms:*"]
    resources = [aws_kms_key.logs.arn]
    principals {
      type        = "AWS"
      identifiers = ["arn:${local.partition}:iam::${local.account_id}:root"]
    }
  }
  statement {
    sid       = "CloudWatchLogsEksLogGroup"
    actions   = ["kms:Encrypt*", "kms:Decrypt*", "kms:ReEncrypt*", "kms:GenerateDataKey*", "kms:Describe*"]
    resources = [aws_kms_key.logs.arn]
    principals {
      type        = "Service"
      identifiers = ["logs.${var.aws_region}.amazonaws.com"]
    }
    condition {
      test     = "ArnEquals"
      variable = "kms:EncryptionContext:aws:logs:arn"
      values = [
        "arn:${local.partition}:logs:${var.aws_region}:${local.account_id}:log-group:/aws/eks/${var.cluster_name}/cluster",
        local.trail_log_group_arn,
      ]
    }
  }
  # CloudTrail publishes to the KMS-encrypted SNS topic below.
  statement {
    sid       = "CloudTrailSnsTopic"
    actions   = ["kms:GenerateDataKey*", "kms:Decrypt"]
    resources = [aws_kms_key.logs.arn]
    principals {
      type        = "Service"
      identifiers = ["cloudtrail.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceArn"
      values   = [local.trail_arn]
    }
  }
  statement {
    sid       = "CloudTrailEncryptLogs"
    actions   = ["kms:GenerateDataKey*"]
    resources = [aws_kms_key.logs.arn]
    principals {
      type        = "Service"
      identifiers = ["cloudtrail.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceArn"
      values   = [local.trail_arn]
    }
    condition {
      test     = "StringLike"
      variable = "kms:EncryptionContext:aws:cloudtrail:arn"
      values   = ["arn:${local.partition}:cloudtrail:*:${local.account_id}:trail/*"]
    }
  }
  statement {
    sid       = "CloudTrailDescribeKey"
    actions   = ["kms:DescribeKey"]
    resources = [aws_kms_key.logs.arn]
    principals {
      type        = "Service"
      identifiers = ["cloudtrail.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceArn"
      values   = [local.trail_arn]
    }
  }
}

resource "aws_kms_key_policy" "logs" {
  key_id = aws_kms_key.logs.key_id
  policy = data.aws_iam_policy_document.logs_kms.json
}

resource "aws_kms_alias" "logs" {
  name          = "alias/posture/${var.environment}/logs"
  target_key_id = aws_kms_key.logs.key_id
}

# ---------------- CloudTrail ----------------
resource "aws_s3_bucket" "trail" {
  #checkov:skip=CKV_AWS_144:Owner-approved exception E-1 (2026-12-08) - single-region lab, no cross-region replica
  bucket = local.trail_bucket
}

resource "aws_s3_bucket_logging" "trail" {
  bucket        = aws_s3_bucket.trail.id
  target_bucket = aws_s3_bucket.access_logs.id
  target_prefix = "cloudtrail-bucket/"

  depends_on = [aws_s3_bucket_policy.access_logs]
}

# Object-level events go to EventBridge (no consumer yet; rules can be added without touching the bucket).
resource "aws_s3_bucket_notification" "trail" {
  bucket      = aws_s3_bucket.trail.id
  eventbridge = true
}

resource "aws_s3_bucket_public_access_block" "trail" {
  bucket                  = aws_s3_bucket.trail.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "trail" {
  bucket = aws_s3_bucket.trail.id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_versioning" "trail" {
  bucket = aws_s3_bucket.trail.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "trail" {
  bucket = aws_s3_bucket.trail.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = "aws:kms"
      kms_master_key_id = aws_kms_key.logs.arn
    }
    bucket_key_enabled = true
  }
}

# Lab retention: 365 days, older noncurrent versions removed after 30 days.
resource "aws_s3_bucket_lifecycle_configuration" "trail" {
  bucket = aws_s3_bucket.trail.id
  rule {
    id     = "retention"
    status = "Enabled"
    filter {}
    expiration {
      days = 365
    }
    noncurrent_version_expiration {
      noncurrent_days = 30
    }
    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }
}

data "aws_iam_policy_document" "trail_bucket" {
  statement {
    sid       = "CloudTrailAclCheck"
    actions   = ["s3:GetBucketAcl"]
    resources = [aws_s3_bucket.trail.arn]
    principals {
      type        = "Service"
      identifiers = ["cloudtrail.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceArn"
      values   = [local.trail_arn]
    }
  }
  statement {
    sid       = "CloudTrailWrite"
    actions   = ["s3:PutObject"]
    resources = ["${aws_s3_bucket.trail.arn}/AWSLogs/${local.account_id}/*"]
    principals {
      type        = "Service"
      identifiers = ["cloudtrail.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceArn"
      values   = [local.trail_arn]
    }
  }
  statement {
    sid       = "DenyInsecureTransport"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [aws_s3_bucket.trail.arn, "${aws_s3_bucket.trail.arn}/*"]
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
}

resource "aws_s3_bucket_policy" "trail" {
  bucket = aws_s3_bucket.trail.id
  policy = data.aws_iam_policy_document.trail_bucket.json

  depends_on = [aws_s3_bucket_public_access_block.trail]
}

resource "aws_cloudtrail" "this" {
  name                          = local.trail_name
  s3_bucket_name                = aws_s3_bucket.trail.id
  is_multi_region_trail         = true
  include_global_service_events = true
  enable_log_file_validation    = true
  kms_key_id                    = aws_kms_key.logs.arn
  cloud_watch_logs_group_arn    = "${aws_cloudwatch_log_group.trail.arn}:*"
  cloud_watch_logs_role_arn     = aws_iam_role.trail_logs.arn
  sns_topic_name                = aws_sns_topic.trail.arn

  depends_on = [
    aws_s3_bucket_policy.trail,
    aws_kms_key_policy.logs,
    aws_iam_role_policy.trail_logs,
    aws_sns_topic_policy.trail,
  ]
}

# ---- CloudTrail -> CloudWatch Logs ----
resource "aws_cloudwatch_log_group" "trail" {
  name              = local.trail_log_group
  retention_in_days = 365
  kms_key_id        = local.logs_kms_key_arn
}

data "aws_iam_policy_document" "trail_logs_trust" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["cloudtrail.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceArn"
      values   = [local.trail_arn]
    }
  }
}

resource "aws_iam_role" "trail_logs" {
  name                 = "posturesec-${var.environment}-trail-logs"
  assume_role_policy   = data.aws_iam_policy_document.trail_logs_trust.json
  permissions_boundary = data.aws_iam_policy.workload_boundary.arn
}

data "aws_iam_policy_document" "trail_logs" {
  statement {
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.trail.arn}:log-stream:*"]
  }
}

resource "aws_iam_role_policy" "trail_logs" {
  name   = "cloudtrail-to-cloudwatch-logs"
  role   = aws_iam_role.trail_logs.id
  policy = data.aws_iam_policy_document.trail_logs.json
}

# ---- CloudTrail -> SNS (log-file delivery notifications) ----
resource "aws_sns_topic" "trail" {
  name              = "posturesec-${var.environment}-trail"
  kms_master_key_id = local.logs_kms_key_arn
}

data "aws_iam_policy_document" "trail_topic" {
  statement {
    sid       = "CloudTrailPublish"
    actions   = ["sns:Publish"]
    resources = [aws_sns_topic.trail.arn]
    principals {
      type        = "Service"
      identifiers = ["cloudtrail.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceArn"
      values   = [local.trail_arn]
    }
  }
}

resource "aws_sns_topic_policy" "trail" {
  arn    = aws_sns_topic.trail.arn
  policy = data.aws_iam_policy_document.trail_topic.json
}

# ---- S3 server access logs for the trail bucket ----
# Access-log targets only support SSE-S3 default encryption, not SSE-KMS.
resource "aws_s3_bucket" "access_logs" {
  #checkov:skip=CKV_AWS_144:Owner-approved exception E-1 (2026-12-08) - single-region lab, no cross-region replica
  #checkov:skip=CKV_AWS_145:Owner-approved exception E-2 (2026-12-08) - AWS allows only SSE-S3 on server-access-log targets
  bucket = local.access_log_bucket
}

resource "aws_s3_bucket_public_access_block" "access_logs" {
  bucket                  = aws_s3_bucket.access_logs.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "access_logs" {
  bucket = aws_s3_bucket.access_logs.id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_versioning" "access_logs" {
  bucket = aws_s3_bucket.access_logs.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "access_logs" {
  bucket = aws_s3_bucket.access_logs.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "access_logs" {
  bucket = aws_s3_bucket.access_logs.id
  rule {
    id     = "retention"
    status = "Enabled"
    filter {}
    expiration {
      days = 365
    }
    noncurrent_version_expiration {
      noncurrent_days = 30
    }
    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }
}

resource "aws_s3_bucket_notification" "access_logs" {
  bucket      = aws_s3_bucket.access_logs.id
  eventbridge = true
}

data "aws_iam_policy_document" "access_logs" {
  statement {
    sid       = "S3ServerAccessLogsFromTrailBucket"
    actions   = ["s3:PutObject"]
    resources = ["${aws_s3_bucket.access_logs.arn}/cloudtrail-bucket/*"]
    principals {
      type        = "Service"
      identifiers = ["logging.s3.amazonaws.com"]
    }
    condition {
      test     = "ArnLike"
      variable = "aws:SourceArn"
      values   = [aws_s3_bucket.trail.arn]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account_id]
    }
  }
  statement {
    sid       = "DenyInsecureTransport"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [aws_s3_bucket.access_logs.arn, "${aws_s3_bucket.access_logs.arn}/*"]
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
}

resource "aws_s3_bucket_policy" "access_logs" {
  bucket = aws_s3_bucket.access_logs.id
  policy = data.aws_iam_policy_document.access_logs.json

  depends_on = [aws_s3_bucket_public_access_block.access_logs]
}

# ---------------- GuardDuty (us-east-1) ----------------
resource "aws_guardduty_detector" "this" {
  #checkov:skip=CKV2_AWS_3:Owner-approved exception E-4 (2026-12-08) - account is not in an AWS Organization; regional detector enabled
  enable                       = true
  finding_publishing_frequency = "SIX_HOURS"
}

# Explicit protection plans: the ones that matter for this lab on, the
# per-GB/per-vCPU extras off (cost; no RDS/Lambda here).
resource "aws_guardduty_detector_feature" "this" {
  for_each = {
    EKS_AUDIT_LOGS         = "ENABLED"
    S3_DATA_EVENTS         = "ENABLED"
    EBS_MALWARE_PROTECTION = "DISABLED"
    RDS_LOGIN_EVENTS       = "DISABLED"
    LAMBDA_NETWORK_LOGS    = "DISABLED"
    RUNTIME_MONITORING     = "DISABLED"
  }
  detector_id = aws_guardduty_detector.this.id
  name        = each.key
  status      = each.value

  # GuardDuty reports sub-features (e.g. RDS_DATA_RISK, *_AGENT_MANAGEMENT) under the
  # disabled plans; some names are not accepted by provider 5.100, and the ForceNew
  # diff would replace the feature on every plan. The parent status governs.
  # shortcut: sub-features unmanaged; manage them explicitly if a plan is ever enabled.
  lifecycle {
    ignore_changes = [additional_configuration]
  }
}
