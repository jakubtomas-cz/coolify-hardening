#!/usr/bin/env bash
#
# Coolify Server Hardening Script
# Tested on: Ubuntu 20.04 / 22.04 / 24.04 LTS
#
# Run ORDER matters:
#   1. Provision a fresh Ubuntu server
#   2. Install Coolify and complete onboarding: https://coolify.io/docs/installation
#   3. Run this script: sudo bash coolify-hardening.sh
#
# IMPORTANT: Verify key-based SSH login works as root before running.
#            This script disables password authentication.
#
# Run as root: sudo bash coolify-hardening.sh

set -uo pipefail

LOG="/var/log/coolify-hardening-$(date +%F_%T).log"
log()  { echo -e "\033[1;36m[$(date +%T)]\033[0m \033[1m$*\033[0m" | tee -a "$LOG"; }
warn() { echo -e "\033[1;33m[$(date +%T)] WARN: $*\033[0m" | tee -a "$LOG"; }

if [[ $EUID -ne 0 ]]; then
  echo "ERROR: Run this script as root (sudo)." >&2
  exit 1
fi

# -------------------------------------------------------------------
# Pre-flight: verify key-based SSH is in place before locking down
# -------------------------------------------------------------------
if [[ ! -f /root/.ssh/authorized_keys ]] || [[ ! -s /root/.ssh/authorized_keys ]]; then
  echo ""
  echo "ERROR: /root/.ssh/authorized_keys is missing or empty."
  echo "       Add your public key first — this script disables password auth."
  echo "       From your local machine: ssh-copy-id root@<server-ip>"
  exit 1
fi

log "=== Coolify Server Hardening Started ==="

# -------------------------------------------------------------------
# 1. System Updates
# -------------------------------------------------------------------
log "--- Updating system packages ---"
apt-get update -y
apt-get upgrade -y
apt-get dist-upgrade -y
apt-get autoremove -y

# -------------------------------------------------------------------
# 2. Automatic Security Updates
# -------------------------------------------------------------------
log "--- Enabling unattended security upgrades ---"
apt-get install -y unattended-upgrades

# Schedule: refresh lists daily, download and apply upgrades daily, clean weekly
cat > /etc/apt/apt.conf.d/20auto-upgrades <<'EOF'
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Download-Upgradeable-Packages "1";
APT::Periodic::Unattended-Upgrade "1";
APT::Periodic::AutocleanInterval "7";
EOF

# Policy: which origins to auto-upgrade and how to behave
cat > /etc/apt/apt.conf.d/50unattended-upgrades <<'EOF'
Unattended-Upgrade::Allowed-Origins {
    "${distro_id}:${distro_codename}";
    "${distro_id}:${distro_codename}-security";
    "${distro_id}ESMApps:${distro_codename}-apps-security";
    "${distro_id}ESM:${distro_codename}-infra-security";
    "${distro_id}:${distro_codename}-updates";
};
Unattended-Upgrade::Package-Blacklist {};
Unattended-Upgrade::DevRelease "false";
Unattended-Upgrade::AutoFixInterruptedDpkg "true";
Unattended-Upgrade::MinimalSteps "true";
Unattended-Upgrade::Remove-Unused-Dependencies "true";
Unattended-Upgrade::Automatic-Reboot "false";
Unattended-Upgrade::Mail "";
Unattended-Upgrade::MailReport "only-on-error";
EOF

# Ensure the systemd timers that drive unattended-upgrades are active
systemctl enable --now apt-daily.timer apt-daily-upgrade.timer

# -------------------------------------------------------------------
# 3. SSH Hardening
#    - Root login kept (Coolify requires SSH access as root)
#    - Port 22 kept (Coolify onboarding uses host.docker.internal:22)
#    - Password auth disabled — key-only from here on
# -------------------------------------------------------------------
log "--- Hardening SSH ---"
SSHD_CONFIG="/etc/ssh/sshd_config"
cp "$SSHD_CONFIG" "${SSHD_CONFIG}.bak.$(date +%F)"

configure_ssh() {
  local key="$1" value="$2"
  if grep -qE "^\s*#?\s*${key}\b" "$SSHD_CONFIG"; then
    sed -i "s|^\s*#\?\s*${key}\b.*|${key} ${value}|" "$SSHD_CONFIG"
  else
    echo "${key} ${value}" >> "$SSHD_CONFIG"
  fi
}

configure_ssh "PermitRootLogin"        "prohibit-password"   # key-only root login
configure_ssh "PasswordAuthentication" "no"
configure_ssh "PubkeyAuthentication"   "yes"
configure_ssh "PermitEmptyPasswords"   "no"
configure_ssh "X11Forwarding"          "no"
configure_ssh "MaxAuthTries"           "3"
configure_ssh "ClientAliveInterval"    "300"
configure_ssh "ClientAliveCountMax"    "2"
configure_ssh "LoginGraceTime"         "30"
configure_ssh "LogLevel"               "VERBOSE"

sshd -t && systemctl restart ssh
log "SSH hardened — root key-only login, password auth disabled."

# -------------------------------------------------------------------
# 4. Firewall (UFW)
#    No iptables:false — Coolify manages Docker networking via Traefik
# -------------------------------------------------------------------
log "--- Configuring UFW firewall ---"
apt-get install -y ufw
ufw default deny incoming
ufw default allow outgoing
ufw allow 22/tcp      # SSH (required by Coolify)
ufw allow 80/tcp      # HTTP  (Coolify proxy)
ufw allow 443/tcp     # HTTPS (Coolify proxy)
ufw allow 8000/tcp    # Coolify UI
ufw allow 6001/tcp    # Coolify websocket
ufw allow 6002/tcp    # Coolify terminal
ufw --force enable
log "UFW enabled. Ports open: 22, 80, 443, 8000, 6001, 6002."

