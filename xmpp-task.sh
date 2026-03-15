#!/bin/bash
# Send a task to the XMPP Claude Bot via the spool directory.
# Usage:
#   xmpp-task.sh "check system performance and send me a report"
#   echo "list disk usage" | xmpp-task.sh
#
# Cron examples:
#   0 8 * * * /home/wire/Work/xmpp-agent-ai/xmpp-task.sh "Good morning! Give me a system health report: CPU, memory, disk usage, and any issues."
#   */30 * * * * /home/wire/Work/xmpp-agent-ai/xmpp-task.sh "Check disk usage. If any partition is above 80%, warn me."

SPOOL_DIR="$HOME/.local/share/claude-xmpp-bot/tasks"
mkdir -p "$SPOOL_DIR"

# Read instruction from argument or stdin
if [ -n "$1" ]; then
    INSTRUCTION="$*"
else
    INSTRUCTION=$(cat)
fi

if [ -z "$INSTRUCTION" ]; then
    echo "Usage: $0 <instruction>" >&2
    exit 1
fi

# Create task file with timestamp to ensure ordering
TASK_FILE="$SPOOL_DIR/$(date +%s%N).task"
echo "$INSTRUCTION" > "$TASK_FILE"
echo "Task queued: $TASK_FILE"
