# =============================================================================
# OpenFang K8s Node AMI - Packer Variables
# =============================================================================

# -----------------------------------------------------------------------------
# AWS Configuration
# -----------------------------------------------------------------------------

variable "aws_region" {
  type        = string
  description = "AWS region in which to build the AMI."
  default     = "us-east-1"
}

variable "builder_instance_type" {
  type        = string
  description = "EC2 instance type used during the AMI build process."
  default     = "t3.medium"
}

variable "source_ami" {
  type        = string
  description = "Explicit source AMI ID. Leave empty to auto-discover the latest Ubuntu 22.04 AMI."
  default     = ""
}

variable "root_volume_size_gb" {
  type        = number
  description = "Size of the root EBS volume in GiB."
  default     = 50
}

# -----------------------------------------------------------------------------
# Kubernetes Versions
# -----------------------------------------------------------------------------

variable "kubernetes_version" {
  type        = string
  description = "Kubernetes version to install (kubelet, kubeadm, kubectl)."
  default     = "1.29.2"
}

variable "containerd_version" {
  type        = string
  description = "containerd version to install."
  default     = "1.7.13"
}

# -----------------------------------------------------------------------------
# WASM Runtime Versions
# -----------------------------------------------------------------------------

variable "wasm_shim_version" {
  type        = string
  description = "runwasi containerd WASM shim version."
  default     = "0.5.0"
}

variable "wasmtime_version" {
  type        = string
  description = "Wasmtime runtime version."
  default     = "18.0.2"
}

# -----------------------------------------------------------------------------
# OpenFang Configuration
# -----------------------------------------------------------------------------

variable "openfang_version" {
  type        = string
  description = "OpenFang Agent OS version to install."
  default     = "latest"
}

variable "openfang_download_url" {
  type        = string
  description = "Base URL for downloading the OpenFang binary. The version will be appended."
  default     = "https://releases.openfang.io"
}
