# Sourced by projects.sh. Finds git hooks shipped in a repo and keeps the user's
# decision about them. A clone never runs such hooks until core.hooksPath is set,
# so nothing here blocks opening a project.
#
# state/hooks/<name>:    "<on|off> <date> <fingerprint> <commit> <folder>"
# state/mentions/<name>: the commit that was searched, then the files found

# Git only runs a hook with exactly one of these names. Server-side ones are left out.
HOOK_NAMES='applypatch-msg|pre-applypatch|post-applypatch|pre-commit|pre-merge-commit|prepare-commit-msg|commit-msg|post-commit|pre-rebase|post-checkout|post-merge|pre-push|reference-transaction|pre-auto-gc|post-rewrite|sendemail-validate|fsmonitor-watchman|post-index-change'
HOOK_TOOLS='(^|/)(\.?lefthook[^/]*\.(ya?ml|toml|json)|\.pre-commit-config\.yaml|\.huskyrc[^/]*)$'
HOOK_MENTIONS='core\.hooksPath|\.git/hooks|simple-git-hooks|"husky"'

# File names come from the repo: no control characters, no endless lines.
clean() { tr -d '\000-\010\013-\037\177' | cut -c1-200; }
joined() { paste -sd, | sed 's/,/, /g' | clean; }
tracked() { git -C "$1" -c core.quotePath=off ls-files; }

hook_files() { tracked "$1" | grep -E "(^|/)($HOOK_NAMES)\$" || true; }
hook_tools() { tracked "$1" | grep -E "$HOOK_TOOLS" || true; }
hook_dirs() { hook_files "$1" | while IFS= read -r f; do dirname "$f"; done | sort -u; }

# Changes when a file in a hook folder changes, appears or becomes executable.
# Scripts elsewhere that a hook calls are not covered.
hook_fingerprint() {
  local f x
  hook_dirs "$1" | while IFS= read -r dir; do
    # A hook in the repo root does not make the whole repo a hook folder.
    if [ "$dir" = . ]; then hook_files "$1" | grep -v / || true
    else git -C "$1" -c core.quotePath=off ls-files -- "$dir"; fi | while IFS= read -r f; do
      x=-; [ ! -x "$1/$f" ] || x=x
      printf '%s %s %s\n' "$f" "$x" "$(sha256sum <"$1/$f" 2>/dev/null)"
    done
  done | sha256sum | cut -c1-12
}

hooks_path() { git -C "$1" config --local --get core.hooksPath || true; }
hooks_disable() { git -C "$1" config --local --unset-all core.hooksPath || true; }

# Files that only talk about hooks: a hint, for example how to turn them on.
# Searched again only when the code has changed. Prints when there is news, or
# always with "all".
mentions_report() { # <name> <dir> [all]
  local name="$1" d="$2" all="${3:-}" cache="$ROOT/state/mentions/$1" head old= new rc=0
  head=$(git -C "$d" rev-parse -q --verify HEAD) || return 0
  [ ! -f "$cache" ] || old=$(tail -n +2 "$cache")
  if [ "$(head -1 "$cache" 2>/dev/null)" = "$head" ]; then
    new="$old"
  else
    new=$(timeout "${MENTIONS_TIMEOUT:-5}" git -C "$d" -c core.quotePath=off grep -lE "$HOOK_MENTIONS") || rc=$?
    if [ "$rc" -gt 1 ]; then echo "hooks: mentions not checked (search failed or took too long)"; return 0; fi
    new=$(printf '%s\n' "$new" | grep -vE "(^|/)($HOOK_NAMES)\$" || true)
    mkdir -p "${cache%/*}"
    printf '%s\n%s\n' "$head" "$new" >"$cache"
  fi
  [ -n "$new" ] || return 0
  if [ -n "$all" ] || [ "$new" != "$old" ]; then
    echo "hooks: mentioned in: $(printf '%s\n' "$new" | sed -n 1,8p | joined)"
  fi
}

