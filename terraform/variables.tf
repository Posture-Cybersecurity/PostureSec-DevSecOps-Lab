variable "aws_region" {
  description = "AWS region to deploy the EKS cluster"
  type        = string
  default     = "us-east-1"
}

variable "environment" {
  description = "Environment name (dev, staging, prod)"
  type        = string
  default     = "dev"
}

variable "cluster_name" {
  description = "Name of the EKS cluster"
  type        = string
  default     = "posturesec-eks"
}

variable "cluster_version" {
  description = "Kubernetes version for EKS"
  type        = string
  default     = "1.35" # 1.32 is in paid extended support since 2026-03-23; 1.35 is standard until 2027-03-27
}

variable "vpc_cidr" {
  description = "CIDR block for the VPC"
  type        = string
  default     = "10.0.0.0/16"
}

variable "admin_cidrs" {
  description = "CIDRs allowed to reach the public EKS API endpoint (lab operator egress). Never 0.0.0.0/0."
  type        = list(string)

  validation {
    condition     = length(var.admin_cidrs) > 0 && !contains(var.admin_cidrs, "0.0.0.0/0")
    error_message = "admin_cidrs must list specific operator CIDRs and must not contain 0.0.0.0/0."
  }
}

variable "allow_root_caller" {
  description = "Owner-authorised lab exception (INC-007, 2026-12-02): allow the account root user to run Terraform and be a cluster admin. Default false."
  type        = bool
  default     = false
}
