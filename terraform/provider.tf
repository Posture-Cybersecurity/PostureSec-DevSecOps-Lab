terraform {
  required_version = ">= 1.10.0" # S3-native state locking (use_lockfile)

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }

  # Remote state in the permanent lab account 955685857950 (owner decision,
  # 2026-12-02; 637551066935 is unreachable). Same bucket/key as demo/dso-704 and
  # feature/sprint-7-hands-on, so the existing state history is preserved.
  # S3-native locking replaces the deprecated DynamoDB lock table.
  backend "s3" {
    bucket       = "posturesec-tfstate-955685857950"
    key          = "eks/terraform.tfstate"
    region       = "us-east-1"
    use_lockfile = true
    encrypt      = true
  }
}

provider "aws" {
  region = var.aws_region

  # Safety guard: refuse to plan/apply against any other account.
  allowed_account_ids = ["955685857950"]

  default_tags {
    tags = {
      Project     = "PostureSec"
      Environment = var.environment
      ManagedBy   = "Terraform"
    }
  }
}
