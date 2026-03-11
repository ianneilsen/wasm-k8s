#!/usr/bin/env bash
# =============================================================================
# setup-wasm.sh - Install WASM shim (runwasi) and wasmtime runtime
# =============================================================================
# Installs the containerd-shim-wasmtime binary from the runwasi project and
# the wasmtime runtime. Configures containerd to register the wasmtime shim
# as an additional runtime so that WASM workloads can be scheduled alongside
# standard OCI containers.
#
# Environment variables (set by Packer):
#   WASM_SHIM_VERSION  - e.g. "0.5.0"
#   WASMTIME_VERSION   - e.g. "18.0.2"
# =============================================================================

set -euo pipefail

echo ">>> [setup-wasm] Starting WASM runtime installation"

# -----------------------------------------------------------------------------
# Install wasmtime runtime
# -----------------------------------------------------------------------------

echo ">>> Installing wasmtime ${WASMTIME_VERSION}..."

WASMTIME_TARBALL="wasmtime-v${WASMTIME_VERSION}-x86_64-linux.tar.xz"
WASMTIME_URL="https://github.com/bytecodealliance/wasmtime/releases/download/v${WASMTIME_VERSION}/${WASMTIME_TARBALL}"

curl -fsSL "${WASMTIME_URL}" -o "/tmp/${WASMTIME_TARBALL}"
sudo tar -C /tmp -xJf "/tmp/${WASMTIME_TARBALL}"
sudo install -m 755 "/tmp/wasmtime-v${WASMTIME_VERSION}-x86_64-linux/wasmtime" /usr/local/bin/wasmtime
rm -rf "/tmp/${WASMTIME_TARBALL}" "/tmp/wasmtime-v${WASMTIME_VERSION}-x86_64-linux"

echo ">>> wasmtime $(wasmtime --version) installed."

# -----------------------------------------------------------------------------
# Install containerd-shim-wasmtime (runwasi)
# -----------------------------------------------------------------------------

echo ">>> Installing containerd WASM shim (runwasi) ${WASM_SHIM_VERSION}..."

SHIM_TARBALL="containerd-shim-wasmtime-v${WASM_SHIM_VERSION}-linux-amd64.tar.gz"
SHIM_URL="https://github.com/containerd/runwasi/releases/download/containerd-shim-wasmtime%2Fv${WASM_SHIM_VERSION}/${SHIM_TARBALL}"

curl -fsSL "${SHIM_URL}" -o "/tmp/${SHIM_TARBALL}" || {
  # Fallback URL pattern (the release naming varies across versions)
  echo ">>> Primary URL failed, trying alternative..."
  SHIM_TARBALL_ALT="containerd-shim-wasmtime-v2-linux-amd64.tar.gz"
  SHIM_URL_ALT="https://github.com/containerd/runwasi/releases/download/v${WASM_SHIM_VERSION}/${SHIM_TARBALL_ALT}"
  curl -fsSL "${SHIM_URL_ALT}" -o "/tmp/${SHIM_TARBALL}"
}

sudo tar -C /usr/local/bin -xzf "/tmp/${SHIM_TARBALL}"
rm -f "/tmp/${SHIM_TARBALL}"

# Ensure the shim binaries are executable and discoverable
for shim_bin in containerd-shim-wasmtime-v1 containerd-shim-wasmtime-v2; do
  if [ -f "/usr/local/bin/${shim_bin}" ]; then
    sudo chmod 755 "/usr/local/bin/${shim_bin}"
    echo ">>> Found shim binary: ${shim_bin}"
  fi
done

# Symlink into /usr/bin so containerd can discover them on default PATH
sudo ln -sf /usr/local/bin/containerd-shim-wasmtime-v1 /usr/bin/containerd-shim-wasmtime-v1 2>/dev/null || true
sudo ln -sf /usr/local/bin/containerd-shim-wasmtime-v2 /usr/bin/containerd-shim-wasmtime-v2 2>/dev/null || true

# -----------------------------------------------------------------------------
# Configure containerd to support the WASM runtime
# -----------------------------------------------------------------------------

echo ">>> Configuring containerd for WASM runtime support..."

# Append the wasmtime runtime configuration to containerd config.
# This registers "wasmtime" as an available runtime class that can be
# referenced by a Kubernetes RuntimeClass object.
cat <<'EOF' | sudo tee -a /etc/containerd/config.toml > /dev/null

# --- WASM Runtime (wasmtime via runwasi shim) ---
[plugins."io.containerd.grpc.v1.cri".containerd.runtimes.wasmtime]
  runtime_type = "io.containerd.wasmtime.v2"
  [plugins."io.containerd.grpc.v1.cri".containerd.runtimes.wasmtime.options]
    BinaryName = "/usr/local/bin/containerd-shim-wasmtime-v2"
EOF

# Restart containerd to pick up the new runtime configuration
sudo systemctl restart containerd

# Verify containerd is healthy after config change
sleep 2
if sudo systemctl is-active --quiet containerd; then
  echo ">>> containerd is running with WASM runtime support."
else
  echo "ERROR: containerd failed to start after WASM config. Check /etc/containerd/config.toml" >&2
  sudo journalctl -u containerd --no-pager -n 20
  exit 1
fi

# -----------------------------------------------------------------------------
# Create Kubernetes RuntimeClass manifest (to be applied after cluster init)
# -----------------------------------------------------------------------------

echo ">>> Creating RuntimeClass manifest for wasmtime..."

sudo mkdir -p /etc/kubernetes/manifests-extra

cat <<'EOF' | sudo tee /etc/kubernetes/manifests-extra/runtime-class-wasmtime.yaml > /dev/null
apiVersion: node.k8s.io/v1
kind: RuntimeClass
metadata:
  name: wasmtime
  labels:
    app.kubernetes.io/component: wasm-runtime
    app.kubernetes.io/managed-by: openfang
handler: wasmtime
scheduling:
  nodeSelector:
    openfang.io/wasm-capable: "true"
EOF

echo ">>> [setup-wasm] WASM runtime installation complete."
