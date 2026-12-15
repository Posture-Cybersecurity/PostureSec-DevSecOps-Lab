# ==============================================================
# INC-007 — runtime secrets: AWS Secrets Manager + KMS + IRSA for
# External Secrets Operator (ESO).
#
# Terraform creates the secret CONTAINERS only. Values are written
# out-of-band (`aws secretsmanager put-secret-value`, see
# docs/warroom/INC-007-SECRETS-MANAGER-EKS.md), so no plaintext ever
# enters Terraform config, plan or state. Consumers get ARNs.
#
# Identity: IRSA, reusing the cluster's existing OIDC provider (same
# pattern as the EBS CSI role in main.tf). ESO assumes this role with
# a token for the dedicated posturesec/posturesec-secrets-reader
# ServiceAccount, so only that namespace's SecretStore can read these
# secrets — the ESO controller itself holds no AWS permissions.
# ==============================================================

# Guard: plan/apply only as the deployer role, never root or a personal user.
data "aws_caller_identity" "current" {
  lifecycle {
    postcondition {
      condition     = can(regex(":assumed-role/posturesec-tf-deployer-lab/", self.arn)) || (var.allow_root_caller && self.arn == "arn:aws:iam::${self.account_id}:root")
      error_message = "Run Terraform as the posturesec-tf-deployer-lab role (docs/warroom/INC-007-SECRETS-MANAGER-EKS.md section 9). Root only with the owner-authorised -var allow_root_caller=true."
    }
  }
}

locals {
  secrets_prefix = "posture/${var.environment}"
  eso_namespace  = "posturesec"
  eso_reader_sa  = "posturesec-secrets-reader"
  runtime_secrets = {
    database = "PostgreSQL credentials for the posturesec backend/db (keys: POSTGRES_USER, POSTGRES_PASSWORD, POSTGRES_DB)"
    ghcr     = "GHCR image-PULL credential, read:packages only (keys: username, token). Never the CI publish token."
  }
}

# ---- KMS: customer-managed key for the runtime secrets ----
# Key policy = the AWS default (account root administers, IAM decides who),
# scoped to this key's ARN. Decrypt is granted only in the ESO reader's
# identity policy below, and only via Secrets Manager.
resource "aws_kms_key" "secrets" {
  description             = "PostureSec ${var.environment} runtime secrets (Secrets Manager)"
  enable_key_rotation     = true
  deletion_window_in_days = 30
}

data "aws_iam_policy_document" "secrets_kms" {
  statement {
    sid       = "AccountAdministration"
    effect    = "Allow"
    actions   = ["kms:*"]
    resources = [aws_kms_key.secrets.arn]
    principals {
      type        = "AWS"
      identifiers = ["arn:${data.aws_partition.current.partition}:iam::${data.aws_caller_identity.current.account_id}:root"]
    }
  }
}

resource "aws_kms_key_policy" "secrets" {
  key_id = aws_kms_key.secrets.id
  policy = data.aws_iam_policy_document.secrets_kms.json
}

resource "aws_kms_alias" "secrets" {
  name          = "alias/posture/${var.environment}/secrets"
  target_key_id = aws_kms_key.secrets.key_id
}

# ---- Secret containers (no aws_secretsmanager_secret_version on purpose) ----
resource "aws_secretsmanager_secret" "runtime" {
  #checkov:skip=CKV2_AWS_57:Owner-approved exception E-3 (2026-12-08) - GitHub has no PAT-minting API; DB rotation is a manual runbook step
  for_each = local.runtime_secrets

  name                    = "${local.secrets_prefix}/${each.key}"
  description             = each.value
  kms_key_id              = aws_kms_key.secrets.arn
  recovery_window_in_days = 7
}

# ---- IRSA role assumed by ESO for the reader ServiceAccount ----
data "aws_iam_policy_document" "eso_reader_assume" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [module.eks.oidc_provider_arn]
    }

    condition {
      test     = "StringEquals"
      variable = "${module.eks.oidc_provider}:aud"
      values   = ["sts.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "${module.eks.oidc_provider}:sub"
      values   = ["system:serviceaccount:${local.eso_namespace}:${local.eso_reader_sa}"]
    }
  }
}

resource "aws_iam_role" "eso_reader" {
  name                 = "${var.cluster_name}-eso-reader"
  description          = "IRSA role: ESO reads ${local.secrets_prefix}/* for namespace ${local.eso_namespace}"
  assume_role_policy   = data.aws_iam_policy_document.eso_reader_assume.json
  permissions_boundary = data.aws_iam_policy.workload_boundary.arn
}

data "aws_iam_policy_document" "eso_reader" {
  # Read-only, and only the named secrets (no wildcard over the account).
  statement {
    sid       = "ReadRuntimeSecrets"
    effect    = "Allow"
    actions   = ["secretsmanager:GetSecretValue", "secretsmanager:DescribeSecret"]
    resources = [for s in aws_secretsmanager_secret.runtime : s.arn]
  }

  statement {
    sid       = "DecryptViaSecretsManager"
    effect    = "Allow"
    actions   = ["kms:Decrypt"]
    resources = [aws_kms_key.secrets.arn]
    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values   = ["secretsmanager.${var.aws_region}.amazonaws.com"]
    }
  }
}

resource "aws_iam_role_policy" "eso_reader" {
  name   = "read-${replace(local.secrets_prefix, "/", "-")}-secrets"
  role   = aws_iam_role.eso_reader.id
  policy = data.aws_iam_policy_document.eso_reader.json
}
