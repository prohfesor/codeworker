#!/usr/bin/env bash
# serve.sh manager | serve.sh project <name>   (run by systemd)
set -euo pipefail
. "$(dirname "$0")/lib.sh"
case "${1:-}" in
  manager) cd "$ROOT"
           exec claude remote-control --name codeworker --spawn same-dir --permission-mode "$PERMISSION_MODE" ;;
  project) name="${2:?project name}"; valid_name "$name"; dir="$PROJECTS_DIR/$name" ;;
  *) die "usage: serve.sh manager | project <name>" ;;
esac
cd "$dir"

# systemd signals claude as well: stay alive until it has shut down cleanly.
stopping=
trap 'stopping=1' TERM INT

# Pass the log through and save the session to resume next time. After a plain
# start that is the first one connected (an old one comes back before the new one).
# After `open --new` it is the last one from the first 30 s that is not the old one.
watch_log() {
  local mode="$1" old="$2" line id saved=
  trap '' TERM INT
  while IFS= read -r line; do
    printf '%s\n' "$line"
    [[ "$line" =~ Connected.*/code/(session_[A-Za-z0-9]+) ]] || continue
    id="${BASH_REMATCH[1]}"
    case "$mode" in
      first) [ -n "$saved" ] || save_session "$name" "$id" "$dir" ;;
      new) [ "$id" = "$old" ] || [ "$SECONDS" -gt 30 ] || save_session "$name" "$id" "$dir" ;;
    esac
    saved=1
  done
}

mode=first
id=$(saved_session "$name" "$dir")
if [[ "$id" == new:* ]]; then
  mode=new; id="${id#new:}"
elif [ -n "$id" ]; then
  echo "resuming $id"
  rc=0; claude remote-control --session-id "$id" --permission-mode "$PERMISSION_MODE" || rc=$?
  # A failure within a minute means it could not be resumed. Later ones are for systemd.
  if [ "$rc" -eq 0 ] || [ -n "$stopping" ] || [ "$SECONDS" -gt 60 ]; then exit "$rc"; fi
  echo "could not resume $id (exit $rc), starting normally"
  SECONDS=0
fi
rc=0
claude remote-control --name "$name" --spawn same-dir --permission-mode "$PERMISSION_MODE" 2>&1 |
  watch_log "$mode" "$id" || rc=$?
exit "$rc"
