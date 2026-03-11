#!/usr/bin/env bash
# =============================================================================
# User Data - K8s Worker Node Bootstrap
# =============================================================================
# This script runs at first boot to join the node to the Kubernetes cluster.
# Template variables are injected by Terraform.
# =============================================================================

set -euo pipefail
exec > >(tee /var/log/user-data.log) 2>&1

echo ">>> Starting K8s worker node bootstrap"
echo ">>> Cluster: ${cluster_name}"
echo ">>> Environment: ${environment}"

# -----------------------------------------------------------------------------
# Set node hostname
# -----------------------------------------------------------------------------

INSTANCE_ID=$(curl -s http://169.254.169.254/latest/meta-data/instance-id)
PRIVATE_IP=$(curl -s http://169.254.169.254/latest/meta-data/local-ipv4)
hostnamectl set-hostname "${cluster_name}-worker-$${INSTANCE_ID}"

# -----------------------------------------------------------------------------
# Configure kubelet
# -----------------------------------------------------------------------------

cat <<EOF > /etc/default/kubelet
KUBELET_EXTRA_ARGS=--node-labels=${node_labels} --cloud-provider=external
EOF

# -----------------------------------------------------------------------------
# Join the Kubernetes cluster
# -----------------------------------------------------------------------------

%{ if k8s_api_endpoint != "" && k8s_join_token != "" ~}
echo ">>> Joining Kubernetes cluster at ${k8s_api_endpoint}..."

kubeadm join "${k8s_api_endpoint}" \
  --token "${k8s_join_token}" \
  --discovery-token-ca-cert-hash "${k8s_ca_cert_hash}" \
  --node-name "$${INSTANCE_ID}"

echo ">>> Successfully joined cluster."
%{ else ~}
echo ">>> No K8s API endpoint or join token provided. Skipping cluster join."
echo ">>> To join manually, run: kubeadm join <api-endpoint> --token <token> --discovery-token-ca-cert-hash <hash>"
%{ endif ~}

# -----------------------------------------------------------------------------
# Start OpenFang agent
# -----------------------------------------------------------------------------

echo ">>> Starting OpenFang agent..."
systemctl start openfang || echo "WARNING: OpenFang failed to start. Check: journalctl -u openfang"

# -----------------------------------------------------------------------------
# Apply RuntimeClass if this is the first node (idempotent)
# -----------------------------------------------------------------------------

if [ -f /etc/kubernetes/manifests-extra/runtime-class-wasmtime.yaml ]; then
  echo ">>> RuntimeClass manifest available at /etc/kubernetes/manifests-extra/runtime-class-wasmtime.yaml"
  echo ">>> Apply with: kubectl apply -f /etc/kubernetes/manifests-extra/runtime-class-wasmtime.yaml"
fi

echo ">>> Bootstrap complete."
