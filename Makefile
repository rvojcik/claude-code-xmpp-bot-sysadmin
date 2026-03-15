.PHONY: install start stop restart status logs task clean update

VENV      := .venv
PYTHON    := $(VENV)/bin/python3
PIP       := $(VENV)/bin/pip
SERVICE   := claude-xmpp-bot
TASK_SCRIPT := ./xmpp-task.sh

# ── Install & Setup ─────────────────────────────────────────────────────────

install: ## Full interactive installation
	@./install.sh

venv: ## Create/update Python virtual environment
	python3 -m venv $(VENV)
	$(PIP) install --upgrade pip
	$(PIP) install -r requirements.txt

# ── Service Management ──────────────────────────────────────────────────────

start: ## Start the bot service
	sudo systemctl start $(SERVICE)
	@sudo systemctl status $(SERVICE) --no-pager -l | head -10

stop: ## Stop the bot service
	sudo systemctl stop $(SERVICE)

restart: ## Restart the bot service
	sudo systemctl restart $(SERVICE)
	@sudo systemctl status $(SERVICE) --no-pager -l | head -10

status: ## Show bot service status
	@sudo systemctl status $(SERVICE) --no-pager -l

enable: ## Enable bot to start on boot
	sudo systemctl enable $(SERVICE)

disable: ## Disable bot from starting on boot
	sudo systemctl disable $(SERVICE)

# ── Run manually (without systemd) ─────────────────────────────────────────

run: venv ## Run the bot in foreground (for debugging)
	set -a && source env && set +a && $(PYTHON) xmpp-claude-bot.py

# ── Logs & Monitoring ──────────────────────────────────────────────────────

logs: ## Follow bot service logs
	sudo journalctl -u $(SERVICE) -f --no-pager

logs-actions: ## Follow Claude agent action log
	tail -f /var/log/claude-agent/actions.log

# ── Tasks ───────────────────────────────────────────────────────────────────

task: ## Queue a task: make task MSG="check server health"
	@if [ -z "$(MSG)" ]; then echo "Usage: make task MSG=\"your instruction\""; exit 1; fi
	@$(TASK_SCRIPT) "$(MSG)"

# ── Maintenance ─────────────────────────────────────────────────────────────

update: ## Pull latest code and restart
	git pull --ff-only
	$(PIP) install -r requirements.txt
	sudo systemctl restart $(SERVICE)
	@echo "Updated and restarted."

clean: ## Remove virtual environment
	rm -rf $(VENV)

help: ## Show this help
	@grep -E '^[a-zA-Z_-]+:.*?## .*$$' $(MAKEFILE_LIST) | sort | awk 'BEGIN {FS = ":.*?## "}; {printf "\033[36m%-15s\033[0m %s\n", $$1, $$2}'

.DEFAULT_GOAL := help