# -------------------------------------------------------------------
# 5. Fail2Ban
# -------------------------------------------------------------------
log "--- Installing Fail2Ban ---"
apt-get install -y fail2ban

cat > /etc/fail2ban/jail.local <<EOF
[DEFAULT]
bantime  = 3600
findtime = 600
maxretry = 5
backend  = systemd

[sshd]
enabled  = true
port     = 22
filter   = sshd
maxretry = 3
EOF

systemctl enable fail2ban
systemctl restart fail2ban

# -------------------------------------------------------------------
# 6. Kernel & Network Hardening (sysctl)
# -------------------------------------------------------------------
log "--- Applying sysctl hardening ---"
cat > /etc/sysctl.d/99-hardening.conf <<'EOF'
# IP spoofing protection
net.ipv4.conf.all.rp_filter = 1
net.ipv4.conf.default.rp_filter = 1

# Ignore ICMP redirects
net.ipv4.conf.all.accept_redirects = 0
net.ipv4.conf.default.accept_redirects = 0
net.ipv6.conf.all.accept_redirects = 0
net.ipv6.conf.default.accept_redirects = 0

# Don't send ICMP redirects
net.ipv4.conf.all.send_redirects = 0
net.ipv4.conf.default.send_redirects = 0

# Ignore ICMP broadcast requests
net.ipv4.icmp_echo_ignore_broadcasts = 1

# Log suspicious packets
net.ipv4.conf.all.log_martians = 1
net.ipv4.conf.default.log_martians = 1

# Disable source routing
net.ipv4.conf.all.accept_source_route = 0
net.ipv4.conf.default.accept_source_route = 0
net.ipv6.conf.all.accept_source_route = 0
net.ipv6.conf.default.accept_source_route = 0

# SYN flood protection
net.ipv4.tcp_syncookies = 1
net.ipv4.tcp_max_syn_backlog = 2048
net.ipv4.tcp_synack_retries = 2

# Restrict dmesg and kernel pointers
kernel.dmesg_restrict = 1
kernel.kptr_restrict = 2

# ASLR
kernel.randomize_va_space = 2
EOF

sysctl --system

# -------------------------------------------------------------------
# 7. File System Hardening
# -------------------------------------------------------------------
log "--- Hardening file permissions ---"
chmod 600 /etc/crontab
chmod 700 /etc/cron.d /etc/cron.daily /etc/cron.hourly /etc/cron.weekly /etc/cron.monthly
chmod 700 /etc/ssh

# Skip noexec on /run/shm — Docker containers require executable shared memory
log "Skipping noexec on /run/shm (required by Docker/Coolify containers)."

# -------------------------------------------------------------------
# 8. Disable Unnecessary Services
# -------------------------------------------------------------------
log "--- Disabling unnecessary services ---"
for svc in avahi-daemon cups bluetooth; do
  if systemctl is-enabled "$svc" &>/dev/null; then
    systemctl stop "$svc"
    systemctl disable "$svc"
    log "Disabled: $svc"
  fi
done

# -------------------------------------------------------------------
# 9. Password Policy
# -------------------------------------------------------------------
log "--- Hardening password policy ---"
apt-get install -y libpam-pwquality
cat > /etc/security/pwquality.conf <<'EOF'
minlen = 14
dcredit = -1
ucredit = -1
ocredit = -1
lcredit = -1
maxrepeat = 3
EOF

sed -i 's/^UMASK.*/UMASK 027/' /etc/login.defs 2>/dev/null || true

# -------------------------------------------------------------------
# 10. Audit & Logging
# -------------------------------------------------------------------
log "--- Setting up auditd ---"
apt-get install -y auditd audispd-plugins 2>/dev/null || apt-get install -y auditd
systemctl enable auditd
systemctl start auditd

cat > /etc/audit/rules.d/hardening.rules <<'EOF'
-w /etc/passwd  -p wa -k identity
-w /etc/group   -p wa -k identity
-w /etc/shadow  -p wa -k identity
-w /etc/sudoers -p wa -k sudoers
-w /etc/sudoers.d/ -p wa -k sudoers
-w /etc/ssh/sshd_config -p wa -k sshd_config
-a always,exit -F arch=b64 -F euid=0 -S execve -k root_commands
-a always,exit -F arch=b64 -S mount -S umount2 -k mounts
EOF

augenrules --load

# -------------------------------------------------------------------
# 11. Disable USB Storage
# -------------------------------------------------------------------
echo "blacklist usb-storage" > /etc/modprobe.d/disable-usb-storage.conf

# -------------------------------------------------------------------
# 12. AppArmor
# -------------------------------------------------------------------
log "--- Ensuring AppArmor is active ---"
apt-get install -y apparmor apparmor-utils
systemctl enable apparmor
systemctl start apparmor
log "AppArmor active. If containers hit permission errors: sudo aa-status"

# -------------------------------------------------------------------
# 13. Login Banners
# -------------------------------------------------------------------
BANNER="Authorized access only. All activity is monitored and logged."
echo "$BANNER" > /etc/issue
echo "$BANNER" > /etc/issue.net
configure_ssh "Banner" "/etc/issue.net"
sshd -t && systemctl restart ssh

# -------------------------------------------------------------------
log "=== Hardening Complete. Log: $LOG ==="
echo ""
echo "IMPORTANT post-run steps:"
echo "  1. Verify SSH still works (open a new terminal before closing this one):"
echo "     ssh root@<server-ip>"
echo "  2. Reboot to apply all kernel/module changes:"
echo "     sudo reboot"
echo "  3. After reboot, verify Coolify UI is accessible: http://<server-ip>:8000"
echo "  4. To expose a container port, add it via UFW:"
echo "     sudo ufw allow <port>/tcp"
