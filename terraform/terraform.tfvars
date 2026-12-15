aws_region      = "us-east-1"
environment     = "dev"
cluster_name    = "posturesec-eks"
cluster_version = "1.35"
vpc_cidr        = "10.0.0.0/16"
admin_cidrs     = ["168.253.117.168/32"] # lab operator egress, 2026-12-02
