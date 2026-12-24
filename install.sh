#!/usr/bin/env bash
# Guided install. Run as the service user (not root). Safe to run again:
# finished steps are skipped.
set -euo pipefail
[ "$(id -u)" -ne 0 ] || { echo "run as the service user, not root"; exit 1; }
[ -t 0 ] || { echo "run this in a terminal: it asks questions"; exit 1; }
HERE="$(cd "$(dirname "$0")" && pwd)"
USER_NAME="$(id -un)"
claude_home="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"

step() { printf '\n== %s\n' "$*"; }
confirm() { local a; read -rp "$* [Y/n] " a; [[ -z "$a" || "$a" =~ ^[Yy] ]]; }

# Run one command as root. Only this command gets root, never this script,
# which the service user can edit.
as_root() {
  echo "needs root: $*"
  if confirm "Run it with su now (asks for the root password)?"; then
    su -c "$*" root && return
    echo "su failed"
  fi
  read -rp "Run it as root in another terminal, then press Enter " _
}

step "1/8 Tools"
for c in claude git jq systemctl; do
  command -v "$c" >/dev/null || { echo "$c is not installed"; exit 1; }
done
echo ok

step "2/8 Config"
[ -f "$HERE/config" ] || { cp "$HERE/config.example" "$HERE/config"; echo "created config"; }
. "$HERE/bin/lib.sh"
grep -vE '^\s*(#|$)' "$CONFIG"
confirm "Use these settings?" || die "edit $CONFIG and run again"
if [ ! -d "$PROJECTS_DIR" ] || [ ! -w "$PROJECTS_DIR" ]; then
  as_root "install -d -o $USER_NAME '$PROJECTS_DIR'"
  [ -w "$PROJECTS_DIR" ] || die "$PROJECTS_DIR is still not writable"
fi

step "3/8 Keep services running without a login (lingering)"
lingering() { [ "$(loginctl show-user "$USER_NAME" -p Linger --value 2>/dev/null)" = yes ]; }
if ! lingering; then
  as_root "loginctl enable-linger $USER_NAME"
  lingering || die "lingering is still off"
fi
echo ok

step "4/8 Claude login"
until claude auth status >/dev/null 2>&1; do
  confirm "Not logged in. Log in now with your claude.ai account?" || die "login is required"
  claude auth login
done
echo ok

step "5/8 Folder trust"
trusted() {
  jq -e --arg p "$1" '.projects[$p].hasTrustDialogAccepted == true' \
    "${CLAUDE_CONFIG_DIR:-$HOME}/.claude.json" >/dev/null 2>&1
}
for d in "$ROOT" "$PROJECTS_DIR"; do
  if trusted "$d"; then echo "trusted: $d"; continue; fi
  echo "Claude will open in $d. Accept the trust prompt, then type /exit."
  [ "$d" != "$PROJECTS_DIR" ] || echo "This also covers every repo cloned there, including its hooks: add only repos you trust."
  confirm "Open it now?" || die "Remote Control does not start in untrusted folders"
  (cd "$d" && claude) || true
  trusted "$d" || echo "NOTE: could not confirm trust for $d"
done

step "6/8 Git identity"
for k in name email; do
  until git config --global "user.$k" >/dev/null; do
    read -rp "git user.$k: " v
    [ -z "$v" ] || git config --global "user.$k" "$v"
  done
  echo "user.$k: $(git config --global "user.$k")"
done

step "7/8 Commit and PR attribution"
s="$claude_home/settings.json"
mkdir -p "$claude_home"
[ -s "$s" ] || echo '{}' >"$s"
current=$(jq -c '.attribution' "$s")
if [ "$current" != null ]; then
  echo "already set in $s: $current"
else
  echo "Claude Code adds its attribution to commits and pull requests by default."
  read -rp "Turn it off? [y/N] " a
  if [[ "$a" =~ ^[Yy] ]]; then
    tmp=$(mktemp "$s.XXXXXX")
    jq '.attribution = false' "$s" >"$tmp" && mv "$tmp" "$s"
    echo "turned off"
  else
    echo "left unchanged"
  fi
fi

step "8/8 Services"
echo "Installs session rules to $claude_home/CLAUDE.md and starts the manager"
echo "service and the idle timer."
confirm "Continue?" || die "stopped before installing services"

mkdir -p "$claude_home" "$ROOT/env"
chmod 700 "$ROOT/env"
# Never overwrite a different existing rules file.
if [ ! -e "$claude_home/CLAUDE.md" ]; then
  cp "$ROOT/claude/rules.md" "$claude_home/CLAUDE.md"
elif ! cmp -s "$ROOT/claude/rules.md" "$claude_home/CLAUDE.md"; then
  echo "NOTE: $claude_home/CLAUDE.md differs from claude/rules.md, left as is"
fi

units="$HOME/.config/systemd/user"
mkdir -p "$units"
for t in "$ROOT"/systemd/*.in; do
  body=$(<"$t")
  body=${body//@ROOT@/"$ROOT"}
  body=${body//@PATH@/"$PATH"}
  printf '%s\n' "$body" >"$units/$(basename "${t%.in}")"
done
systemctl --user daemon-reload
systemctl --user enable codeworker.service codeworker-reap.timer
systemctl --user restart codeworker.service codeworker-reap.timer

sleep 8
if systemctl --user is-active --quiet codeworker.service; then
  echo; echo "Done. Look for the session 'codeworker' in claude.ai/code or on the phone."
else
  journalctl --user -u codeworker.service -n 20 --no-pager || true
  die "the manager did not start, see the log above"
fi
