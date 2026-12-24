#!/usr/bin/env bash
# serve.sh manager | serve.sh project <name>   (run by systemd)
set -euo pipefail
. "$(dirname "$0")/lib.sh"
case "${1:-}" in
  manager) dir="$ROOT"; name=codeworker ;;
  project) name="${2:?project name}"; valid_name "$name"; dir="$PROJECTS_DIR/$name" ;;
  *) die "usage: serve.sh manager | project <name>" ;;
esac
cd "$dir"
exec claude remote-control --name "$name" --spawn same-dir --permission-mode "$PERMISSION_MODE"
