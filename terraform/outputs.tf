output "cluster_name" {
  description = "EKS cluster name"
  value       = module.eks.cluster_name
}

output "cluster_endpoint" {
  description = "EKS cluster API endpoint"
  value       = module.eks.cluster_endpoint
}

output "cluster_certificate_authority" {
  description = "EKS cluster CA certificate (base64)"
  value       = module.eks.cluster_certificate_authority_data
  sensitive   = true
}

output "vpc_id" {
  description = "VPC ID"
  value       = module.vpc.vpc_id
}

output "region" {
  description = "AWS region"
  value       = var.aws_region
}

# Use this command to configure kubectl after apply:
# aws eks update-kubeconfig --region <region> --name <cluster_name>

# ---- INC-007 runtime secrets: ARNs only, never values ----
output "runtime_secret_arns" {
  description = "Secrets Manager ARNs (posture/<env>/*) consumed by External Secrets Operator"
  value       = { for k, s in aws_secretsmanager_secret.runtime : k => s.arn }
}

output "eso_reader_role_arn" {
  description = "IRSA role for the posturesec/posturesec-secrets-reader ServiceAccount"
  value       = aws_iam_role.eso_reader.arn
}

output "secrets_kms_key_arn" {
  description = "KMS key encrypting the runtime secrets"
  value       = aws_kms_key.secrets.arn
}
