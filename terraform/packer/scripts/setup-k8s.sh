#!/usr/bin/env bash
# =============================================================================
# setup-k8s.sh - Install Kubernetes components and containerd
# =============================================================================
# Installs containerd as the container runtime and the Kubernetes node
# components (kubelet, kubeadm, kubectl). Configures containerd with systemd
# cgroup driver as required by K8s >= 1.22.
#
# Environment variables (set by Packer):
#   KUBERNETES_VERSION  - e.g. "1.29.2"
#   CONTAINERD_VERSION  - e.g. "1.7.13"
# =============================================================================

set -euo pipefail

echo ">>> [setup-k8s] Starting Kubernetes component installation"

# -----------------------------------------------------------------------------
# Prerequisites
# -----------------------------------------------------------------------------

echo ">>> Installing prerequisites..."
sudo apt-get update -y
sudo apt-get install -y \
  apt-transport-https \
  ca-certificates \
  curl \
  gnupg \
  lsb-release \
  socat \
  conntrack \
  ebtables \
  ipset \
  ipvsadm

# -----------------------------------------------------------------------------
# Kernel modules required by Kubernetes networking
# -----------------------------------------------------------------------------

echo ">>> Loading and persisting required kernel modules..."
cat <<EOF | sudo tee /etc/modules-load.d/k8s.conf
overlay
br_netfilter
EOF

sudo modprobe overlay
sudo modprobe br_netfilter

# Sysctl parameters required by Kubernetes
cat <<EOF | sudo tee /etc/sysctl.d/99-k8s.conf
net.bridge.bridge-nf-call-iptables  = 1
net.bridge.bridge-nf-call-ip6tables = 1
net.ipv4.ip_forward                 = 1
EOF

sudo sysctl --system

# -----------------------------------------------------------------------------
# Disable swap (required by kubelet)
# -----------------------------------------------------------------------------

echo ">>> Disabling swap..."
sudo swapoff -a
sudo sed -i '/\sswap\s/d' /etc/fstab

# -----------------------------------------------------------------------------
# Install containerd
# -----------------------------------------------------------------------------

echo ">>> Installing containerd ${CONTAINERD_VERSION}..."

CONTAINERD_TARBALL="containerd-${CONTAINERD_VERSION}-linux-amd64.tar.gz"
CONTAINERD_URL="https://github.com/containerd/containerd/releases/download/v${CONTAINERD_VERSION}/${CONTAINERD_TARBALL}"

curl -fsSL "${CONTAINERD_URL}" -o "/tmp/${CONTAINERD_TARBALL}"
sudo tar -C /usr/local -xzf "/tmp/${CONTAINERD_TARBALL}"
rm -f "/tmp/${CONTAINERD_TARBALL}"

# Install containerd systemd service
sudo mkdir -p /usr/local/lib/systemd/system
curl -fsSL "https://raw.githubusercontent.com/containerd/containerd/v${CONTAINERD_VERSION}/containerd.service" \
  | sudo tee /usr/local/lib/systemd/system/containerd.service > /dev/null

# Generate default containerd config and enable SystemdCgroup
sudo mkdir -p /etc/containerd
sudo /usr/local/bin/containerd config default | sudo tee /etc/containerd/config.toml > /dev/null

# Enable SystemdCgroup in the default runtime (required for K8s)
sudo sed -i 's/SystemdCgroup = false/SystemdCgroup = true/' /etc/containerd/config.toml

# Enable and start containerd
sudo systemctl daemon-reload
sudo systemctl enable containerd
sudo systemctl start containerd

echo ">>> containerd installed and running."

# -----------------------------------------------------------------------------
# Install runc
# -----------------------------------------------------------------------------

echo ">>> Installing runc..."
RUNC_URL="https://github.com/opencontainers/runc/releases/download/v1.1.12/runc.amd64"
curl -fsSL "${RUNC_URL}" -o /tmp/runc
sudo install -m 755 /tmp/runc /usr/local/sbin/runc
rm -f /tmp/runc

# -----------------------------------------------------------------------------
# Install CNI plugins
# -----------------------------------------------------------------------------

echo ">>> Installing CNI plugins..."
CNI_VERSION="1.4.0"
CNI_TARBALL="cni-plugins-linux-amd64-v${CNI_VERSION}.tgz"
CNI_URL="https://github.com/containernetworking/plugins/releases/download/v${CNI_VERSION}/${CNI_TARBALL}"

sudo mkdir -p /opt/cni/bin
curl -fsSL "${CNI_URL}" -o "/tmp/${CNI_TARBALL}"
sudo tar -C /opt/cni/bin -xzf "/tmp/${CNI_TARBALL}"
rm -f "/tmp/${CNI_TARBALL}"

# -----------------------------------------------------------------------------
# Install crictl
# -----------------------------------------------------------------------------

echo ">>> Installing crictl..."
CRICTL_VERSION="1.29.0"
CRICTL_TARBALL="crictl-v${CRICTL_VERSION}-linux-amd64.tar.gz"
CRICTL_URL="https://github.com/kubernetes-sigs/cri-tools/releases/download/v${CRICTL_VERSION}/${CRICTL_TARBALL}"

curl -fsSL "${CRICTL_URL}" -o "/tmp/${CRICTL_TARBALL}"
sudo tar -C /usr/local/bin -xzf "/tmp/${CRICTL_TARBALL}"
rm -f "/tmp/${CRICTL_TARBALL}"

# Configure crictl to use containerd
cat <<EOF | sudo tee /etc/crictl.yaml
runtime-endpoint: unix:///run/containerd/containerd.sock
image-endpoint: unix:///run/containerd/containerd.sock
timeout: 10
EOF

# -----------------------------------------------------------------------------
# Install kubelet, kubeadm, kubectl
# -----------------------------------------------------------------------------

echo ">>> Installing Kubernetes ${KUBERNETES_VERSION} components..."

# Extract major.minor for the apt repo (e.g., "1.29")
K8S_MINOR="${KUBERNETES_VERSION%.*}"

# Add Kubernetes apt repo signing key
sudo mkdir -p /etc/apt/keyrings
curl -fsSL "https://pkgs.k8s.io/core:/stable:/v${K8S_MINOR}/deb/Release.key" \
  | sudo gpg --dearmor -o /etc/apt/keyrings/kubernetes-apt-keyring.gpg

# Add Kubernetes apt repository
echo "deb [signed-by=/etc/apt/keyrings/kubernetes-apt-keyring.gpg] https://pkgs.k8s.io/core:/stable:/v${K8S_MINOR}/deb/ /" \
  | sudo tee /etc/apt/sources.list.d/kubernetes.list > /dev/null

sudo apt-get update -y
sudo apt-get install -y \
  "kubelet=${KUBERNETES_VERSION}-*" \
  "kubeadm=${KUBERNETES_VERSION}-*" \
  "kubectl=${KUBERNETES_VERSION}-*"

# Prevent automatic upgrades of K8s packages
sudo apt-mark hold kubelet kubeadm kubectl

# Enable kubelet (it will start after kubeadm init/join)
sudo systemctl enable kubelet

echo ">>> [setup-k8s] Kubernetes component installation complete."
