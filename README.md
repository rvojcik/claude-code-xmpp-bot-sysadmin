# Claude Server-Side Agent

Autonomous server administration powered by Claude Code, controlled via XMPP with OMEMO end-to-end encryption.

Send a message to your XMPP bot — Claude analyzes the request, executes server admin tasks autonomously, and reports back. Scheduled tasks are supported via cron and a file-based spool queue.

## Architecture

```
┌─────────────────┐     OMEMO      ┌──────────────────┐     CLI      ┌─────────────────┐
│  XMPP Client    │◄──────────────►│  xmpp-claude-bot │────────────►│  Claude Code     │
│  (Conversations,│   encrypted    │  (Python)        │  subprocess  │  (CLI agent)     │
│   Gajim, etc.)  │                │                  │              │                  │
└─────────────────┘                └──────┬───────────┘              └────────┬────────┘
                                          │                                   │
                                   ┌──────┴───────────┐              ┌────────┴────────┐
                                   │  Task Spool Dir   │              │  Agent System   │
                                   │  (cron → .task)   │              │  (.claude/)     │
                                   └──────────────────┘              └─────────────────┘
                                                                       │
                                                              ┌────────┼────────┐
                                                              ▼        ▼        ▼
                                                          monitor  service  security
                                                          config   disk     logs
                                                          packages ...
```

### Components

| Component | Description |
|---|---|
| `xmpp-claude-bot.py` | XMPP bot with OMEMO encryption, receives commands, calls Claude CLI, sends replies |
| `xmpp-task.sh` | CLI helper to queue tasks via spool directory (for cron jobs) |
| `CLAUDE.md` | Master instructions — safety rules, allowed/forbidden operations, protocols |
| `.claude/settings.json` | Claude Code permissions — allow-all with explicit deny for destructive commands |
| `.claude/agents/` | 8 specialized agents for different server admin domains |
| `setup-server.sh` | Prepares target server directories and log rotation |

### Agents

| Agent | Model | Purpose |
|---|---|---|
| **server-admin** | opus | Master orchestrator — receives requests, delegates to specialists |
| **server-monitor** | sonnet | Health checks, resource monitoring, alerting with thresholds |
| **service-manager** | sonnet | Systemd, Docker, Kubernetes service lifecycle management |
| **security-auditor** | sonnet | Security posture analysis, audit, hardening recommendations |
| **log-analyst** | sonnet | Log investigation, error correlation, incident root cause analysis |
| **package-manager** | sonnet | APT/YUM package install/update, Docker images, Helm charts |
| **config-manager** | sonnet | Config editing with mandatory backup-before-edit protocol |
| **disk-manager** | sonnet | Disk usage analysis, safe cleanup, storage management |

## Safety Model

Claude operates **fully autonomously** for routine tasks but has strict restrictions:

### Allowed (no confirmation needed)
- Read anything: logs, configs, metrics, status
- Restart/reload services
- Install/upgrade packages
- Edit configs (always creates timestamped backup first)
- Clean safe temp files, apt cache, old logs, dangling Docker images
- Renew Let's Encrypt certificates

### Forbidden (requires operator confirmation via XMPP)
- Delete files in `/etc`, `/var/lib/`, `/home`, `/boot`, `/root`
- Modify firewall, SSH, sudoers, passwd/shadow
- Stop sshd, networking, or firewall
- Reboot, shutdown, format disks
- Delete Docker volumes, Kubernetes namespaces/PVCs
- Change network config (IPs, DNS, routing)
- Scale production workloads to zero

### Mandatory Protocols
- **Backup before edit**: `cp file file.bak.$(date +%Y%m%d_%H%M%S)`
- **Action logging**: Every state change → `/var/log/claude-agent/actions.log`
- **Config validation**: `nginx -t`, `docker compose config`, `kubectl --dry-run` before applying

## Prerequisites

- **Python 3.10+**
- **Claude Code CLI** installed (`~/.local/bin/claude` or via npm)
- **XMPP account** for the bot (any Jabber server)
- **XMPP client** with OMEMO support (Conversations, Gajim, Dino, etc.)

## Installation

### 1. Clone the repository

```bash
git clone <repo-url> claude-server-side-agent
cd claude-server-side-agent
```

### 2. Create Python virtual environment

```bash
python3 -m venv venv
source venv/bin/activate
pip install -r requirements.txt
```

### 3. Configure environment

```bash
cp env-example env
```

Edit `env` with your values:

```bash
BOT_JID=claude@your-xmpp-server.tld       # XMPP account for the bot
BOT_PASSWORD=your-bot-password              # Bot's XMPP password
XMPP_SERVER=your-xmpp-server.tld           # XMPP server hostname
ALLOWED_JID=you@your-xmpp-server.tld       # Only this JID can talk to the bot
CLAUDE_CMD=/home/user/.local/bin/claude     # Path to Claude Code CLI binary
OMEMO_DATA_PATH=/home/user/.local/share/claude-xmpp-bot/omemo.json
TASK_SPOOL_DIR=/home/user/.local/share/claude-xmpp-bot/tasks
TASK_POLL_INTERVAL=10                       # Seconds between spool directory checks
```

