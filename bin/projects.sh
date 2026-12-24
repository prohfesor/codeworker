#!/usr/bin/env bash
# projects.sh list | status [name] | open <name> [--approve <id>] | close <name> | add <name> <git-url>
set -euo pipefail
. "$(dirname "$0")/lib.sh"
. "$ROOT/bin/guard.sh"
export GIT_TERMINAL_PROMPT=0
export GIT_SSH_COMMAND="ssh -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o ConnectTimeout=15"

# A web link is tried over SSH first; the link itself is the fallback.
pick_url() {
  local url="${1%/}" ssh
  if [[ "$url" =~ ^https://([^/@]+)/(.+)$ ]]; then
    ssh="git@${BASH_REMATCH[1]}:${BASH_REMATCH[2]%.git}.git"
    if git ls-remote -- "$ssh" >/dev/null 2>&1 </dev/null; then url="$ssh"
    else echo "SSH did not work for $ssh, using HTTPS (push may need a token)" >&2; fi
  fi
  echo "$url"
}

names() {
  {
    awk '$1 !~ /^#/ && NF >= 2 { print $1 }' "$ROOT/repos.txt"
    for d in "$PROJECTS_DIR"/*/.git; do [ -d "$d" ] && basename "$(dirname "$d")"; done
  } | sort -u
}

running() { systemctl --user is-active --quiet "$(unit "$1")" 2>/dev/null; }

# One line about a clone: branch, uncommitted files, commits not on any remote.
git_state() {
  local d="$PROJECTS_DIR/$1" dirty unpushed
  [ -d "$d/.git" ] || { echo "not cloned"; return; }
  dirty=$(git -C "$d" status --porcelain | wc -l)
  unpushed=$(git -C "$d" log --branches --not --remotes --oneline 2>/dev/null | wc -l)
  echo "branch=$(git -C "$d" branch --show-current) uncommitted=$dirty unpushed=$unpushed"
}

status() {
  local s=closed
  running "$1" && s=OPEN
  printf '%-20s %-7s %s\n' "$1" "$s" "$(git_state "$1")"
}

# Secrets: env/<name>.env is linked as <project>/.env and kept out of commits.
link_env() {
  local d="$PROJECTS_DIR/$1"
  [ -f "$ROOT/env/$1.env" ] && [ ! -e "$d/.env" ] && [ ! -L "$d/.env" ] || return 0
  ln -s "$ROOT/env/$1.env" "$d/.env"
  mkdir -p "$d/.git/info"
  grep -qxF .env "$d/.git/info/exclude" 2>/dev/null || echo .env >>"$d/.git/info/exclude"
}

open_project() {
  local name="$1" approved="${2:-}" d="$PROJECTS_DIR/$1" url
  if [ ! -d "$d/.git" ]; then
    url=$(repo_url "$name")
    [ -n "$url" ] || die "unknown project: $name (use: add $name <git-url>)"
    url=$(pick_url "$url")
    git clone --quiet -- "$url" "$d" </dev/null || die "clone failed: $name"
  fi
  link_env "$name"
  if running "$name"; then
    echo "already open"; status "$name"; return
  fi
  if ! git -C "$d" fetch --all --prune --quiet </dev/null; then
    echo "WARNING: fetch failed, the code may be out of date"
  elif [ -z "$(git -C "$d" status --porcelain)" ] && git -C "$d" rev-parse -q --verify '@{upstream}' >/dev/null; then
    git -C "$d" merge --ff-only --quiet '@{upstream}' || echo "WARNING: branch has diverged, not updated"
  fi
  # After the update, so the check sees the code the session will run.
  guard "$name" "$d" "$approved"
  # Only repos the user listed are trusted without a terminal.
  if ! trusted "$d"; then
    [ -n "$(repo_url "$name")" ] || die "not trusted and not in repos.txt: $name"
    trust "$d"
  fi
  systemctl --user reset-failed "$(unit "$name")" 2>/dev/null || true
  systemctl --user start "$(unit "$name")"
  sleep "${START_WAIT:-8}"
  if ! running "$name"; then
    journalctl --user -u "$(unit "$name")" -n 15 --no-pager >&2 || true
    systemctl --user stop "$(unit "$name")" || true
    die "session did not start: $name"
  fi
  status "$name"
}

cmd="${1:-}"; name="${2:-}"
case "$cmd" in
  list) for n in $(names); do status "$n"; done ;;
  status) if [ -n "$name" ]; then valid_name "$name"; status "$name"
          else for n in $(names); do status "$n"; done; df -h "$PROJECTS_DIR" | tail -1; fi ;;
  open) valid_name "$name"
        [ $# -eq 2 ] || { [ $# -eq 4 ] && [ "$3" = --approve ]; } || die "usage: open <name> [--approve <id>]"
        open_project "$name" "${4:-}" ;;
  close) valid_name "$name"; systemctl --user stop "$(unit "$name")"; status "$name" ;;
  add) valid_name "$name"; url="${3:-}"
       [[ -n "$url" && "$url" != -* && "$url" != *[[:space:]]* ]] || die "usage: add <name> <git-url>"
       [[ ! "$url" =~ ^https?://[^/]*@ ]] || die "remove the user name or token from the URL: repos.txt is committed"
       [ -z "$(repo_url "$name")" ] || die "already listed: $name"
       url=$(pick_url "$url")
       [ -d "$PROJECTS_DIR/$name/.git" ] || git clone --quiet -- "$url" "$PROJECTS_DIR/$name" </dev/null || die "clone failed"
       [ -z "$(tail -c1 "$ROOT/repos.txt")" ] || echo >>"$ROOT/repos.txt"
       echo "$name   $url" >>"$ROOT/repos.txt"
       status "$name" ;;
  *) die "usage: projects.sh list | status [name] | open <name> [--approve <id>] | close <name> | add <name> <git-url>" ;;
esac