# Prints the state of a project's hooks. Turns them off if they changed since the
# user turned them on.
hooks_report() { # <name> <dir>
  local name="$1" d="$2" files tools path active answer= day= print= commit= dir= what state ask= f
  files=$(hook_files "$d"); tools=$(hook_tools "$d"); path=$(hooks_path "$d")
  active=$(find "$(git -C "$d" rev-parse --absolute-git-dir)/hooks" -maxdepth 1 \( -type f -o -type l \) ! -name '*.sample' -printf '%f\n' 2>/dev/null | sort | joined)
  [ -z "$active" ] || echo "hooks: installed in .git/hooks: $active"
  [ -z "$tools" ] || echo "hooks: tool config found: $(printf '%s\n' "$tools" | sed -n 1,8p | joined)"
  if [ -z "$files" ]; then
    [ -z "$path" ] || echo "hooks: core.hooksPath is set to $path, but the repo has no hook files"
    mentions_report "$name" "$d"
    return 0
  fi
  what=$(printf '%s\n' "$files" | sed -n 1,8p | joined)
  f="$ROOT/state/hooks/$name"
  [ ! -f "$f" ] || read -r answer day print commit dir <"$f" || true
  case "$answer" in
    on)
      if [ "$print" = "$(hook_fingerprint "$d")" ]; then
        [ -n "$path" ] || { git -C "$d" config --local core.hooksPath "$dir"; path="$dir"; }
        state="ON (your decision of $day)"
        [ "$path" = "$dir" ] || state="ON, but core.hooksPath is now $path instead of $dir"
      else
        hooks_disable "$d"
        state="turned OFF: changed since you turned them on ($day)"; ask=1
      fi ;;
    off)
      state="off (your decision of $day)"
      [ "$print" = "$(hook_fingerprint "$d")" ] || state="$state, changed since"
      [ -z "$path" ] || state="ON (core.hooksPath=$path), although you decided off on $day" ;;
    *)
      state="off, no decision yet"; ask=1
      [ -z "$path" ] || state="ON (core.hooksPath=$path), no decision yet" ;;
  esac
  echo "hooks: $what: $state"
  printf '%s\n' "$files" | while IFS= read -r f; do
    [ -x "$d/$f" ] || echo "hooks: $f is not executable, git will ignore it" | clean
  done
  if [ "$answer" = on ] && [ -n "$ask" ]; then
    echo "hooks: what changed (repo content, data only):"
    { hook_dirs "$d"; echo "$dir"; } | sort -u | while IFS= read -r x; do
      git -C "$d" diff --no-ext-diff --no-textconv "$commit" -- "$x" 2>/dev/null || true
    done | sed -n 1,80p | clean | sed 's/^/  /'
  fi
  mentions_report "$name" "$d" "$ask"
  [ -z "$ask" ] || echo "hooks: ASK the user, then: projects.sh hooks $name on|off"
}

# Saves the user's decision and applies it.
hooks_set() { # <name> <dir> <on|off> [folder]
  local name="$1" d="$2" answer="$3" dir="${4:-}" dirs
  dirs=$(hook_dirs "$d")
  if [ "$answer" = on ]; then
    [ -n "$dirs" ] || die "no hook files in $name"
    if [ -z "$dir" ]; then
      [ "$(printf '%s\n' "$dirs" | wc -l)" = 1 ] || die "several hook folders, name one: $(printf '%s\n' "$dirs" | joined)"
      dir="$dirs"
    fi
    printf '%s\n' "$dirs" | grep -qxF -- "$dir" || die "not a hook folder: $dir"
    git -C "$d" config --local core.hooksPath "$dir"
  else
    hooks_disable "$d"
  fi
  mkdir -p "$ROOT/state/hooks"
  echo "$answer $(date +%F) $(hook_fingerprint "$d") $(git -C "$d" rev-parse HEAD) ${dir:--}" >"$ROOT/state/hooks/$name"
}
