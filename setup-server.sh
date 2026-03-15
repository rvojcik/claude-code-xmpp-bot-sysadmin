#!/bin/bash
# Setup script for Claude Server-Side Agent
# Run this on each target server to prepare the environment

set -euo pipefail

echo "=== Claude Server-Side Agent Setup ==="

# Create log directory
echo "[1/4] Creating log directory..."
sudo mkdir -p /var/log/claude-agent
sudo touch /var/log/claude-agent/actions.log
sudo chmod 775 /var/log/claude-agent
sudo chmod 664 /var/log/claude-agent/actions.log
# Allow the user running claude to write logs
sudo chown root:$(id -gn) /var/log/claude-agent /var/log/claude-agent/actions.log

# Create backup directory
echo "[2/4] Creating backup directory..."
sudo mkdir -p /var/backups/claude-agent
sudo chmod 775 /var/backups/claude-agent
sudo chown root:$(id -gn) /var/backups/claude-agent

# Create scripts directory
echo "[3/4] Creating scripts directory..."
sudo mkdir -p /opt/claude-scripts
sudo chmod 775 /opt/claude-scripts
sudo chown root:$(id -gn) /opt/claude-scripts

# Create logrotate config
echo "[4/4] Setting up log rotation..."
sudo tee /etc/logrotate.d/claude-agent > /dev/null << 'LOGROTATE'
/var/log/claude-agent/*.log {
    daily
    rotate 30
    compress
    delaycompress
    missingok
    notifempty
    create 664 root adm
}
LOGROTATE

echo ""
echo "=== Setup Complete ==="
echo ""
echo "Directories created:"
echo "  /var/log/claude-agent/     — Action logs"
echo "  /var/backups/claude-agent/ — Config backups"
echo "  /opt/claude-scripts/       — Claude-managed scripts"
echo ""
echo "Next steps:"
echo "  1. Copy .claude/ directory to your project or home directory"
echo "  2. Ensure Claude Code is installed and configured"
echo "  3. Configure your XMPP bot to invoke Claude with this project context"
