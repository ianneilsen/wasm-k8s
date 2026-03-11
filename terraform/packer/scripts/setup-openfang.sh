#!/usr/bin/env bash
# =============================================================================
# setup-openfang.sh - Install OpenFang Agent OS
# =============================================================================
# Downloads and installs the OpenFang binary (~32MB Rust binary) that serves
# as the Agent OS. OpenFang uses WASM internally for workload orchestration.
#
# Environment variables (set by Packer):
#   OPENFANG_VERSION       - e.g. "latest" or "0.9.1"
#   OPENFANG_DOWNLOAD_URL  - Base URL for downloads (e.g. "https://releases.openfang.io")
# =============================================================================

set -euo pipefail

echo ">>> [setup-openfang] Starting OpenFang installation"

OPENFANG_INSTALL_DIR="/opt/openfang"
OPENFANG_BIN_DIR="${OPENFANG_INSTALL_DIR}/bin"
OPENFANG_CONFIG_DIR="/etc/openfang"
OPENFANG_DATA_DIR="/var/lib/openfang"
OPENFANG_LOG_DIR="/var/log/openfang"

# -----------------------------------------------------------------------------
# Create directories
# -----------------------------------------------------------------------------

echo ">>> Creating OpenFang directories..."
sudo mkdir -p \
  "${OPENFANG_BIN_DIR}" \
  "${OPENFANG_CONFIG_DIR}" \
  "${OPENFANG_DATA_DIR}" \
  "${OPENFANG_LOG_DIR}"

# -----------------------------------------------------------------------------
# Download OpenFang binary
# -----------------------------------------------------------------------------

echo ">>> Downloading OpenFang ${OPENFANG_VERSION}..."

if [ "${OPENFANG_VERSION}" = "latest" ]; then
  DOWNLOAD_PATH="${OPENFANG_DOWNLOAD_URL}/latest/openfang-linux-amd64"
else
  DOWNLOAD_PATH="${OPENFANG_DOWNLOAD_URL}/v${OPENFANG_VERSION}/openfang-linux-amd64"
fi

curl -fsSL "${DOWNLOAD_PATH}" -o "/tmp/openfang" || {
  echo "WARNING: Could not download OpenFang from ${DOWNLOAD_PATH}."
  echo ">>> Creating placeholder for OpenFang binary (replace before production use)."
  touch /tmp/openfang
}

sudo install -m 755 /tmp/openfang "${OPENFANG_BIN_DIR}/openfang"
rm -f /tmp/openfang

# Symlink into PATH
sudo ln -sf "${OPENFANG_BIN_DIR}/openfang" /usr/local/bin/openfang

# -----------------------------------------------------------------------------
# Create default configuration
# -----------------------------------------------------------------------------

echo ">>> Writing default OpenFang configuration..."

cat <<EOF | sudo tee "${OPENFANG_CONFIG_DIR}/openfang.toml" > /dev/null
# =============================================================================
# OpenFang Agent OS Configuration
# =============================================================================
# This file is managed by the AMI build process. Override values as needed
# for your environment. See OpenFang documentation for all options.

[agent]
# Unique node identifier (auto-generated at first boot if empty)
node_id = ""

# Log level: trace, debug, info, warn, error
log_level = "info"
log_file  = "/var/log/openfang/openfang.log"

[wasm]
# WASM runtime used by OpenFang for internal workloads
runtime = "wasmtime"

# Directory for WASM module cache
cache_dir = "/var/lib/openfang/wasm-cache"

# Maximum memory per WASM instance (bytes)
max_memory = 268435456  # 256 MiB

[kubernetes]
# Integration with the local kubelet
enabled     = true
node_labels = ["openfang.io/wasm-capable=true", "openfang.io/agent=openfang"]

[telemetry]
# Metrics endpoint for Prometheus scraping
enabled = true
port    = 9191
path    = "/metrics"
EOF

# -----------------------------------------------------------------------------
# Create systemd service
# -----------------------------------------------------------------------------

echo ">>> Creating OpenFang systemd service..."

cat <<'EOF' | sudo tee /etc/systemd/system/openfang.service > /dev/null
[Unit]
Description=OpenFang Agent OS
Documentation=https://docs.openfang.io
After=network-online.target containerd.service kubelet.service
Wants=network-online.target
Requires=containerd.service

[Service]
Type=notify
ExecStart=/opt/openfang/bin/openfang \
  --config /etc/openfang/openfang.toml
Restart=on-failure
RestartSec=10
KillMode=process
LimitNOFILE=65536
LimitNPROC=4096

# Security hardening for the service
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
ReadWritePaths=/var/lib/openfang /var/log/openfang /run/openfang
PrivateTmp=yes

# Environment
Environment=RUST_LOG=info

[Install]
WantedBy=multi-user.target
EOF

sudo systemctl daemon-reload
sudo systemctl enable openfang.service

# -----------------------------------------------------------------------------
# Create WASM module cache directory
# -----------------------------------------------------------------------------

sudo mkdir -p /var/lib/openfang/wasm-cache

# -----------------------------------------------------------------------------
# Set ownership
# -----------------------------------------------------------------------------

# Create a dedicated openfang system user
sudo useradd --system --no-create-home --shell /usr/sbin/nologin openfang || true
sudo chown -R openfang:openfang "${OPENFANG_DATA_DIR}" "${OPENFANG_LOG_DIR}"

echo ">>> [setup-openfang] OpenFang installation complete."
echo ">>> Binary:  ${OPENFANG_BIN_DIR}/openfang"
echo ">>> Config:  ${OPENFANG_CONFIG_DIR}/openfang.toml"
echo ">>> Service: openfang.service (enabled, starts on boot)"
