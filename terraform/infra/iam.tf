# =============================================================================
# OpenFang K8s Node Infrastructure - IAM Roles and Policies
# =============================================================================
# IAM resources for K8s worker nodes. Follows the principle of least privilege
# while providing the permissions required by kubelet, the AWS cloud provider,
# and the cluster autoscaler.
# =============================================================================

# -----------------------------------------------------------------------------
# K8s Worker Node IAM Role
# -----------------------------------------------------------------------------

resource "aws_iam_role" "k8s_node" {
  name_prefix = "${var.cluster_name}-k8s-node-"
  description = "IAM role for OpenFang K8s worker nodes in cluster ${var.cluster_name}"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Principal = {
          Service = "ec2.amazonaws.com"
        }
        Action = "sts:AssumeRole"
        Condition = {
          StringEquals = {
            "aws:SourceAccount" = data.aws_caller_identity.current.account_id
          }
        }
      }
    ]
  })

  tags = merge(local.common_tags, {
    Name = "${var.cluster_name}-k8s-node-role"
  })
}

# -----------------------------------------------------------------------------
# Instance Profile
# -----------------------------------------------------------------------------

resource "aws_iam_instance_profile" "k8s_node" {
  name_prefix = "${var.cluster_name}-k8s-node-"
  role        = aws_iam_role.k8s_node.name

  tags = merge(local.common_tags, {
    Name = "${var.cluster_name}-k8s-node-profile"
  })
}

# -----------------------------------------------------------------------------
# AWS Managed Policies for K8s Nodes
# -----------------------------------------------------------------------------

# Required for kubelet to interact with EC2 and ECR
resource "aws_iam_role_policy_attachment" "worker_node_policy" {
  role       = aws_iam_role.k8s_node.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKSWorkerNodePolicy"
}

# Required for pod networking (VPC CNI)
resource "aws_iam_role_policy_attachment" "cni_policy" {
  role       = aws_iam_role.k8s_node.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKS_CNI_Policy"
}

# Required for pulling container images from ECR
resource "aws_iam_role_policy_attachment" "ecr_read_only" {
  role       = aws_iam_role.k8s_node.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly"
}

# Required for SSM Session Manager (replaces SSH for many use cases)
resource "aws_iam_role_policy_attachment" "ssm_managed_instance" {
  role       = aws_iam_role.k8s_node.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

# -----------------------------------------------------------------------------
# Custom Policy: K8s Node Operations
# -----------------------------------------------------------------------------

resource "aws_iam_role_policy" "k8s_node_custom" {
  name_prefix = "k8s-node-custom-"
  role        = aws_iam_role.k8s_node.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "EC2DescribeInstances"
        Effect = "Allow"
        Action = [
          "ec2:DescribeInstances",
          "ec2:DescribeRegions",
          "ec2:DescribeRouteTables",
          "ec2:DescribeSecurityGroups",
          "ec2:DescribeSubnets",
          "ec2:DescribeVolumes",
          "ec2:DescribeVpcs",
          "ec2:DescribeTags"
        ]
        Resource = "*"
      },
      {
        Sid    = "EC2VolumeOperations"
        Effect = "Allow"
        Action = [
          "ec2:AttachVolume",
          "ec2:DetachVolume"
        ]
        Resource = "*"
        Condition = {
          StringEquals = {
            "ec2:ResourceTag/kubernetes.io/cluster/${var.cluster_name}" = "owned"
          }
        }
      },
      {
        Sid    = "AutoScalingDescribe"
        Effect = "Allow"
        Action = [
          "autoscaling:DescribeAutoScalingGroups",
          "autoscaling:DescribeAutoScalingInstances",
          "autoscaling:DescribeLaunchConfigurations",
          "autoscaling:DescribeTags"
        ]
        Resource = "*"
      },
      {
        Sid    = "AutoScalingUpdate"
        Effect = "Allow"
        Action = [
          "autoscaling:SetDesiredCapacity",
          "autoscaling:TerminateInstanceInAutoScalingGroup"
        ]
        Resource = aws_autoscaling_group.worker_nodes.arn
      },
      {
        Sid    = "CloudWatchLogs"
        Effect = "Allow"
        Action = [
          "logs:CreateLogStream",
          "logs:PutLogEvents",
          "logs:DescribeLogStreams"
        ]
        Resource = "arn:aws:logs:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:log-group:/aws/k8s/${var.cluster_name}/*"
      },
      {
        Sid    = "CloudWatchMetrics"
        Effect = "Allow"
        Action = [
          "cloudwatch:PutMetricData"
        ]
        Resource = "*"
        Condition = {
          StringEquals = {
            "cloudwatch:namespace" = "OpenFang/${var.cluster_name}"
          }
        }
      }
    ]
  })
}

# -----------------------------------------------------------------------------
# Custom Policy: OpenFang Agent
# -----------------------------------------------------------------------------

resource "aws_iam_role_policy" "openfang_agent" {
  name_prefix = "openfang-agent-"
  role        = aws_iam_role.k8s_node.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "S3WASMModules"
        Effect = "Allow"
        Action = [
          "s3:GetObject",
          "s3:ListBucket"
        ]
        Resource = [
          "arn:aws:s3:::openfang-wasm-modules-${data.aws_caller_identity.current.account_id}",
          "arn:aws:s3:::openfang-wasm-modules-${data.aws_caller_identity.current.account_id}/*"
        ]
      },
      {
        Sid    = "SSMParameters"
        Effect = "Allow"
        Action = [
          "ssm:GetParameter",
          "ssm:GetParameters",
          "ssm:GetParametersByPath"
        ]
        Resource = "arn:aws:ssm:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:parameter/openfang/${var.cluster_name}/*"
      },
      {
        Sid    = "KMSDecrypt"
        Effect = "Allow"
        Action = [
          "kms:Decrypt"
        ]
        Resource = "*"
        Condition = {
          StringEquals = {
            "kms:ViaService" = "ssm.${data.aws_region.current.name}.amazonaws.com"
          }
        }
      }
    ]
  })
}
