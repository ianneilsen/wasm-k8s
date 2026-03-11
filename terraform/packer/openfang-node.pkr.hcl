# =============================================================================
# OpenFang K8s Node AMI - Packer Template
# =============================================================================
# Builds an Amazon Machine Image (AMI) for Kubernetes worker nodes with:
#   - containerd runtime with WASM shim (runwasi/wasmtime) support
#   - Kubernetes components (kubelet, kubeadm, kubectl)
#   - OpenFang Agent OS binary (~32MB Rust binary)
#   - CIS benchmark-aligned OS hardening
#
# Usage:
#   packer init .
#   packer validate .
#   packer build .
# =============================================================================

packer {
  required_plugins {
    amazon = {
      version = ">= 1.3.0"
      source  = "github.com/hashicorp/amazon"
    }
  }
}

# -----------------------------------------------------------------------------
# Data Sources
# -----------------------------------------------------------------------------

# Look up the latest Ubuntu 22.04 AMI from Canonical
data "amazon-ami" "ubuntu" {
  filters = {
    name                = "ubuntu/images/hvm-ssd/ubuntu-jammy-22.04-amd64-server-*"
    root-device-type    = "ebs"
    virtualization-type = "hvm"
  }
  most_recent = true
  owners      = ["099720109477"] # Canonical
  region      = var.aws_region
}

# -----------------------------------------------------------------------------
# Source: Amazon EBS-backed instance
# -----------------------------------------------------------------------------

source "amazon-ebs" "openfang_node" {
  region        = var.aws_region
  instance_type = var.builder_instance_type
  source_ami    = var.source_ami != "" ? var.source_ami : data.amazon-ami.ubuntu.id

  ssh_username = "ubuntu"

  # AMI configuration
  ami_name        = "openfang-k8s-node-${var.kubernetes_version}-${formatdate("YYYYMMDD-HHmmss", timestamp())}"
  ami_description = "OpenFang K8s worker node with WASM/wasmtime support (K8s ${var.kubernetes_version})"

  # Encrypt the root volume
  launch_block_device_mappings {
    device_name           = "/dev/sda1"
    volume_size           = var.root_volume_size_gb
    volume_type           = "gp3"
    iops                  = 3000
    throughput            = 125
    encrypted             = true
    delete_on_termination = true
  }

  # Tags applied to the resulting AMI and its snapshots
  tags = {
    Name               = "openfang-k8s-node"
    Project            = "openfang"
    Component          = "k8s-worker"
    KubernetesVersion  = var.kubernetes_version
    ContainerdVersion  = var.containerd_version
    WasmShimVersion    = var.wasm_shim_version
    OpenFangVersion    = var.openfang_version
    BaseOS             = "ubuntu-22.04"
    BuildTimestamp     = formatdate("YYYY-MM-DD'T'HH:mm:ssZ", timestamp())
    ManagedBy          = "packer"
  }

  snapshot_tags = {
    Name      = "openfang-k8s-node-snapshot"
    Project   = "openfang"
    ManagedBy = "packer"
  }

  # Build-time tags on the temporary builder instance
  run_tags = {
    Name    = "packer-builder-openfang-node"
    Purpose = "ami-build"
  }

  # Timeout for the build
  ssh_timeout = "10m"
}

# -----------------------------------------------------------------------------
# Build Steps
# -----------------------------------------------------------------------------

build {
  name    = "openfang-node"
  sources = ["source.amazon-ebs.openfang_node"]

  # --- Step 1: Wait for cloud-init to complete ---
  provisioner "shell" {
    inline = [
      "echo '>>> Waiting for cloud-init to finish...'",
      "cloud-init status --wait",
      "echo '>>> cloud-init complete.'"
    ]
  }

  # --- Step 2: System update ---
  provisioner "shell" {
    inline = [
      "echo '>>> Updating system packages...'",
      "sudo apt-get update -y",
      "sudo DEBIAN_FRONTEND=noninteractive apt-get upgrade -y -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold'"
    ]
  }

  # --- Step 3: Install Kubernetes components ---
  provisioner "shell" {
    script = "${path.root}/scripts/setup-k8s.sh"
    environment_vars = [
      "KUBERNETES_VERSION=${var.kubernetes_version}",
      "CONTAINERD_VERSION=${var.containerd_version}"
    ]
  }

  # --- Step 4: Install WASM shim (runwasi / wasmtime) ---
  provisioner "shell" {
    script = "${path.root}/scripts/setup-wasm.sh"
    environment_vars = [
      "WASM_SHIM_VERSION=${var.wasm_shim_version}",
      "WASMTIME_VERSION=${var.wasmtime_version}"
    ]
  }

  # --- Step 5: Install OpenFang Agent OS ---
  provisioner "shell" {
    script = "${path.root}/scripts/setup-openfang.sh"
    environment_vars = [
      "OPENFANG_VERSION=${var.openfang_version}",
      "OPENFANG_DOWNLOAD_URL=${var.openfang_download_url}"
    ]
  }

  # --- Step 6: OS hardening (CIS benchmarks basics) ---
  provisioner "shell" {
    script = "${path.root}/scripts/harden.sh"
  }

  # --- Step 7: Final cleanup ---
  provisioner "shell" {
    inline = [
      "echo '>>> Final cleanup...'",
      "sudo apt-get clean",
      "sudo rm -rf /var/lib/apt/lists/*",
      "sudo rm -rf /tmp/* /var/tmp/*",
      "sudo truncate -s 0 /var/log/*.log",
      "sudo rm -f /root/.bash_history /home/ubuntu/.bash_history",
      "sudo sync"
    ]
  }

  # --- Post-processor: Generate a manifest ---
  post-processor "manifest" {
    output     = "build-manifest.json"
    strip_path = true
  }
}
