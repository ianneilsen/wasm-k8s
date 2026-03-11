# =============================================================================
# OpenFang K8s Node Infrastructure - Security Groups
# =============================================================================
# Security groups for Kubernetes worker nodes. Rules follow the principle of
# least privilege while allowing required K8s, WASM, and OpenFang traffic.
#
# Reference: https://kubernetes.io/docs/reference/networking/ports-and-protocols/
# =============================================================================

# -----------------------------------------------------------------------------
# K8s Worker Node Security Group
# -----------------------------------------------------------------------------

resource "aws_security_group" "k8s_nodes" {
  name_prefix = "${var.cluster_name}-k8s-nodes-"
  description = "Security group for K8s worker nodes with WASM/OpenFang support"
  vpc_id      = aws_vpc.main.id

  tags = merge(local.common_tags, {
    Name                                            = "${var.cluster_name}-k8s-nodes"
    "kubernetes.io/cluster/${var.cluster_name}"     = "owned"
  })

  lifecycle {
    create_before_destroy = true
  }
}

# --- Ingress Rules ---

# Kubelet API (from control plane and other nodes)
resource "aws_security_group_rule" "kubelet_api" {
  type              = "ingress"
  description       = "Kubelet API (control plane and inter-node)"
  from_port         = 10250
  to_port           = 10250
  protocol          = "tcp"
  self              = true
  security_group_id = aws_security_group.k8s_nodes.id
}

# NodePort Services (standard range)
resource "aws_security_group_rule" "nodeport_services" {
  type              = "ingress"
  description       = "K8s NodePort services"
  from_port         = 30000
  to_port           = 32767
  protocol          = "tcp"
  self              = true
  security_group_id = aws_security_group.k8s_nodes.id
}

# Inter-node communication (pod-to-pod via CNI overlay)
resource "aws_security_group_rule" "vxlan" {
  type              = "ingress"
  description       = "VXLAN overlay networking (Flannel, Calico VXLAN)"
  from_port         = 4789
  to_port           = 4789
  protocol          = "udp"
  self              = true
  security_group_id = aws_security_group.k8s_nodes.id
}

# Calico BGP (if using Calico with BGP)
resource "aws_security_group_rule" "calico_bgp" {
  type              = "ingress"
  description       = "Calico BGP peering"
  from_port         = 179
  to_port           = 179
  protocol          = "tcp"
  self              = true
  security_group_id = aws_security_group.k8s_nodes.id
}

# Calico Typha (if using Calico)
resource "aws_security_group_rule" "calico_typha" {
  type              = "ingress"
  description       = "Calico Typha"
  from_port         = 5473
  to_port           = 5473
  protocol          = "tcp"
  self              = true
  security_group_id = aws_security_group.k8s_nodes.id
}

# Wireguard (Calico encryption)
resource "aws_security_group_rule" "wireguard" {
  type              = "ingress"
  description       = "Wireguard encryption (Calico)"
  from_port         = 51820
  to_port           = 51821
  protocol          = "udp"
  self              = true
  security_group_id = aws_security_group.k8s_nodes.id
}

# OpenFang metrics endpoint (Prometheus scraping)
resource "aws_security_group_rule" "openfang_metrics" {
  type              = "ingress"
  description       = "OpenFang Prometheus metrics"
  from_port         = 9191
  to_port           = 9191
  protocol          = "tcp"
  self              = true
  security_group_id = aws_security_group.k8s_nodes.id
}

# Node-to-node ICMP (health checks, path MTU discovery)
resource "aws_security_group_rule" "icmp" {
  type              = "ingress"
  description       = "ICMP for health checks and path MTU discovery"
  from_port         = -1
  to_port           = -1
  protocol          = "icmp"
  self              = true
  security_group_id = aws_security_group.k8s_nodes.id
}

# SSH access (restricted to specified CIDRs, typically via bastion)
resource "aws_security_group_rule" "ssh" {
  count = length(var.allowed_ssh_cidrs) > 0 ? 1 : 0

  type              = "ingress"
  description       = "SSH access (restricted)"
  from_port         = 22
  to_port           = 22
  protocol          = "tcp"
  cidr_blocks       = var.allowed_ssh_cidrs
  security_group_id = aws_security_group.k8s_nodes.id
}

# --- Egress Rules ---

# Allow all outbound traffic (nodes need to pull images, communicate with API, etc.)
resource "aws_security_group_rule" "all_egress" {
  type              = "egress"
  description       = "Allow all outbound traffic"
  from_port         = 0
  to_port           = 0
  protocol          = "-1"
  cidr_blocks       = ["0.0.0.0/0"]
  security_group_id = aws_security_group.k8s_nodes.id
}
