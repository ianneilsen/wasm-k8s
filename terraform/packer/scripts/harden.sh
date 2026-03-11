#!/usr/bin/env bash
# =============================================================================
# harden.sh - Basic OS Hardening (CIS Benchmarks for Ubuntu 22.04)
# =============================================================================
# Applies a subset of CIS Level 1 benchmark controls appropriate for a K8s
# worker node AMI. This is not exhaustive; production environments should run
# a full CIS audit tool (e.g., OpenSCAP, Lynis) and remediate findings.
#
# References:
#   - CIS Ubuntu Linux 22.04 LTS Benchmark v1.0.0
#   - CIS Kubernetes Benchmark v1.7.0
# =============================================================================

set -euo pipefail

echo ">>> [harden] Starting OS hardening"

# -----------------------------------------------------------------------------
# 1. Filesystem Configuration
# -----------------------------------------------------------------------------

echo ">>> [1/10] Filesystem hardening..."

# Disable uncommon filesystems (CIS 1.1.1.x)
for fs in cramfs freevxfs jffs2 hfs hfsplus squashfs udf; do
  if ! grep -q "install ${fs} /bin/true" /etc/modprobe.d/cis-disable-fs.conf 2>/dev/null; then
    echo "install ${fs} /bin/true" | sudo tee -a /etc/modprobe.d/cis-disable-fs.conf > /dev/null
    echo "blacklist ${fs}" | sudo tee -a /etc/modprobe.d/cis-disable-fs.conf > /dev/null
  fi
done

# Set sticky bit on world-writable directories (CIS 1.1.22)
sudo find / -xdev -type d -perm -0002 ! -perm -1000 -exec chmod a+t {} \; 2>/dev/null || true

# -----------------------------------------------------------------------------
# 2. SSH Hardening (CIS 5.2.x)
# -----------------------------------------------------------------------------

echo ">>> [2/10] SSH hardening..."

SSHD_CONFIG="/etc/ssh/sshd_config"

# Backup original
sudo cp "${SSHD_CONFIG}" "${SSHD_CONFIG}.bak"

# Apply hardened SSH settings
cat <<'EOF' | sudo tee /etc/ssh/sshd_config.d/99-cis-hardening.conf > /dev/null
# CIS SSH Hardening
Protocol 2
PermitRootLogin no
PasswordAuthentication no
PermitEmptyPasswords no
X11Forwarding no
MaxAuthTries 4
ClientAliveInterval 300
ClientAliveCountMax 2
LoginGraceTime 60
AllowAgentForwarding no
AllowTcpForwarding no
MaxSessions 4
Banner /etc/issue.net
UsePAM yes
IgnoreRhosts yes
HostbasedAuthentication no
Ciphers aes256-gcm@openssh.com,aes128-gcm@openssh.com,aes256-ctr,aes192-ctr,aes128-ctr
MACs hmac-sha2-512-etm@openssh.com,hmac-sha2-256-etm@openssh.com,hmac-sha2-512,hmac-sha2-256
KexAlgorithms curve25519-sha256,curve25519-sha256@libssh.org,diffie-hellman-group16-sha512,diffie-hellman-group18-sha512
EOF

# Set SSH warning banner
echo "Authorized access only. All activity may be monitored and recorded." | sudo tee /etc/issue.net > /dev/null

# Set correct permissions on SSH config
sudo chmod 600 /etc/ssh/sshd_config.d/99-cis-hardening.conf

# -----------------------------------------------------------------------------
# 3. Disable Unused Network Protocols (CIS 3.x)
# -----------------------------------------------------------------------------

echo ">>> [3/10] Network protocol hardening..."

cat <<'EOF' | sudo tee /etc/sysctl.d/99-cis-network.conf > /dev/null
# Disable ICMP redirects (CIS 3.2.2 / 3.2.3)
net.ipv4.conf.all.accept_redirects = 0
net.ipv4.conf.default.accept_redirects = 0
net.ipv6.conf.all.accept_redirects = 0
net.ipv6.conf.default.accept_redirects = 0
net.ipv4.conf.all.send_redirects = 0
net.ipv4.conf.default.send_redirects = 0

# Disable source routing (CIS 3.2.1)
net.ipv4.conf.all.accept_source_route = 0
net.ipv4.conf.default.accept_source_route = 0
net.ipv6.conf.all.accept_source_route = 0
net.ipv6.conf.default.accept_source_route = 0

# Enable reverse path filtering (CIS 3.2.7)
net.ipv4.conf.all.rp_filter = 1
net.ipv4.conf.default.rp_filter = 1

# Ignore ICMP broadcast requests (CIS 3.2.5)
net.ipv4.icmp_echo_ignore_broadcasts = 1

# Ignore bogus ICMP errors (CIS 3.2.6)
net.ipv4.icmp_ignore_bogus_error_responses = 1

# Enable SYN cookies (CIS 3.2.8)
net.ipv4.tcp_syncookies = 1

# Log martian packets (CIS 3.2.4)
net.ipv4.conf.all.log_martians = 1
net.ipv4.conf.default.log_martians = 1

# Disable IPv6 router advertisements (CIS 3.3.1)
net.ipv6.conf.all.accept_ra = 0
net.ipv6.conf.default.accept_ra = 0
EOF

sudo sysctl --system

# -----------------------------------------------------------------------------
# 4. Configure Audit Logging (CIS 4.1.x)
# -----------------------------------------------------------------------------

echo ">>> [4/10] Configuring auditd..."

