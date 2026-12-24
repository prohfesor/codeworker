# Shared by all scripts: the only place that loads and checks the config.
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG="${CODEWORKER_CONFIG:-$ROOT/config}"

die() { echo "$*" >&2; exit 1; }

[ -f "$CONFIG" ] || die "no config: copy config.example to $CONFIG"
unset PROJECTS_DIR PERMISSION_MODE IDLE_HOURS
. "$CONFIG"
for v in PROJECTS_DIR PERMISSION_MODE IDLE_HOURS; do
  [ -n "${!v:-}" ] || die "$v is not set in $CONFIG"
done
[[ "$IDLE_HOURS" =~ ^[1-9][0-9]*$ ]] || die "IDLE_HOURS must be a whole number of hours"

# systemctl --user needs this when called outside a login session.
export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"

valid_name() { [[ "$1" =~ ^[A-Za-z0-9_][A-Za-z0-9._-]*$ ]] || die "bad project name: $1"; }
unit() { echo "codeworker-project@$1.service"; }
trusted() {
  jq -e --arg p "$1" '.projects[$p].hasTrustDialogAccepted == true' \
    "${CLAUDE_CONFIG_DIR:-$HOME}/.claude.json" >/dev/null 2>&1
}
repo_url() { awk -v n="$1" '$1 == n { print $2; exit }' "$ROOT/repos.txt"; }
