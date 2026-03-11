# =============================================================================
# OpenFang K8s Node Infrastructure - Input Variables
# =============================================================================

# -----------------------------------------------------------------------------
# General
# -----------------------------------------------------------------------------

variable "environment" {
  type        = string
  description = "Deployment environment (e.g., dev, staging, prod)."
  default     = "dev"

  validation {
    condition     = contains(["dev", "staging", "prod"], var.environment)
    error_message = "Environment must be one of: dev, staging, prod."
  }
}

variable "cluster_name" {
  type        = string
  description = "Name of the Kubernetes cluster. Used for resource naming and tagging."

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{2,39}$", var.cluster_name))
    error_message = "Cluster name must be 3-40 lowercase alphanumeric characters or hyphens, starting with a letter."
  }
}

# -----------------------------------------------------------------------------
# AWS
# -----------------------------------------------------------------------------

variable "aws_region" {
  type        = string
  description = "AWS region for all resources."
  default     = "us-east-1"
}

variable "az_count" {
  type        = number
  description = "Number of availability zones to use for subnets."
  default     = 3

  validation {
    condition     = var.az_count >= 2 && var.az_count <= 6
    error_message = "AZ count must be between 2 and 6."
  }
}

# -----------------------------------------------------------------------------
# Networking
# -----------------------------------------------------------------------------

variable "vpc_cidr" {
  type        = string
  description = "CIDR block for the VPC."
  default     = "10.0.0.0/16"
}

variable "public_subnet_cidrs" {
  type        = list(string)
  description = "CIDR blocks for public subnets (one per AZ). Must be within the VPC CIDR."
  default     = ["10.0.1.0/24", "10.0.2.0/24", "10.0.3.0/24"]
}

variable "private_subnet_cidrs" {
  type        = list(string)
  description = "CIDR blocks for private subnets (one per AZ). Must be within the VPC CIDR."
  default     = ["10.0.10.0/24", "10.0.11.0/24", "10.0.12.0/24"]
}

# -----------------------------------------------------------------------------
# Compute
# -----------------------------------------------------------------------------

variable "ami_id" {
  type        = string
  description = "AMI ID of the OpenFang K8s node image built by Packer. Leave empty to auto-discover the latest."
  default     = ""
}

variable "instance_type" {
  type        = string
  description = "EC2 instance type for worker nodes."
  default     = "t3.large"
}

variable "key_pair_name" {
  type        = string
  description = "Name of the EC2 key pair for SSH access to worker nodes."
}

variable "root_volume_size_gb" {
  type        = number
  description = "Size of the root EBS volume in GiB."
  default     = 50

  validation {
    condition     = var.root_volume_size_gb >= 30
    error_message = "Root volume must be at least 30 GiB."
  }
}

variable "enable_detailed_monitoring" {
  type        = bool
  description = "Enable detailed CloudWatch monitoring for EC2 instances."
  default     = true
}

# -----------------------------------------------------------------------------
# Auto Scaling
# -----------------------------------------------------------------------------

variable "desired_node_count" {
  type        = number
  description = "Desired number of worker nodes."
  default     = 3
}

variable "min_node_count" {
  type        = number
  description = "Minimum number of worker nodes in the Auto Scaling Group."
  default     = 1
}

variable "max_node_count" {
  type        = number
  description = "Maximum number of worker nodes in the Auto Scaling Group."
  default     = 10
}

# -----------------------------------------------------------------------------
# Kubernetes Cluster Join
# -----------------------------------------------------------------------------

variable "k8s_api_endpoint" {
  type        = string
  description = "Kubernetes API server endpoint (e.g., 'api.mycluster.example.com:6443'). Leave empty to skip automatic join."
  default     = ""
}

variable "k8s_join_token" {
  type        = string
  description = "Bootstrap token for kubeadm join. Leave empty to skip automatic join."
  default     = ""
  sensitive   = true
}

variable "k8s_ca_cert_hash" {
  type        = string
  description = "CA certificate hash for kubeadm join verification (sha256:<hash>). Leave empty to skip automatic join."
  default     = ""
}

# -----------------------------------------------------------------------------
# Access Control
# -----------------------------------------------------------------------------

variable "allowed_ssh_cidrs" {
  type        = list(string)
  description = "CIDR blocks allowed to SSH into worker nodes (via bastion or direct). Use sparingly."
  default     = []
}