### 4. Prepare the server

```bash
sudo ./setup-server.sh
```

This creates:
- `/var/log/claude-agent/` — action logs
- `/var/backups/claude-agent/` — config backups
- `/opt/claude-scripts/` — scripts managed by Claude
- Log rotation via `/etc/logrotate.d/claude-agent`

### 5. Run the bot

```bash
source venv/bin/activate
set -a && source env && set +a
python3 xmpp-claude-bot.py
```

### 6. (Optional) Run as systemd service

```bash
sudo tee /etc/systemd/system/claude-xmpp-bot.service > /dev/null << EOF
[Unit]
Description=Claude XMPP Bot
After=network.target

[Service]
Type=simple
User=$(whoami)
WorkingDirectory=$(pwd)
EnvironmentFile=$(pwd)/env
ExecStart=$(pwd)/venv/bin/python3 $(pwd)/xmpp-claude-bot.py
Restart=always
RestartSec=10

[Install]
WantedBy=multi-user.target
EOF

sudo systemctl daemon-reload
sudo systemctl enable --now claude-xmpp-bot
```

## Usage

### Interactive via XMPP

Open your XMPP client and message the bot:

```
You:   Check if everything is OK on the server
Bot:   STATUS: OK
       CPU Load: 0.45 (4 cores) ...

You:   Install htop and iotop
Bot:   STATUS: OK
       Installed: htop 3.3.0, iotop 0.6-43 ...

You:   Nginx is returning 502, fix it
Bot:   STATUS: OK
       Root cause: PHP-FPM was down
       Action: Restarted php8.1-fpm
       Nginx is now returning 200 ...
```

### Bot Commands

| Command | Description |
|---|---|
| `/reset` | Clear conversation history, start fresh session |
| `/status` | Show current session ID and encryption status |
| `/sendfile /path/to/file` | Send a file via encrypted HTTP upload |

### Scheduled Tasks via Cron

Use `xmpp-task.sh` to queue tasks that the bot picks up and executes:

```bash
# Morning health report at 8:00
0 8 * * * /path/to/xmpp-task.sh "Give me a system health report: CPU, memory, disk, failed services, and any issues."

# Disk check every 30 minutes
*/30 * * * * /path/to/xmpp-task.sh "Check disk usage. If any partition is above 80%, warn me."

# Security scan weekly on Sunday
0 2 * * 0 /path/to/xmpp-task.sh "Run a full security audit of this server."

# Certificate expiry check daily
0 9 * * * /path/to/xmpp-task.sh "Check all SSL certificate expiry dates. Alert if any expire within 14 days."
```

Queue a task manually:

```bash
./xmpp-task.sh "restart the nginx service and check if it's healthy"
```

Or pipe from stdin:

```bash
echo "check what's using all the disk space on /var" | ./xmpp-task.sh
```

## File Structure

```
claude-server-side-agent/
├── xmpp-claude-bot.py              # XMPP bot with OMEMO encryption
├── xmpp-task.sh                    # Task spool helper for cron
├── requirements.txt                # Python dependencies
├── env-example                     # Environment template
├── setup-server.sh                 # Server preparation script
├── CLAUDE.md                       # Master safety rules & instructions
├── README.md
├── .gitignore
└── .claude/
    ├── settings.json               # Claude Code permissions
    └── agents/
        ├── server-admin.md         # Master orchestrator
        ├── server-monitor.md       # Monitoring & health checks
        ├── service-manager.md      # Service lifecycle
        ├── security-auditor.md     # Security audit
        ├── log-analyst.md          # Log analysis
        ├── package-manager.md      # Package management
        ├── config-manager.md       # Configuration management
        └── disk-manager.md         # Disk & storage management
```

## Security Considerations

- **OMEMO encryption**: All XMPP messages are end-to-end encrypted (falls back to plaintext only if OMEMO fails)
- **Single operator**: Only the `ALLOWED_JID` can interact with the bot — all other senders are rejected
- **No credentials in code**: All secrets are in the `env` file (excluded from git)
- **Action audit trail**: Every state-changing operation is logged with timestamp and command
- **Backup-before-edit**: Configs are backed up before modification
- **Destructive command deny-list**: `rm -rf /`, `dd`, `mkfs`, `shutdown`, etc. are blocked at the permission level
- **Blind Trust Before Verification (BTBV)**: OMEMO devices are auto-trusted for bot convenience — acceptable for a controlled single-operator setup

## Customization

### Adding a new agent

Create `.claude/agents/your-agent.md`:

```markdown
---
name: your-agent
description: "Description of what this agent does and when to use it."
model: sonnet
color: green
---

Your agent's system prompt and instructions here.
```

### Adjusting permissions

Edit `.claude/settings.json` to add or remove allowed/denied commands.

### Changing the Claude model

The bot defaults to `sonnet` for interactive messages (fast responses). To use a different model, change the `--model` flag in the `ask_claude()` function in `xmpp-claude-bot.py`.

## License

MIT
