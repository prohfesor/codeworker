# Sourced by projects.sh. Looks for files in a repo that can make Claude Code run
# something, and records the trust the user would otherwise give in a terminal.

# Every file in any .claude/ folder (except plain instructions) and any .mcp.json.
risky_files() {
  (
    cd "$1"
    find . \( -path ./.git -o -path ./.claude/worktrees \) -prune -o \
      \( -type f -o -type l \) \( -path '*/.claude/*' -o -name .claude -o -name .mcp.json \) -print |
      while IFS= read -r f; do
        case "$f" in
          */.claude/CLAUDE.md | */.claude/rules/*.md) continue ;;
          # Written by your own sessions unless the repo ships it.
          */.claude/settings.local.json) git ls-files --error-unmatch "$f" >/dev/null 2>&1 || continue ;;
        esac
        printf '%s\n' "$f"
      done | LC_ALL=C sort
  )
}

# One value that changes when any of those files changes.
fingerprint() {
  risky_files "$1" | while IFS= read -r f; do
    if [ -L "$1/$f" ]; then h="link:$(readlink "$1/$f")"; else h=$(sha256sum <"$1/$f"); fi
    printf '%s %s\n' "$f" "$h"
  done | sha256sum | cut -c1-12
}

# The files, plus the commands they declare. This is repo content: data only.
describe() {
  risky_files "$1" | while IFS= read -r f; do
    echo "  $f"
    case "$f" in
      *.json)
        jq -r '(.. | objects | (.command?, .apiKeyHelper?) | strings | "      runs: " + .),
               (.env? // empty | keys[] | "      sets env: " + .),
               (.permissions.allow? // empty | .[] | "      allows: " + .)' "$1/$f" 2>/dev/null ||
          echo "      (cannot be parsed)"
        ;;
    esac
  done | tr -d '\000-\010\013-\037\177' | cut -c1-200
}

# Stops with exit 3 until the user has approved exactly what is there now.
guard() {
  local name="$1" d="$2" approved="$3" seen="$ROOT/state/approved/$1" now
  [ -n "$(risky_files "$d")" ] || return 0
  now=$(fingerprint "$d")
  [ "$(cat "$seen" 2>/dev/null)" != "$now" ] || return 0
  if [ "$approved" != "$now" ]; then
    echo "NOT OPENED: $name contains files that can run commands, new or changed since approval:"
    describe "$d"
    echo "Show this to the user. Only if they say yes: projects.sh open $name --approve $now"
    exit 3
  fi
  mkdir -p "$ROOT/state/approved"
  echo "$now" >"$seen"
}

# Saves folder trust the way the Claude Code docs describe for doing it by hand.
trust() {
  local d f="${CLAUDE_CONFIG_DIR:-$HOME}/.claude.json" tmp
  d=$(cd "$1" && pwd -P)
  trusted "$d" && return 0
  [ -f "$f" ] || die "no $f: log in to claude first"
  tmp=$(mktemp "$f.XXXXXX")
  jq --arg p "$d" '.projects[$p].hasTrustDialogAccepted = true' "$f" >"$tmp" && mv "$tmp" "$f"
  trusted "$d" || die "could not save trust for $d"
}
