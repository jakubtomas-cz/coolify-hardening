> **Use at your own risk.** This script has been tested but every server environment is different. Review the script before running it in production.

# Coolify Server Hardening Script

A bash script that hardens Ubuntu servers (20.04 / 22.04 / 24.04 LTS) running [Coolify](https://coolify.io). Designed to work alongside Coolify without breaking its SSH connectivity, Docker networking, or container management.

## Run Order — Critical

```
1. Provision a fresh Ubuntu server
2. Add your SSH public key to the server (as root)
3. Install Coolify and complete onboarding
4. Run this script: sudo bash coolify-hardening.sh
```

**Do not run this script before Coolify onboarding.** The script disables password authentication — Coolify onboarding must succeed first on a stock server.

## What the Script Does

| # | Area | Details |
|---|------|---------|
| 1 | System updates | Full upgrade + unattended upgrades (security + stable updates, no auto-reboot) |
| 2 | SSH hardening | Key-only root auth, password auth disabled, rate limits, verbose logging |
| 3 | Firewall (UFW) | Deny all incoming by default, allow SSH + all Coolify ports |
| 4 | Fail2Ban | Bans IPs after 3 failed SSH attempts for 1 hour |
| 5 | Kernel/network | SYN flood protection, ICMP hardening, ASLR, dmesg restricted |
| 6 | Filesystem | Restrictive permissions on cron/ssh dirs |
| 7 | Services | Disables avahi-daemon, cups, bluetooth |
| 8 | Password policy | 14-char minimum, complexity requirements, umask 027 |
| 9 | Auditing | auditd monitoring passwd, shadow, sudoers, SSH config, root commands |
| 10 | USB storage | Blacklisted via modprobe |
| 11 | AppArmor | Enabled and enforcing |
| 12 | Login banners | Legal warning displayed on login |

### What is intentionally NOT changed

- **SSH port** — stays on 22 (Coolify depends on it)
- **Root SSH login** — kept as `prohibit-password` (key-only; Coolify depends on it)
- **Docker networking** — untouched; Coolify manages this via Traefik
- **`/run/shm`** — noexec not set; Docker containers require executable shared memory

## Prerequisites

### 1. Generate an SSH key pair (if you don't have one)

On your **local machine**:

```bash
ssh-keygen -t ed25519 -C "your_email@example.com"
```

This creates two files (default location `~/.ssh/`):
- `id_ed25519` — your **private** key (never share this)
- `id_ed25519.pub` — your **public** key (this goes on the server)

### 2. Add your public key to the server

The script disables password authentication permanently. It will abort if `/root/.ssh/authorized_keys` is missing to prevent locking yourself out.

**Option A — Using `ssh-copy-id` (easiest):**

```bash
ssh-copy-id root@your-server-ip
```

**Option B — Manual copy:**

```bash
cat ~/.ssh/id_ed25519.pub | ssh root@your-server-ip "mkdir -p ~/.ssh && chmod 700 ~/.ssh && cat >> ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys"
```

**Option C — VPS provider dashboard:**

Most providers (Hetzner, DigitalOcean, Linode, Vultr, etc.) let you add SSH keys via their web UI during server creation — this is the easiest option if you're provisioning a new server.

Verify key-based login works before continuing:

```bash
ssh root@your-server-ip   # must not ask for a password
```

If it still asks for a password, fix this before proceeding.

### 3. Install Coolify and complete onboarding

SSH into your server as root and run the official Coolify install script:

```bash
curl -fsSL https://cdn.coollabs.io/coolify/install.sh | bash
```

Once installed, open `http://your-server-ip:8000` in your browser and complete the setup wizard:

1. Create your admin account
2. When asked to choose a server, select **This machine**
3. Coolify will verify the SSH connection to itself — this must succeed before you continue
4. Deploy a test app to confirm Docker networking works correctly

> Coolify onboarding must fully succeed on the stock server before running the hardening script. The hardening script disables password auth and locks down SSH in ways that can interfere with a first-time setup.

## Running the Script

### Option A — Download directly on the server (recommended)

SSH into your server with:

```bash
ssh root@your-server-ip
```

Then run:

```bash
curl -o coolify-hardening.sh https://raw.githubusercontent.com/jakubtomas-cz/coolify-hardening/main/coolify-hardening.sh
sudo bash coolify-hardening.sh
```

### Option B — Clone locally and transfer

### 1. Clone the repo to your local machine

```bash
git clone https://github.com/jakubtomas-cz/coolify-hardening.git
cd coolify-hardening
```

### 2. Transfer the script to the server

```bash
scp coolify-hardening.sh root@your-server-ip:/root/
```

### 3. SSH into the server

```bash
ssh root@your-server-ip
```

### 4. Run the script

```bash
chmod +x coolify-hardening.sh
sudo bash coolify-hardening.sh
```

## After Running the Script

### 1. Verify SSH still works (before closing your current session)

Open a **new terminal** and confirm:

```bash
ssh root@your-server-ip
```

Password login should now be rejected. Key-based login should work.

### 2. Reboot

```bash
sudo reboot
```

Then reconnect and verify Coolify is still running:

```bash
ssh root@your-server-ip
docker ps | grep coolify
```

### 3. Verify the Coolify UI

Open `http://your-server-ip:8000` in your browser.

### 4. Exposing container ports

Coolify and Traefik manage container routing automatically. If you need to expose a port outside of Coolify's proxy, add it via UFW:

```bash
sudo ufw allow 3000/tcp   # example
sudo ufw reload
```

## Using on a Remote Server

Coolify can manage additional servers remotely over SSH — Docker is the only requirement on the remote server, not a Coolify installation. This script works on remote servers too.

**Run order for a remote server:**

```
1. Provision a fresh Ubuntu server (remote)
2. Add your SSH public key to the remote server (as root)
3. Add the server in the Coolify UI — copy Coolify's public key and add it to the remote server (see below)
4. Run this script on the remote server: sudo bash coolify-hardening.sh
5. Close Coolify-specific ports that are not needed on a remote server (see below)
```

**Step 3 must happen before running the script.** The script aborts if `/root/.ssh/authorized_keys` is empty — Coolify's SSH key must already be there.

### Copying Coolify's SSH key to the remote server (Step 3)

When you add a new server in the Coolify UI (**Servers → Add a Server**), Coolify displays its public key on that screen — copy it from there. If the key is not shown, you can find it under **Keys & Tokens** in the Coolify UI.

Then on the **remote server**, append it to root's authorized keys:

```bash
mkdir -p /root/.ssh
echo "ssh-ed25519 AAAA..." >> /root/.ssh/authorized_keys   # paste the full key copied from the Coolify UI
chmod 700 /root/.ssh
chmod 600 /root/.ssh/authorized_keys
```

Once the key is in place, return to the Coolify UI and validate the connection.

**Close ports that only belong on the main Coolify server:**

```bash
sudo ufw delete allow 8000/tcp   # Coolify UI
sudo ufw delete allow 6001/tcp   # Coolify websocket
sudo ufw delete allow 6002/tcp   # Coolify terminal
sudo ufw reload
```

Then open any ports your hosted apps need:

```bash
sudo ufw allow 3000/tcp   # example
sudo ufw reload
```

## SSH Config Shortcut (Optional)

Add this to `~/.ssh/config` on your **local machine**:

```
Host myserver
    HostName your-server-ip
    User root
    IdentityFile ~/.ssh/id_ed25519
```

Then connect with:

```bash
ssh myserver
```

## Troubleshooting

### Locked out of SSH

Use your VPS provider's **web console / VNC** to log in directly:

```bash
# Restore the SSH backup
cp /etc/ssh/sshd_config.bak.* /etc/ssh/sshd_config
systemctl restart ssh
```

### Fail2Ban banned your IP

```bash
sudo fail2ban-client status sshd
sudo fail2ban-client set sshd unbanip YOUR_IP
```

### Coolify UI not accessible after hardening

Verify the ports are open:

```bash
sudo ufw status | grep -E "8000|6001|6002"
sudo ss -tlnp | grep 8000
```

If ports are open in UFW but still unreachable, check your VPS provider's external firewall / security group — these are separate from UFW.

### Container has permission errors

AppArmor may be blocking the container:

```bash
sudo aa-status
docker inspect <container-name> | grep AppArmor
```

To debug without AppArmor (temporarily):

```bash
docker run --security-opt apparmor=unconfined ...
```

### Need to re-enable a disabled service

```bash
sudo systemctl enable cups   # example
sudo systemctl start cups
```

## Reviewing the Hardening Log

```bash
ls /var/log/coolify-hardening-*.log
cat /var/log/coolify-hardening-*.log
```

## Reverting SSH Changes

```bash
ls /etc/ssh/sshd_config.bak.*
sudo cp /etc/ssh/sshd_config.bak.YYYY-MM-DD /etc/ssh/sshd_config
sudo systemctl restart ssh
```

## License

MIT
