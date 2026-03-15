# Claude Server-Side Agent

Autonomous server administration powered by Claude Code, controlled via XMPP with OMEMO end-to-end encryption.

Send a message to your XMPP bot — Claude analyzes the request, executes server admin tasks autonomously, and reports back. Scheduled tasks are supported via cron and a file-based spool queue.

## How It Works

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

1. You send a message from your XMPP client (Conversations, Gajim, Dino, etc.)
2. The bot receives it over OMEMO-encrypted XMPP
3. The bot invokes Claude Code CLI as a subprocess with full server access
4. Claude uses its agent system to diagnose, fix, and manage the server
5. The response is sent back to you over encrypted XMPP

Scheduled tasks work the same way — `xmpp-task.sh` writes a `.task` file, the bot picks it up, runs it through Claude, and sends the result to you.

## Features

- **End-to-end encrypted** communication via XMPP OMEMO
- **Single operator** — only your JID can talk to the bot
- **8 specialized agents** for monitoring, services, security, logs, packages, configs, disk, and orchestration
- **Autonomous operation** — Claude handles routine tasks without asking
- **Safety guardrails** — destructive operations require explicit confirmation
- **Audit trail** — every action logged to `/var/log/claude-agent/actions.log`
- **Backup protocol** — configs are backed up before every edit
- **Scheduled tasks** — cron integration via file-based spool queue
- **File sharing** — send/receive files via encrypted HTTP upload (XEP-0363 + XEP-0454)
- **Session continuity** — conversations persist across messages using Claude session IDs

## Agents

The system includes 8 specialized agents that Claude delegates to based on the task:

| Agent | Model | Purpose |
|---|---|---|
| **server-admin** | opus | Master orchestrator — receives requests, delegates to specialists |
| **server-monitor** | sonnet | Health checks, CPU/memory/disk monitoring, alerting with thresholds |
| **service-manager** | sonnet | Systemd, Docker, Kubernetes service lifecycle management |
| **security-auditor** | sonnet | Security posture analysis, user/SSH/firewall audit, hardening |
| **log-analyst** | sonnet | Log investigation, error correlation, incident root cause analysis |
| **package-manager** | sonnet | APT/YUM install/update, Docker images, Helm charts |
| **config-manager** | sonnet | Config editing with mandatory backup-before-edit protocol |
| **disk-manager** | sonnet | Disk usage analysis, safe cleanup, storage management |

## Safety Model

Claude operates **fully autonomously** for routine tasks but has strict restrictions defined in `CLAUDE.md`:

### Allowed — no confirmation needed

- Read anything (logs, configs, metrics, process lists, network state)
- Restart and reload services (systemd, Docker, Kubernetes rolling restarts)
- Install and upgrade packages (apt, yum, pip, Docker images, Helm charts)
- Edit configuration files (always creates a timestamped backup first)
- Clean safe disk space (apt cache, old temp files, dangling Docker images, rotated logs)
- Renew Let's Encrypt certificates
- Create cron jobs, systemd timers, scripts in `/opt/claude-scripts/`

### Forbidden — requires operator confirmation via XMPP

- Delete files in `/etc`, `/var/lib/`, `/home`, `/boot`, `/root`
- Modify firewall, SSH config, sudoers, passwd/shadow
- Stop critical services (sshd, networking, firewall)
- Reboot, shutdown, format disks, write to block devices
- Delete Docker volumes, Kubernetes namespaces/PVCs/CRDs
- Change network configuration (IPs, DNS, routing)
- Scale production workloads to zero
- Run `dist-upgrade` or `do-release-upgrade`

### Enforced Protocols

- **Backup before edit**: `cp file file.bak.$(date +%Y%m%d_%H%M%S)` before every config change
- **Action logging**: Every state-changing command → `/var/log/claude-agent/actions.log`
- **Config validation**: `nginx -t`, `docker compose config`, `kubectl --dry-run` before applying
- **Permission deny-list**: `rm -rf /`, `dd`, `mkfs`, `shutdown`, `shred` blocked at Claude Code level

## Prerequisites

