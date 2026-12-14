terraform {
  required_version = ">= 1.5.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }

  backend "s3" {
    bucket         = "crashtestmax"
    key            = "eks/terraform.tfstate"
    region         = "eu-west-2"
    dynamodb_table = "posturesec-tf-max-lock"
    encrypt        = true
  }
}

provider "aws" {
  region = var.aws_region

  default_tags {
    tags = {
      Project     = "PostureSec"
      Environment = var.environment
      ManagedBy   = "Terraform"
    }
  }
}