sudo apt-get install -y auditd audispd-plugins

# Basic audit rules for K8s node security monitoring
cat <<'EOF' | sudo tee /etc/audit/rules.d/99-k8s-node.rules > /dev/null
# Monitor changes to system authentication files
-w /etc/passwd -p wa -k identity
-w /etc/group -p wa -k identity
-w /etc/shadow -p wa -k identity
-w /etc/gshadow -p wa -k identity

# Monitor sudoers
-w /etc/sudoers -p wa -k sudoers
-w /etc/sudoers.d/ -p wa -k sudoers

# Monitor SSH configuration
-w /etc/ssh/sshd_config -p wa -k sshd
-w /etc/ssh/sshd_config.d/ -p wa -k sshd

# Monitor containerd and Kubernetes configs
-w /etc/containerd/ -p wa -k containerd
-w /etc/kubernetes/ -p wa -k kubernetes
-w /etc/openfang/ -p wa -k openfang

# Monitor binary directories for unauthorized changes
-w /usr/local/bin/ -p wa -k binaries
-w /opt/openfang/bin/ -p wa -k openfang-bin

# Log all commands run as root
-a always,exit -F arch=b64 -F euid=0 -S execve -k root-commands
EOF

sudo systemctl enable auditd
sudo systemctl restart auditd

# -----------------------------------------------------------------------------
# 5. File Permissions (CIS 6.1.x)
# -----------------------------------------------------------------------------

echo ">>> [5/10] Tightening file permissions..."

sudo chmod 644 /etc/passwd
sudo chmod 644 /etc/group
sudo chmod 600 /etc/shadow
sudo chmod 600 /etc/gshadow
sudo chown root:root /etc/passwd /etc/group /etc/shadow /etc/gshadow

# Ensure /etc/crontab permissions
sudo chmod 600 /etc/crontab 2>/dev/null || true
sudo chmod 700 /etc/cron.d 2>/dev/null || true
sudo chmod 700 /etc/cron.daily 2>/dev/null || true
sudo chmod 700 /etc/cron.hourly 2>/dev/null || true
sudo chmod 700 /etc/cron.weekly 2>/dev/null || true
sudo chmod 700 /etc/cron.monthly 2>/dev/null || true

# -----------------------------------------------------------------------------
# 6. Remove Unnecessary Packages (CIS 2.x)
# -----------------------------------------------------------------------------

echo ">>> [6/10] Removing unnecessary packages..."

REMOVE_PACKAGES=(
  telnet
  rsh-client
  rsh-server
  talk
  xinetd
  nis
  tftp
)

for pkg in "${REMOVE_PACKAGES[@]}"; do
  if dpkg -l "${pkg}" &>/dev/null; then
    sudo apt-get purge -y "${pkg}"
  fi
done

# -----------------------------------------------------------------------------
# 7. Configure Password Policy (CIS 5.4.x)
# -----------------------------------------------------------------------------

echo ">>> [7/10] Configuring password policies..."

# Set password aging (CIS 5.4.1)
sudo sed -i 's/^PASS_MAX_DAYS.*/PASS_MAX_DAYS   365/' /etc/login.defs
sudo sed -i 's/^PASS_MIN_DAYS.*/PASS_MIN_DAYS   1/' /etc/login.defs
sudo sed -i 's/^PASS_WARN_AGE.*/PASS_WARN_AGE   7/' /etc/login.defs

# Default umask (CIS 5.4.4)
sudo sed -i 's/^UMASK.*/UMASK           027/' /etc/login.defs

# -----------------------------------------------------------------------------
# 8. Restrict core dumps (CIS 1.5.1)
# -----------------------------------------------------------------------------

echo ">>> [8/10] Restricting core dumps..."

cat <<'EOF' | sudo tee /etc/security/limits.d/99-cis-coredump.conf > /dev/null
* hard core 0
EOF

echo "fs.suid_dumpable = 0" | sudo tee /etc/sysctl.d/99-cis-coredump.conf > /dev/null
sudo sysctl -p /etc/sysctl.d/99-cis-coredump.conf

# Disable core dump storage in systemd
sudo mkdir -p /etc/systemd/coredump.conf.d
cat <<'EOF' | sudo tee /etc/systemd/coredump.conf.d/disable.conf > /dev/null
[Coredump]
Storage=none
ProcessSizeMax=0
EOF

# -----------------------------------------------------------------------------
# 9. Enable automatic security updates (CIS 1.9)
# -----------------------------------------------------------------------------

echo ">>> [9/10] Enabling unattended security upgrades..."

sudo apt-get install -y unattended-upgrades
sudo dpkg-reconfigure -plow unattended-upgrades || true

cat <<'EOF' | sudo tee /etc/apt/apt.conf.d/20auto-upgrades > /dev/null
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
APT::Periodic::AutocleanInterval "7";
EOF

# -----------------------------------------------------------------------------
# 10. Restrict root login and secure su (CIS 5.6 / 5.7)
# -----------------------------------------------------------------------------

echo ">>> [10/10] Restricting root access..."

# Restrict su to members of the sudo group (CIS 5.7)
if ! grep -q "auth required pam_wheel.so" /etc/pam.d/su; then
  echo "auth required pam_wheel.so use_uid group=sudo" | sudo tee -a /etc/pam.d/su > /dev/null
fi

echo ">>> [harden] OS hardening complete."
echo ">>> NOTE: Run a CIS benchmark audit tool (Lynis, OpenSCAP) for full compliance validation."
