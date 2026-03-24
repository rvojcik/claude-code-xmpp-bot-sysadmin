#!/bin/bash
# ============================================================================
# Claude Server-Side Agent — Installer
# One-command setup: curl -sL <raw-url>/install.sh | bash
# Or: git clone <repo> && cd claude-server-side-agent && ./install.sh
# ============================================================================
set -euo pipefail

# ── Configuration ───────────────────────────────────────────────────────────
INSTALL_DIR="${CLAUDE_AGENT_DIR:-$HOME/claude-server-side-agent}"
REPO_URL="${CLAUDE_AGENT_REPO:-https://github.com/OWNER/claude-server-side-agent.git}"
VENV_DIR="$INSTALL_DIR/.venv"
DATA_DIR="$HOME/.local/share/claude-xmpp-bot"
SERVICE_NAME="claude-xmpp-bot"

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
NC='\033[0m'

info()  { echo -e "${CYAN}[INFO]${NC}  $*"; }
ok()    { echo -e "${GREEN}[OK]${NC}    $*"; }
warn()  { echo -e "${YELLOW}[WARN]${NC}  $*"; }
error() { echo -e "${RED}[ERROR]${NC} $*" >&2; }
ask()   { read -rp "$(echo -e "${CYAN}[?]${NC} $1: ")" "$2"; }

# ── Pre-flight checks ──────────────────────────────────────────────────────
echo ""
echo "============================================"
echo "  Claude Server-Side Agent — Installer"
echo "============================================"
echo ""

MISSING=()
command -v python3 >/dev/null 2>&1 || MISSING+=("python3")
command -v pip3    >/dev/null 2>&1 || command -v python3 -m pip >/dev/null 2>&1 || MISSING+=("python3-pip")
command -v git     >/dev/null 2>&1 || MISSING+=("git")

