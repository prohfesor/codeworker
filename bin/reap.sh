#!/usr/bin/env bash
# Close project sessions idle for IDLE_HOURS. Stops processes only, deletes nothing.
set -euo pipefail
. "$(dirname "$0")/lib.sh"
CLAUDE_HOME="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
limit=$(( $(date +%s) - IDLE_HOURS * 3600 ))

systemctl --user list-units 'codeworker-project@*' --state=active --plain --no-legend |
while read -r u _; do
  name="${u#codeworker-project@}"; name="${name%.service}"
  started=$(systemctl --user show --timestamp=unix -p ActiveEnterTimestamp --value "$u")
  started="${started#@}"
  [ -n "$started" ] && [ "$started" -lt "$limit" ] || continue
  # Claude Code keeps transcripts in a folder named after the project path.
  dir="$PROJECTS_DIR/$name"
  logs="$CLAUDE_HOME/projects/${dir//[^A-Za-z0-9]/-}"
  if [ -d "$logs" ] && [ -n "$(find "$logs" -name '*.jsonl' -newermt "@$limit" -print -quit)" ]; then
    continue
  fi
  echo "closing idle project: $name"
  systemctl --user stop "$u"
done
