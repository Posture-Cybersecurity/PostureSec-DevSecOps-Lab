# ==============================================================
# PostureSec War Room — dedicated EC2 host (INC-005 hosted lab)
# Reuses the account's default VPC/subnets/IGW for public access.
# ==============================================================

# ---- Networking: reuse the default VPC and its default public subnets ----
data "aws_vpc" "default" {
  default = true
}

data "aws_subnets" "default" {
  filter {
    name   = "vpc-id"
    values = [data.aws_vpc.default.id]
  }
  filter {
    name   = "default-for-az"
    values = ["true"]
  }
}

# ---- AMI: latest Ubuntu 22.04 LTS (Canonical), Docker-compatible ----
data "aws_ami" "ubuntu" {
  most_recent = true
  owners      = ["099720109477"] # Canonical

  filter {
    name   = "name"
    values = ["ubuntu/images/hvm-ssd/ubuntu-jammy-22.04-amd64-server-*"]
  }
  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }
}

# ---- Dedicated security group ----
# Public TCP/80 for lab testers; optional restricted SSH; no DB ports.
resource "aws_security_group" "warroom" {
  name        = "${var.name_prefix}-sg"
  description = "PostureSec War Room host: public HTTP, optional restricted SSH"
  vpc_id      = data.aws_vpc.default.id

  ingress {
    description = "Public HTTP for lab testers"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = [var.http_ingress_cidr]
  }

  # SSH only if a restricted CIDR is provided (never 0.0.0.0/0).
  dynamic "ingress" {
    for_each = var.ssh_ingress_cidr == "" ? [] : [var.ssh_ingress_cidr]
    content {
      description = "Restricted SSH"
      from_port   = 22
      to_port     = 22
      protocol    = "tcp"
      cidr_blocks = [ingress.value]
    }
  }

  egress {
    description = "All outbound (package/image pulls, updates)"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "${var.name_prefix}-sg"
  }
}

# ---- EC2 instance ----
resource "aws_instance" "warroom" {
  ami                         = data.aws_ami.ubuntu.id
  instance_type               = var.instance_type
  subnet_id                   = element(tolist(data.aws_subnets.default.ids), 0)
  vpc_security_group_ids      = [aws_security_group.warroom.id]
  associate_public_ip_address = true
  key_name                    = var.key_name

  # Seam for the IAM workstream: an instance profile attaches here without
  # reshaping this resource.
  iam_instance_profile = var.iam_instance_profile

  user_data = templatefile("${path.module}/user-data.sh", {
    app_repo_url     = var.app_repo_url
    app_compose_file = var.app_compose_file
  })

  root_block_device {
    volume_size = var.root_volume_size
    volume_type = "gp3"
    encrypted   = true
  }

  tags = {
    Name = "${var.name_prefix}-host"
  }
}