if [ ${#MISSING[@]} -gt 0 ]; then
    error "Missing required packages: ${MISSING[*]}"
    echo ""
    info "Install them with:"
    echo "  sudo apt install -y ${MISSING[*]}   # Debian/Ubuntu"
    echo "  sudo yum install -y ${MISSING[*]}   # RHEL/CentOS"
    exit 1
fi

PYTHON_VERSION=$(python3 -c 'import sys; print(f"{sys.version_info.major}.{sys.version_info.minor}")')
PYTHON_MAJOR=$(echo "$PYTHON_VERSION" | cut -d. -f1)
PYTHON_MINOR=$(echo "$PYTHON_VERSION" | cut -d. -f2)
if [ "$PYTHON_MAJOR" -lt 3 ] || { [ "$PYTHON_MAJOR" -eq 3 ] && [ "$PYTHON_MINOR" -lt 10 ]; }; then
    error "Python 3.10+ required, found $PYTHON_VERSION"
    exit 1
fi
ok "Python $PYTHON_VERSION"

# ── Check Claude Code CLI ──────────────────────────────────────────────────
CLAUDE_CMD=""
for candidate in "$HOME/.local/bin/claude" "/usr/local/bin/claude" "$(command -v claude 2>/dev/null)"; do
    if [ -n "$candidate" ] && [ -x "$candidate" ]; then
        CLAUDE_CMD="$candidate"
        break
    fi
done

if [ -z "$CLAUDE_CMD" ]; then
    warn "Claude Code CLI not found."
    echo ""
    echo "  Install it with:  npm install -g @anthropic-ai/claude-code"
    echo "  Or:               curl -fsSL https://claude.ai/install.sh | sh"
    echo ""
    ask "Path to claude binary (or press Enter to install later)" CLAUDE_CMD
    if [ -z "$CLAUDE_CMD" ]; then
        CLAUDE_CMD="$HOME/.local/bin/claude"
        warn "Defaulting to $CLAUDE_CMD — make sure it exists before running the bot."
    fi
else
    ok "Claude CLI: $CLAUDE_CMD"
fi

# ── Clone or use existing directory ─────────────────────────────────────────
if [ -f "./xmpp-claude-bot.py" ] && [ -f "./CLAUDE.md" ]; then
    info "Running from existing project directory"
    INSTALL_DIR="$(pwd)"
elif [ -d "$INSTALL_DIR/.git" ]; then
    info "Updating existing installation at $INSTALL_DIR"
    git -C "$INSTALL_DIR" pull --ff-only || warn "Git pull failed — using existing files"
else
    info "Cloning repository to $INSTALL_DIR"
    git clone "$REPO_URL" "$INSTALL_DIR"
fi

cd "$INSTALL_DIR"

# ── Python virtual environment ──────────────────────────────────────────────
info "Setting up Python virtual environment..."
python3 -m venv "$VENV_DIR"
"$VENV_DIR/bin/pip" install --quiet --upgrade pip
"$VENV_DIR/bin/pip" install --quiet -r requirements.txt
ok "Python dependencies installed"

# ── Environment file ────────────────────────────────────────────────────────
if [ ! -f "$INSTALL_DIR/env" ]; then
    echo ""
    echo "─── XMPP Bot Configuration ───"
    echo ""

    ask "Bot JID (e.g. claude@your-server.tld)" BOT_JID_VAL
    ask "Bot password" BOT_PASSWORD_VAL
    ask "XMPP server hostname" XMPP_SERVER_VAL
    ask "Your JID — only this account can talk to the bot" ALLOWED_JID_VAL

    cat > "$INSTALL_DIR/env" << ENVEOF
BOT_JID=${BOT_JID_VAL}
BOT_PASSWORD=${BOT_PASSWORD_VAL}
XMPP_SERVER=${XMPP_SERVER_VAL}
ALLOWED_JID=${ALLOWED_JID_VAL}
CLAUDE_CMD=${CLAUDE_CMD}
OMEMO_DATA_PATH=${DATA_DIR}/omemo.json
TASK_SPOOL_DIR=${DATA_DIR}/tasks
TASK_POLL_INTERVAL=10
ENVEOF

    chmod 600 "$INSTALL_DIR/env"
    ok "Environment file created (permissions: 600)"
else
    ok "Environment file already exists — skipping"
fi

# ── Data directories ────────────────────────────────────────────────────────
mkdir -p "$DATA_DIR/tasks"
ok "Data directory: $DATA_DIR"

# ── Server directories (needs sudo) ────────────────────────────────────────
echo ""
info "Creating server directories (requires sudo)..."

sudo mkdir -p /var/log/claude-agent
sudo touch /var/log/claude-agent/actions.log
sudo chmod 775 /var/log/claude-agent
sudo chmod 664 /var/log/claude-agent/actions.log
sudo chown "root:$(id -gn)" /var/log/claude-agent /var/log/claude-agent/actions.log

sudo mkdir -p /var/backups/claude-agent
sudo chmod 775 /var/backups/claude-agent
sudo chown "root:$(id -gn)" /var/backups/claude-agent

sudo mkdir -p /opt/claude-scripts
sudo chmod 775 /opt/claude-scripts
sudo chown "root:$(id -gn)" /opt/claude-scripts

# Log rotation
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

ok "Server directories and log rotation configured"

# ── Systemd service ─────────────────────────────────────────────────────────
echo ""
read -rp "$(echo -e "${CYAN}[?]${NC} Install as systemd service? [Y/n]: ")" INSTALL_SERVICE
INSTALL_SERVICE="${INSTALL_SERVICE:-Y}"

if [[ "$INSTALL_SERVICE" =~ ^[Yy] ]]; then
    read -rp "$(echo -e "${CYAN}[?]${NC} Install as (u)ser service or (s)ystem service? [u/s]: ")" SERVICE_TYPE
    SERVICE_TYPE="${SERVICE_TYPE:-u}"

    if [[ "$SERVICE_TYPE" =~ ^[Ss] ]]; then
        # System-level service (requires sudo, runs as current user)
        sudo tee "/etc/systemd/system/${SERVICE_NAME}.service" > /dev/null << SERVICEEOF
[Unit]
Description=Claude XMPP Bot — Server-Side Agent
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=$(whoami)
Group=$(id -gn)
WorkingDirectory=${INSTALL_DIR}
EnvironmentFile=${INSTALL_DIR}/env
ExecStart=${VENV_DIR}/bin/python3 ${INSTALL_DIR}/xmpp-claude-bot.py
Restart=always
RestartSec=5

# Security hardening
NoNewPrivileges=false
ProtectSystem=false
PrivateTmp=false

[Install]
WantedBy=multi-user.target
SERVICEEOF

        sudo systemctl daemon-reload
        ok "System service installed: ${SERVICE_NAME}"

        read -rp "$(echo -e "${CYAN}[?]${NC} Start the bot now? [Y/n]: ")" START_NOW
        START_NOW="${START_NOW:-Y}"
        if [[ "$START_NOW" =~ ^[Yy] ]]; then
            sudo systemctl enable --now "$SERVICE_NAME"
            ok "Bot started!"
            echo ""
            sudo systemctl status "$SERVICE_NAME" --no-pager -l | head -15
        else
            info "Start later with: sudo systemctl enable --now $SERVICE_NAME"
        fi
    else
        # User-level service (no sudo needed, survives logout with lingering)
        UNIT_DIR="$HOME/.config/systemd/user"
        mkdir -p "$UNIT_DIR"

        cat > "$UNIT_DIR/${SERVICE_NAME}.service" << SERVICEEOF
[Unit]
Description=Claude XMPP Bot — Server-Side Agent
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
WorkingDirectory=${INSTALL_DIR}
EnvironmentFile=${INSTALL_DIR}/env
ExecStart=${VENV_DIR}/bin/python3 ${INSTALL_DIR}/xmpp-claude-bot.py
Restart=always
RestartSec=5

[Install]
WantedBy=default.target
SERVICEEOF

        systemctl --user daemon-reload
        ok "User service installed: ${SERVICE_NAME}"

        # Enable lingering so the service runs even when not logged in
        if ! loginctl show-user "$(whoami)" 2>/dev/null | grep -q "Linger=yes"; then
            info "Enabling lingering so the bot runs after logout..."
            sudo loginctl enable-linger "$(whoami)" 2>/dev/null || \
                loginctl enable-linger "$(whoami)" 2>/dev/null || \
                warn "Could not enable lingering — bot may stop when you log out"
        fi

        read -rp "$(echo -e "${CYAN}[?]${NC} Start the bot now? [Y/n]: ")" START_NOW
        START_NOW="${START_NOW:-Y}"
        if [[ "$START_NOW" =~ ^[Yy] ]]; then
            systemctl --user enable --now "$SERVICE_NAME"
            ok "Bot started!"
            echo ""
            systemctl --user status "$SERVICE_NAME" --no-pager -l | head -15
        else
            info "Start later with: systemctl --user enable --now $SERVICE_NAME"
        fi
    fi
else
    info "Skipped systemd setup. Run manually with:"
    echo "  cd $INSTALL_DIR && source .venv/bin/activate && set -a && source env && set +a && python3 xmpp-claude-bot.py"
fi

# ── Cron examples ───────────────────────────────────────────────────────────
TASK_SCRIPT="$INSTALL_DIR/xmpp-task.sh"
chmod +x "$TASK_SCRIPT"

if [[ "$SERVICE_TYPE" =~ ^[Ss] ]]; then
    SYSTEMCTL_CMD="sudo systemctl"
else
    SYSTEMCTL_CMD="systemctl --user"
fi

echo ""
echo "============================================"
echo "  Installation Complete!"
echo "============================================"
echo ""
echo "  Install dir:  $INSTALL_DIR"
echo "  Bot service:  $SYSTEMCTL_CMD status $SERVICE_NAME"
echo "  Bot logs:     journalctl $( [[ "$SERVICE_TYPE" =~ ^[Ss] ]] && echo "-u" || echo "--user -u" ) $SERVICE_NAME -f"
echo "  Action log:   /var/log/claude-agent/actions.log"
echo "  Backups:      /var/backups/claude-agent/"
echo ""
echo "  Queue a task: $TASK_SCRIPT \"check server health\""
echo ""
echo "  Example cron entries (edit with: crontab -e):"
echo "  0 8 * * *     $TASK_SCRIPT \"Morning health report: CPU, memory, disk, services.\""
echo "  */30 * * * *  $TASK_SCRIPT \"Check disk usage. Warn if any partition above 80%.\""
echo "  0 2 * * 0     $TASK_SCRIPT \"Run a full security audit.\""
echo ""
