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

# Save the session to resume next time, read from this run's journal. (Piping claude's
# output instead makes it draw a screen every second and print no session ids.)
# After a plain start that is the first one connected: an old one comes back before
# the new one. After `open --new` it is the last one that is not the old one.
watch_log() {
  local mode="$1" old="$2" ids id n
  for n in {1..15}; do
    sleep 2
    ids=$(journalctl --user "_SYSTEMD_INVOCATION_ID=${INVOCATION_ID:-none}" -o cat --no-pager 2>/dev/null |
      sed -nE 's#.*Connected.*/code/(session_[A-Za-z0-9]+).*#\1#p') || true
    if [ "$mode" = new ]; then id=$(grep -vxF -- "$old" <<<"$ids" | tail -n 1) || true
    else id=$(head -n 1 <<<"$ids"); fi
    [ -z "$id" ] || save_session "$name" "$id" "$dir"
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
fi
watch_log "$mode" "$id" &
rc=0
claude remote-control --name "$name" --spawn same-dir --permission-mode "$PERMISSION_MODE" || rc=$?
kill "$!" 2>/dev/null || true
exit "$rc"
