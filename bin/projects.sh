#!/usr/bin/env bash
# projects.sh list | status [name] | open <name> [--new] [--approve <id>] | close <name> | add <name> <git-url>
# projects.sh hooks <name> [on [folder] | off]
set -euo pipefail
. "$(dirname "$0")/lib.sh"
. "$ROOT/bin/guard.sh"
. "$ROOT/bin/hooks.sh"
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
    awk '$1 !~ /^#/ && NF >= 2 { print $1 }' "$PROJECT_LIST"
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
  local name="$1" approved="${2:-}" new="${3:-}" d="$PROJECTS_DIR/$1" url before after
  if [ ! -d "$d/.git" ]; then
    url=$(repo_url "$name")
    [ -n "$url" ] || die "unknown project: $name (use: add $name <git-url>)"
    url=$(pick_url "$url")
    git clone --quiet -- "$url" "$d" </dev/null || die "clone failed: $name"
  fi
  link_env "$name"
  if running "$name"; then
    [ -z "$new" ] || die "already open: close $name first, then open it with --new"
    echo "already open"; hooks_report "$name" "$d"; status "$name"; return
  fi
  if ! git -C "$d" -c core.hooksPath=/dev/null fetch --all --prune --quiet </dev/null; then
    echo "WARNING: fetch failed, the code may be out of date"
  elif [ -z "$(git -C "$d" status --porcelain)" ] && git -C "$d" rev-parse -q --verify '@{upstream}' >/dev/null; then
    # No hooks here: the update may bring a changed one, checked right below.
    git -C "$d" -c core.hooksPath=/dev/null merge --ff-only --quiet '@{upstream}' || echo "WARNING: branch has diverged, not updated"
  fi
  # After the update, so both checks see the code the session will run.
  hooks_report "$name" "$d"
  guard "$name" "$d" "$approved"
  # Only repos the user listed are trusted without a terminal.
  if ! trusted "$d"; then
    [ -n "$(repo_url "$name")" ] || die "not trusted and not in projects.txt: $name"
    trust "$d"
  fi
  before=$(saved_session "$name" "$d")
  if [ -n "$new" ]; then save_session "$name" "new:${before#new:}" "$d"; fi
  systemctl --user reset-failed "$(unit "$name")" 2>/dev/null || true
  systemctl --user start "$(unit "$name")"
  sleep "${START_WAIT:-8}"
  if ! running "$name"; then
    journalctl --user -u "$(unit "$name")" -n 15 --no-pager >&2 || true
    systemctl --user stop "$(unit "$name")" || true
    die "session did not start: $name"
  fi
  after=$(saved_session "$name" "$d")
  case "$after" in
    ""|new:*) echo "WARNING: session id not saved yet, see: journalctl --user -u $(unit "$name")" ;;
    "$before") echo "resumed: https://claude.ai/code/$after" ;;
    *) echo "new session: https://claude.ai/code/$after" ;;
  esac
  status "$name"
}

cmd="${1:-}"; name="${2:-}"
case "$cmd" in
  list) for n in $(names); do status "$n"; done ;;
  status) if [ -n "$name" ]; then valid_name "$name"; status "$name"
          else for n in $(names); do status "$n"; done; df -h "$PROJECTS_DIR" | tail -1; fi ;;
  open) valid_name "$name"
        shift 2; new=; approve=
        while [ $# -gt 0 ]; do
          case "$1" in
            --new) new=1; shift ;;
            --approve) [ -n "${2:-}" ] || die "--approve needs an id"; approve="$2"; shift 2 ;;
            *) die "usage: open <name> [--new] [--approve <id>]" ;;
          esac
        done
        open_project "$name" "$approve" "$new" ;;
  close) valid_name "$name"; systemctl --user stop "$(unit "$name")"; status "$name" ;;
  add) valid_name "$name"; url="${3:-}"
       [[ -n "$url" && "$url" != -* && "$url" != *[[:space:]]* ]] || die "usage: add <name> <git-url>"
       [[ ! "$url" =~ ^https?://[^/]*@ ]] || die "remove the user name or token from the URL: it would be stored in plain text"
       [ -z "$(repo_url "$name")" ] || die "already listed: $name"
       url=$(pick_url "$url")
       [ -d "$PROJECTS_DIR/$name/.git" ] || git clone --quiet -- "$url" "$PROJECTS_DIR/$name" </dev/null || die "clone failed"
       [ -z "$(tail -c1 "$PROJECT_LIST")" ] || echo >>"$PROJECT_LIST"
       echo "$name   $url" >>"$PROJECT_LIST"
       status "$name" ;;
  hooks) valid_name "$name"; d="$PROJECTS_DIR/$name"
         [ -d "$d/.git" ] || die "not cloned: $name"
         case "${3:-}" in
           "") ;;
           on | off) hooks_set "$name" "$d" "$3" "${4:-}" ;;
           *) die "usage: hooks <name> [on [folder] | off]" ;;
         esac
         hooks_report "$name" "$d" ;;
  *) die "usage: projects.sh list | status [name] | open <name> [--new] [--approve <id>] | close <name> | add <name> <git-url> | hooks <name> [on [folder] | off]" ;;
esac
