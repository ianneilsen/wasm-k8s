# =============================================================================
# OpenFang K8s Node Infrastructure - Outputs
# =============================================================================

# -----------------------------------------------------------------------------
# VPC
# -----------------------------------------------------------------------------

output "vpc_id" {
  description = "ID of the VPC."
  value       = aws_vpc.main.id
}

output "vpc_cidr" {
  description = "CIDR block of the VPC."
  value       = aws_vpc.main.cidr_block
}

output "public_subnet_ids" {
  description = "IDs of the public subnets."
  value       = aws_subnet.public[*].id
}

output "private_subnet_ids" {
  description = "IDs of the private subnets (worker nodes are deployed here)."
  value       = aws_subnet.private[*].id
}

# -----------------------------------------------------------------------------
# Auto Scaling Group
# -----------------------------------------------------------------------------

output "asg_name" {
  description = "Name of the worker node Auto Scaling Group."
  value       = aws_autoscaling_group.worker_nodes.name
}

output "asg_arn" {
  description = "ARN of the worker node Auto Scaling Group."
  value       = aws_autoscaling_group.worker_nodes.arn
}

# -----------------------------------------------------------------------------
# Launch Template
# -----------------------------------------------------------------------------

output "launch_template_id" {
  description = "ID of the worker node launch template."
  value       = aws_launch_template.worker_nodes.id
}

output "launch_template_latest_version" {
  description = "Latest version of the worker node launch template."
  value       = aws_launch_template.worker_nodes.latest_version
}

# -----------------------------------------------------------------------------
# Security Groups
# -----------------------------------------------------------------------------

output "k8s_nodes_security_group_id" {
  description = "ID of the security group attached to K8s worker nodes."
  value       = aws_security_group.k8s_nodes.id
}

# -----------------------------------------------------------------------------
# IAM
# -----------------------------------------------------------------------------

output "k8s_node_role_arn" {
  description = "ARN of the IAM role attached to K8s worker nodes."
  value       = aws_iam_role.k8s_node.arn
}

output "k8s_node_instance_profile_arn" {
  description = "ARN of the IAM instance profile for K8s worker nodes."
  value       = aws_iam_instance_profile.k8s_node.arn
}

# -----------------------------------------------------------------------------
# AMI
# -----------------------------------------------------------------------------

output "ami_id" {
  description = "AMI ID used for worker nodes."
  value       = local.ami_id
}

# -----------------------------------------------------------------------------
# NAT Gateway
# -----------------------------------------------------------------------------

output "nat_gateway_public_ips" {
  description = "Public Elastic IP addresses of the NAT Gateways."
  value       = aws_eip.nat[*].public_ip
}
