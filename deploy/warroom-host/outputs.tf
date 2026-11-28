output "instance_id" {
  description = "EC2 instance ID of the War Room host"
  value       = aws_instance.warroom.id
}

output "public_ip" {
  description = "Public IP of the War Room host"
  value       = aws_instance.warroom.public_ip
}

output "public_dns" {
  description = "Public DNS name of the War Room host"
  value       = aws_instance.warroom.public_dns
}

output "application_url" {
  description = "HTTP URL for the hosted War Room lab"
  value       = "http://${aws_instance.warroom.public_ip}"
}

output "security_group_id" {
  description = "ID of the dedicated security group"
  value       = aws_security_group.warroom.id
}

output "region" {
  description = "AWS region"
  value       = var.aws_region
}
