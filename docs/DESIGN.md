# Codeworker: system design

Status: manager installed and connected; project sessions not yet tested.

## How it is used
1. One **manager** session is always running with Remote Control. It only manages
   projects and never edits their code.
2. A project is a folder in `PROJECTS_DIR` (`/opt/projects`).
3. From the manager: list projects, open one, close one, add one.
4. Opening a project starts a separate Remote Control session in its folder.
   The work happens in that session.
5. Git: fetch the latest changes when work starts, push when it is done.
   There is no periodic sync.

## Components

    phone --> manager:  codeworker.service          (always on, Restart=always)
                 |  bin/projects.sh list | open | close | add | status
                 v
    phone --> project:  codeworker-project@<name>   (started on demand)
                        claude remote-control --spawn same-dir, in PROJECTS_DIR/<name>

- Both are systemd **user** units. A person enables lingering once as root
  (`loginctl enable-linger claude`); after that the manager starts and stops
  project units without sudo.
- `open` clones the project if it is missing, fetches, fast-forwards when the
  working tree is clean, reports anything uncommitted or unpushed, then starts
  the unit.
- `close` reports uncommitted or unpushed work, then stops the unit. Files stay
  on disk.
- A second session in the same folder is possible; to be tested later.

## Idle sessions
The docs describe no idle timeout for Remote Control sessions. (The roughly
one-hour idle stop applies to `claude --bg` sessions, which this design does not
use.) Server mode exits after about 10 minutes without network.

So closing idle projects is our job: a timer stops a project unit after
`IDLE_HOURS` without activity. It only stops the process and deletes nothing.

## Resuming a session
A plain `claude remote-control` restart brings the old session back but also adds
an empty one with the same name. So the session id is kept in
`state/sessions/<name>` (not in git) with the project's path, and the next start
uses `--session-id`.
- If the project has moved, the path differs and a new session starts.
- If resuming fails, `serve.sh` starts normally and saves the id it gets. The docs
  promise resuming for only about four hours after a stop.
- `open <name> --new` starts a new conversation.
- A resumed server handles only that session and ends with it.

## Folder trust
Trusting `PROJECTS_DIR` does not cover the git repos inside it, so `open` saves
the trust itself (`hasTrustDialogAccepted` in `~/.claude.json`) for repos listed
in `projects.txt`. Add only repos you trust.

Before that, `open` looks for `.claude/` files and `.mcp.json`. If there are any,
it lists them and waits for the user's yes; a later change asks again. This is a
warning, not a sandbox: it runs only at `open`, and does not inspect other code
such as build scripts or files a hook calls.

## Git hooks
A repo can ship hooks as normal files, but a clone runs none until
`core.hooksPath` is set, and that setting is never pushed or cloned. So `open`
only informs, and never waits for an answer:
- It lists tracked files with an exact client-side hook name (git runs no others),
  hook tool configs, and anything already in `.git/hooks`.
- `hooks <name> on|off` keeps the user's decision in `state/hooks/<name>` and sets
  or clears `core.hooksPath`. The state is shown at every `open`.
- If a hook folder changed since `on`, `open` turns the hooks off, shows the diff
  and asks again. After `off` it only says that they changed.
- Files that mention hooks are a hint. That search reads file contents, so it runs
  only when the code has changed, for at most 5 seconds.

Not covered: scripts outside the hook folder that a hook calls, and changes pulled
in the middle of a session (seen at the next `open`).

## Git rules
Installed as `~/.claude/CLAUDE.md`, so they apply in every project session:
- Start: fetch and update before changing anything.
- Commit and push after each finished piece of work, not only at the end: a
  session can be closed without warning.
- Work in a new branch named after the task only, with no tool name in it. Never
  push to the default branch.
- Never force-push. Never commit `.env` or print its contents.
- Commits use the owner's git identity. Attribution lines stay on unless the
  installer's question is answered with yes (`attribution` setting).

## Configuration

| File | In git | Purpose |
|---|---|---|
| `config.example` | yes | every setting, commented |
| `projects.txt` | no | the real project list: name and git URL |
| `projects.example` | yes | empty list, copied on first use |
| `config` | no | this server's values |
| `bin/lib.sh` | yes | the only loader and validator |

Settings: `PROJECTS_DIR`, `PERMISSION_MODE=auto`, `IDLE_HOURS`.

## Not yet verified
1. A project session opened from the manager: the
   session appears on the phone.
2. Idle detection with real sessions.
3. A second session in the same folder.
