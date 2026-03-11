# =============================================================================
# OpenFang K8s Node Infrastructure - Main Configuration
# =============================================================================
# Deploys Kubernetes worker nodes built from the OpenFang AMI into a VPC with
# proper networking, security groups, IAM roles, and Auto Scaling.
#
# Usage:
#   terraform init
#   terraform plan -var-file="terraform.tfvars"
#   terraform apply -var-file="terraform.tfvars"
# =============================================================================

# -----------------------------------------------------------------------------
# Data Sources
# -----------------------------------------------------------------------------

data "aws_availability_zones" "available" {
  state = "available"
  filter {
    name   = "opt-in-status"
    values = ["opt-in-not-required"]
  }
}

data "aws_caller_identity" "current" {}

data "aws_region" "current" {}

# Look up the latest OpenFang AMI if no explicit AMI ID is provided
data "aws_ami" "openfang_node" {
  count       = var.ami_id == "" ? 1 : 0
  most_recent = true

  filter {
    name   = "name"
    values = ["openfang-k8s-node-*"]
  }

  filter {
    name   = "state"
    values = ["available"]
  }

  owners = ["self"]
}

# -----------------------------------------------------------------------------
# Locals
# -----------------------------------------------------------------------------

locals {
  ami_id = var.ami_id != "" ? var.ami_id : data.aws_ami.openfang_node[0].id

  common_tags = {
    Project     = "openfang"
    Environment = var.environment
    Cluster     = var.cluster_name
    ManagedBy   = "terraform"
  }

  # Use the first N availability zones based on subnet count
  azs = slice(data.aws_availability_zones.available.names, 0, min(length(data.aws_availability_zones.available.names), var.az_count))
}

# -----------------------------------------------------------------------------
# Launch Template
# -----------------------------------------------------------------------------

resource "aws_launch_template" "worker_nodes" {
  name_prefix   = "${var.cluster_name}-worker-"
  image_id      = local.ami_id
  instance_type = var.instance_type
  key_name      = var.key_pair_name

  iam_instance_profile {
    arn = aws_iam_instance_profile.k8s_node.arn
  }

  vpc_security_group_ids = [
    aws_security_group.k8s_nodes.id,
  ]

  # Enable detailed monitoring for production visibility
  monitoring {
    enabled = var.enable_detailed_monitoring
  }

  # EBS-optimized by default on supported instance types
  ebs_optimized = true

  # Root volume configuration
  block_device_mappings {
    device_name = "/dev/sda1"
    ebs {
      volume_size           = var.root_volume_size_gb
      volume_type           = "gp3"
      iops                  = 3000
      throughput            = 125
      encrypted             = true
      delete_on_termination = true
    }
  }

  # Instance metadata options (IMDSv2 required for security)
  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required" # Enforce IMDSv2
    http_put_response_hop_limit = 2          # Required for containers
    instance_metadata_tags      = "enabled"
  }

  # User data script to bootstrap the node into the K8s cluster
  user_data = base64encode(templatefile("${path.module}/templates/user-data.sh.tpl", {
    cluster_name         = var.cluster_name
    k8s_api_endpoint     = var.k8s_api_endpoint
    k8s_join_token       = var.k8s_join_token
    k8s_ca_cert_hash     = var.k8s_ca_cert_hash
    node_labels          = "openfang.io/wasm-capable=true,openfang.io/agent=openfang,node-role.kubernetes.io/worker="
    node_taints          = ""
    environment          = var.environment
  }))

  tag_specifications {
    resource_type = "instance"
    tags = merge(local.common_tags, {
      Name = "${var.cluster_name}-worker"
      Role = "k8s-worker"
    })
  }

  tag_specifications {
    resource_type = "volume"
    tags = merge(local.common_tags, {
      Name = "${var.cluster_name}-worker-vol"
    })
  }

  tags = merge(local.common_tags, {
    Name = "${var.cluster_name}-launch-template"
  })

  lifecycle {
    create_before_destroy = true
  }
}

# -----------------------------------------------------------------------------
# Auto Scaling Group
# -----------------------------------------------------------------------------

resource "aws_autoscaling_group" "worker_nodes" {
  name_prefix         = "${var.cluster_name}-workers-"
  desired_capacity    = var.desired_node_count
  min_size            = var.min_node_count
  max_size            = var.max_node_count
  vpc_zone_identifier = aws_subnet.private[*].id

  # Health check configuration
  health_check_type         = "EC2"
  health_check_grace_period = 300

  launch_template {
    id      = aws_launch_template.worker_nodes.id
    version = "$Latest"
  }

  # Instance refresh for rolling updates
  instance_refresh {
    strategy = "Rolling"
    preferences {
      min_healthy_percentage = 75
      instance_warmup        = 300
    }
  }

  # Tags propagated to instances
  dynamic "tag" {
    for_each = merge(local.common_tags, {
      Name                                            = "${var.cluster_name}-worker"
      "kubernetes.io/cluster/${var.cluster_name}"     = "owned"
      "k8s.io/cluster-autoscaler/enabled"             = "true"
      "k8s.io/cluster-autoscaler/${var.cluster_name}" = "owned"
    })
    content {
      key                 = tag.key
      value               = tag.value
      propagate_at_launch = true
    }
  }

  lifecycle {
    create_before_destroy = true
    ignore_changes        = [desired_capacity] # Allow cluster autoscaler to manage
  }
}

# -----------------------------------------------------------------------------
# User Data Template
# -----------------------------------------------------------------------------

# Create the templates directory and user-data template
resource "local_file" "user_data_template" {
  count    = 0 # This is a documentation placeholder; the actual template is below.
  filename = "${path.module}/templates/user-data.sh.tpl"
  content  = ""
}
