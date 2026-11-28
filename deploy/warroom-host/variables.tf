variable "aws_region" {
  description = "AWS region to deploy the War Room host"
  type        = string
  default     = "us-east-1"
}

variable "environment" {
  description = "Environment name (dev, staging, prod)"
  type        = string
  default     = "dev"
}

variable "name_prefix" {
  description = "Prefix for resource names/tags"
  type        = string
  default     = "warroom"
}

variable "instance_type" {
  description = "EC2 instance type for the War Room host"
  type        = string
  default     = "t3.small"
}

variable "root_volume_size" {
  description = "Root EBS volume size in GiB"
  type        = number
  default     = 20
}

variable "http_ingress_cidr" {
  description = "CIDR allowed to reach the public HTTP (TCP/80) endpoint. Public lab access is 0.0.0.0/0."
  type        = string
  default     = "0.0.0.0/0"
}

variable "ssh_ingress_cidr" {
  description = "CIDR allowed to reach SSH (TCP/22). Leave empty to create no SSH rule. Must not be 0.0.0.0/0."
  type        = string
  default     = ""

  validation {
    condition     = var.ssh_ingress_cidr != "0.0.0.0/0"
    error_message = "SSH must not be exposed to 0.0.0.0/0. Set ssh_ingress_cidr to your own IP/CIDR, or leave it empty."
  }
}

variable "key_name" {
  description = "Optional existing EC2 key pair name for SSH access. null = no key."
  type        = string
  default     = null
}

variable "iam_instance_profile" {
  description = "Optional IAM instance profile name to attach. Left as the seam for the IAM workstream; null = none."
  type        = string
  default     = null
}

variable "app_repo_url" {
  description = "Optional git URL of the PostureSec repo. If set, user-data clones it and runs the hosted Compose stack on boot. Empty = install Docker only."
  type        = string
  default     = ""
}

variable "app_compose_file" {
  description = "Compose file to run from the cloned repo when app_repo_url is set."
  type        = string
  default     = "docker-compose.yml"
}
