#!/bin/bash
# Ubuntu NAS Setup Script
# Installs: Samba, Tailscale, UFW (firewall) rules
# Run: sudo bash setup-ubuntu-nas.sh

set -euo pipefail

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

log_info() { echo -e "${GREEN}[INFO]${NC} $1"; }
log_warn() { echo -e "${YELLOW}[WARN]${NC} $1"; }
log_error() { echo -e "${RED}[ERROR]${NC} $1"; }

# Root check
if [ "$EUID" -ne 0 ]; then
    log_error "Please run as root: sudo bash $0"
    exit 1
fi

echo -e "${BLUE}"
echo "=================================="
echo "  Ubuntu NAS Setup (Samba + VPN)"
echo "=================================="
echo -e "${NC}"

# --- 1. Update ---
log_info "Updating package lists..."
apt-get update -qq

# --- 2. Samba ---
log_info "Installing Samba..."
apt-get install -y -qq samba samba-common-bin

# Backup original config
if [ -f /etc/samba/smb.conf ] && [ ! -f /etc/samba/smb.conf.bak ]; then
    cp /etc/samba/smb.conf /etc/samba/smb.conf.bak
    log_info "Backed up original smb.conf"
fi

# --- 3. Interactive Config ---
echo ""
read -p "Enter Samba username (system user): " SMB_USER
if [ -z "$SMB_USER" ]; then
    log_error "Username cannot be empty"
    exit 1
fi

# Create system user if missing
if ! id "$SMB_USER" &>/dev/null; then
    log_warn "User '$SMB_USER' does not exist. Creating..."
    useradd -m -s /bin/bash "$SMB_USER"
    log_info "Created system user: $SMB_USER"
    echo "Set a system password for $SMB_USER:"
    passwd "$SMB_USER"
fi

read -p "Enter share name [NAS]: " SHARE_NAME
SHARE_NAME=${SHARE_NAME:-NAS}

read -p "Enter share path [/srv/nas]: " SHARE_PATH
SHARE_PATH=${SHARE_PATH:-/srv/nas}

# Create share directory
mkdir -p "$SHARE_PATH"
chown "$SMB_USER:$SMB_USER" "$SHARE_PATH" || chown "$SMB_USER:" "$SHARE_PATH" || true
chmod 775 "$SHARE_PATH"
log_info "Created share directory: $SHARE_PATH"

# Write Samba config
cat > /etc/samba/smb.conf <<EOF
[global]
   workgroup = WORKGROUP
   server string = Ubuntu NAS
   security = user
   map to guest = never
   server min protocol = SMB2
   client min protocol = SMB2
   unix extensions = yes
   browseable = yes
   dns proxy = no
   log file = /var/log/samba/log.%m
   max log size = 1000
   panic action = /usr/share/samba/panic-action %d
   server role = standalone server
   passdb backend = tdbsam
   obey pam restrictions = yes
   unix password sync = yes
   passwd program = /usr/bin/passwd %u
   passwd chat = *Enter\snew\s*\spassword:* %n\n *Retype\snew\s*\spassword:* %n\n *password\supdated\ssuccessfully* .
   pam password change = yes

[$SHARE_NAME]
   comment = NAS Share
   path = $SHARE_PATH
   browseable = yes
   read only = no
   guest ok = no
   valid users = $SMB_USER
   create mask = 0664
   directory mask = 0775
   force user = $SMB_USER
   force group = $SMB_USER
EOF

# Set Samba password
echo ""
log_info "Set Samba password for $SMB_USER (can differ from system password):"
smbpasswd -a "$SMB_USER" || true

# Restart Samba
systemctl restart smbd nmbd
systemctl enable smbd nmbd
log_info "Samba restarted and enabled"

# --- 4. Tailscale ---
log_info "Installing Tailscale..."
curl -fsSL https://tailscale.com/install.sh | sh
log_info "Tailscale installed"

# --- 5. Firewall ---
log_info "Configuring UFW firewall..."

# Reset to safe defaults
ufw default deny incoming
ufw default allow outgoing

# SSH - critical, don't lock out
ufw allow 22/tcp comment 'SSH'

# Samba - restrict to private networks only
ufw allow from 192.168.0.0/16 to any port 445 proto tcp comment 'Samba LAN'
ufw allow from 10.0.0.0/8 to any port 445 proto tcp comment 'Samba LAN'
ufw allow from 172.16.0.0/12 to any port 445 proto tcp comment 'Samba LAN'
ufw allow from 100.64.0.0/10 to any port 445 proto tcp comment 'Samba Tailscale'
ufw allow from 127.0.0.1 to any port 445 proto tcp comment 'Samba Localhost'

# Tailscale WireGuard
ufw allow 41641/udp comment 'Tailscale'

# Enable
ufw --force enable
log_info "UFW enabled"

# --- 6. Summary ---
TAILSCALE_IP=$(tailscale ip -4 2>/dev/null || echo "Not yet available")

echo ""
echo -e "${GREEN}==================================${NC}"
echo -e "${GREEN}      SETUP COMPLETE!${NC}"
echo -e "${GREEN}==================================${NC}"
echo ""
echo "Share Name: $SHARE_NAME"
echo "Share Path: $SHARE_PATH"
echo "Samba User: $SMB_USER"
echo ""
echo -e "${YELLOW}NEXT STEPS:${NC}"
echo ""
echo "1. Authenticate Tailscale:"
echo "   sudo tailscale up"
echo "   (Open the link in browser, sign in)"
echo ""
echo "2. Get your Tailscale IP:"
echo "   tailscale ip -4"
echo ""
echo "3. On MacBooks, install Tailscale:"
echo "   https://tailscale.com/download"
echo "   Sign in with the SAME account"
echo ""
echo "4. In Finder, press Cmd+K and enter:"
echo "   smb://<tailscale-ip>"
echo ""
echo -e "${YELLOW}TROUBLESHOOTING:${NC}"
echo "- If locked out by firewall, run from physical console:"
echo "  sudo ufw disable"
echo "- To check Samba status:"
echo "  sudo systemctl status smbd"
echo "- To see Tailscale status:"
echo "  sudo tailscale status"
echo ""
echo -e "${GREEN}Done!${NC}"