- **Linux server** (Debian/Ubuntu or RHEL/CentOS)
- **Python 3.10+**
- **Claude Code CLI** — [install guide](https://docs.anthropic.com/en/docs/claude-code/overview)
- **Anthropic API key** configured for Claude Code
- **XMPP account** for the bot on any Jabber server
- **XMPP client** with OMEMO support (Conversations, Gajim, Dino, Monal, etc.)

## Quick Install

```bash
git clone https://github.com/OWNER/claude-server-side-agent.git
cd claude-server-side-agent
./install.sh
```

The interactive installer will:

1. Check prerequisites (Python, git, Claude CLI)
2. Create a Python virtual environment and install dependencies
3. Prompt for XMPP credentials and write the `env` file (chmod 600)
4. Create server directories with sudo (`/var/log/claude-agent/`, `/var/backups/claude-agent/`, `/opt/claude-scripts/`)
5. Configure log rotation
6. Optionally install and start a systemd service

## Manual Installation

### 1. Clone and install dependencies

```bash
git clone https://github.com/OWNER/claude-server-side-agent.git
cd claude-server-side-agent
make venv
```

### 2. Configure environment

```bash
cp env-example env
chmod 600 env
```

Edit `env`:

```bash
BOT_JID=claude@your-xmpp-server.tld       # XMPP account for the bot
BOT_PASSWORD=your-bot-password              # Bot's XMPP password
XMPP_SERVER=your-xmpp-server.tld           # XMPP server hostname
ALLOWED_JID=you@your-xmpp-server.tld       # Only this JID can talk to the bot
CLAUDE_CMD=/home/user/.local/bin/claude     # Path to Claude Code CLI
OMEMO_DATA_PATH=/home/user/.local/share/claude-xmpp-bot/omemo.json
TASK_SPOOL_DIR=/home/user/.local/share/claude-xmpp-bot/tasks
TASK_POLL_INTERVAL=10                       # Seconds between spool checks
```

### 3. Prepare the server

```bash
sudo ./setup-server.sh
```

Creates:

| Directory | Purpose |
|---|---|
| `/var/log/claude-agent/` | Action audit logs (with daily rotation, 30 days retention) |
| `/var/backups/claude-agent/` | Timestamped config backups |
| `/opt/claude-scripts/` | Scripts created and managed by Claude |

### 4. Start the bot

**As a systemd service (recommended):**

```bash
make install   # or run ./install.sh and answer "Y" to systemd prompt
make start
```

**Manually (for debugging):**

```bash
make run
```

## Usage

### Interactive — XMPP Chat

Open your XMPP client and message the bot:

```
You:   Check if everything is OK on the server
Bot:   STATUS: OK
       CPU Load: 0.45 (4 cores)
       Memory: 3.2/8 GB (40%)
       Disk /: 45% used (12 GB free)
       All services running. No issues found.

You:   Install htop and iotop
Bot:   STATUS: OK
       Installed: htop 3.3.0, iotop 0.6-43

You:   Nginx is returning 502, fix it
Bot:   STATUS: OK
       Root cause: PHP-FPM was down (OOM killed at 14:32)
       Action: Restarted php8.1-fpm
       Verified: Nginx now returns 200

You:   /sendfile /var/log/claude-agent/actions.log
Bot:   [sends file via encrypted HTTP upload]
```

### Bot Commands

| Command | Description |
|---|---|
| `/reset` | Clear conversation history, start fresh session |
| `/status` | Show current session ID and encryption status |
| `/sendfile /path/to/file` | Send a file via encrypted HTTP upload |

### Scheduled Tasks — Cron

Use `xmpp-task.sh` to schedule tasks. The bot picks them up and sends results via XMPP.

```bash
# Add to crontab with: crontab -e

# Morning health report at 8:00
0 8 * * * /path/to/xmpp-task.sh "Morning health report: CPU, memory, disk, failed services, and any issues."

# Disk check every 30 minutes
*/30 * * * * /path/to/xmpp-task.sh "Check disk usage. If any partition is above 80%, warn me."

# Weekly security audit on Sunday 2 AM
0 2 * * 0 /path/to/xmpp-task.sh "Run a full security audit of this server."

# Daily certificate expiry check
0 9 * * * /path/to/xmpp-task.sh "Check all SSL certificate expiry dates. Alert if any expire within 14 days."

# Package update check on weekdays
0 10 * * 1-5 /path/to/xmpp-task.sh "Check for available security updates. List them but do not install."
```

Queue a task manually:

```bash
./xmpp-task.sh "restart nginx and verify it's healthy"

# Or pipe from stdin
echo "check what's eating disk space on /var" | ./xmpp-task.sh

# Or via make
make task MSG="check server health"
```

## Makefile Reference

```
make install        Full interactive installation
make venv           Create/update Python virtual environment
make run            Run the bot in foreground (for debugging)
make start          Start the bot systemd service
make stop           Stop the bot service
make restart        Restart the bot service
make status         Show bot service status
make enable         Enable bot to start on boot
make disable        Disable auto-start on boot
make logs           Follow bot service logs (journalctl)
make logs-actions   Follow Claude agent action log
make task MSG="…"   Queue a task for the bot
make update         Pull latest code and restart
make clean          Remove virtual environment
make help           Show all commands
```

## Project Structure

```
claude-server-side-agent/
├── install.sh                  # Interactive installer (one-command setup)
├── Makefile                    # Day-to-day operations
├── xmpp-claude-bot.py          # XMPP bot — OMEMO encryption, Claude CLI integration
├── xmpp-task.sh                # Task spool helper for cron jobs
├── requirements.txt            # Python dependencies (slixmpp, slixmpp-omemo, aiohttp)
├── env-example                 # Environment variable template
├── setup-server.sh             # Server directory and logrotate setup
├── CLAUDE.md                   # Master safety rules and agent instructions
├── README.md
├── .gitignore
└── .claude/
    ├── settings.json           # Claude Code permissions (allow-all + deny destructive)
    └── agents/
        ├── server-admin.md     # Master orchestrator (delegates to specialists)
        ├── server-monitor.md   # Health checks and resource monitoring
        ├── service-manager.md  # Service start/stop/restart (systemd, Docker, K8s)
        ├── security-auditor.md # Security audit and hardening (read-only)
        ├── log-analyst.md      # Log analysis and incident investigation (read-only)
        ├── package-manager.md  # Package install/update management
        ├── config-manager.md   # Config editing with backup protocol
        └── disk-manager.md     # Disk usage analysis and safe cleanup
```

## Security Considerations

| Layer | Protection |
|---|---|
| **Transport** | XMPP OMEMO end-to-end encryption (falls back to plaintext only if OMEMO fails) |
| **Access control** | Single operator — only `ALLOWED_JID` can interact, all others rejected |
| **Credentials** | Stored in `env` file (chmod 600, git-ignored), never in code |
| **Audit trail** | Every state-changing operation logged with timestamp and exact command |
| **Config safety** | Mandatory timestamped backup before every edit; validation before reload |
| **Destructive ops** | Blocked at permission level (`rm -rf /`, `dd`, `mkfs`, `shutdown`, `shred`) |
| **OMEMO trust** | Blind Trust Before Verification (BTBV) — auto-trusts new devices (acceptable for single-operator) |
| **Agent isolation** | Security-auditor and log-analyst are read-only agents by design |

## Customization

### Adding a new agent

Create `.claude/agents/your-agent.md`:

```markdown
---
name: your-agent
description: "When to use this agent and what it does."
model: sonnet
color: green
---

System prompt and instructions for the agent.
Include safety rules, capabilities, and response format.
```

Then add it to the decision matrix in `.claude/agents/server-admin.md` so the orchestrator knows when to use it.

### Adjusting permissions

Edit `.claude/settings.json` to add or remove allowed/denied commands:

```json
{
  "permissions": {
    "allow": ["Bash(*)"],
    "deny": ["Bash(rm -rf /*)"]
  }
}
```

### Changing the Claude model

The bot uses `sonnet` by default for fast responses. To change it, edit the `--model` flag in the `ask_claude()` function in `xmpp-claude-bot.py`. Available models: `opus`, `sonnet`, `haiku`.

### Multi-server deployment

Run the installer on each server. Each instance is independent with its own XMPP account. Use different bot JIDs per server (e.g., `claude-web01@server.tld`, `claude-db01@server.tld`) so you can message each server individually from the same XMPP client.

## Troubleshooting

| Issue | Solution |
|---|---|
| Bot doesn't connect | Check `BOT_JID`, `BOT_PASSWORD`, `XMPP_SERVER` in `env`. Verify with an XMPP client first. |
| OMEMO fails | Delete `~/.local/share/claude-xmpp-bot/omemo.json` and restart. The bot will re-negotiate keys. |
| Claude CLI not found | Set `CLAUDE_CMD` in `env` to the correct path. Find it with `which claude`. |
| Permission denied | Ensure the bot user has sudo access for service management. Check `/etc/sudoers`. |
| Task not picked up | Verify `TASK_SPOOL_DIR` matches in both `env` and `xmpp-task.sh`. Check bot logs: `make logs`. |
| Service won't start | Check `make logs` for errors. Common: missing `env` file or wrong Python path. |

## License

MIT
