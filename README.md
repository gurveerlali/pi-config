# pi-config

A portable setup for coding agents: [pi](https://github.com/earendil-works/pi-coding-agent), Claude Code, Antigravity (agy) and the Herdr app. It gives every tool the same instructions, skills and prompts, plus a Hub agent that runs worktrees and agents for you. It works with any repo.

It has two layers, so the generic part can be shared and your own values stay private:

| Layer | Repo | Contains |
|---|---|---|
| **core** (this repo) | `pi-config` | `install.sh`, `bootstrap.sh`, `render.py`, the generic rules (`AGENTS.md`), the Hub and tidy prompts, skills, the notes extension, statusline, theme. No names, repos or IDs: only `{{KEY}}` placeholders |
| **overlay** | `pi-config-personal` (private, yours) | `config.env` (your values), `AGENTS.d/*.md` (repo-specific rules), tool settings, `env.zsh`, notes, `agent-swap/config.local.json` |

## Quick start (new user)

```bash
gh repo clone <owner>/pi-config ~/pi-config && cd ~/pi-config
./bootstrap.sh --init          # creates ~/pi-config-personal from the examples; then stops
$EDITOR ~/pi-config-personal/config.env      # your name, branch prefix, main repo, repo root, ...
./bootstrap.sh                 # installs the tools, links everything, clones your main repo
```

Make the overlay a private repo (`gh repo create <you>/pi-config-personal --private --source ~/pi-config-personal --push`) so it is backed up. Put rules that belong to your own repo or employer in `~/pi-config-personal/AGENTS.d/<name>.md` (see `examples/AGENTS.d/example.md`).

## Restore after losing a machine

```bash
xcode-select --install
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
eval "$(/opt/homebrew/bin/brew shellenv)" && brew install gh && gh auth login
gh repo clone <you>/pi-config ~/pi-config
~/pi-config/bootstrap.sh --overlay <you>/pi-config-personal      # add --dry-run first to preview
```

Then work through the checklist it prints (logins only). `./install.sh --check` should end with `All links ok.`

## How files reach their live paths

`install.sh` puts every file where its tool looks for it:

- **Linked.** A symlink to the repo file. Editing the live file edits the repo copy. Used for files without placeholders and for everything from the overlay.
- **Rendered.** A file containing `{{KEY}}` is written to the live path with the values from the overlay's `config.env` filled in. It is a real file, not a link. **Edit the source (core or overlay) and re-run `./install.sh`.** `--check` reports a hand-edited rendered file as `DRIFT`.
- `AGENTS.md` is rendered from the core `AGENTS.md` plus every `AGENTS.d/*.md` in the overlay, in name order. Claude Code and agy read it through agent-sync.

Anything replaced is first copied or moved to `<repo>/../pi-config-backup-<timestamp>/<path relative to $HOME>`. Nothing is ever deleted.

### Config keys (`config.env`)

| Key | Used for |
|---|---|
| `OWNER` | how prompts refer to you |
| `BRANCH_PREFIX` | branches are `<prefix>/<ticket>-<topic>` |
| `MAIN_REPO` | `owner/name` of your main GitHub repo |
| `REPO_ROOT` | its main checkout (`~/name`); worktrees are `<REPO_ROOT>-<ticket>` |
| `LINEAR_WORKSPACE` | Linear workspace slug for the `linear-project-graph` skill; empty skips the skill |
| `CONFIG_REPO`, `OVERLAY_REPO` | repos `bootstrap.sh` clones |
| `POST_CLONE_CMD` | run in `REPO_ROOT` after cloning (e.g. `mise trust && mise run setup`) |
| any other `KEY` | usable as `{{KEY}}` in your `AGENTS.d/*.md` |

Built in: `{{HOME}}`, `{{REPO_NAME}}` (basename of `REPO_ROOT`), `{{REPO_DIR}}` (`REPO_ROOT` without `~/`). A placeholder with no key is an error, never left in the output.

## Layout

| Core path | Live path | Kind |
|---|---|---|
| `AGENTS.md` + overlay `AGENTS.d/*.md` | `~/.agents/AGENTS.md` (`~/.pi/agent/AGENTS.md`, `~/.gemini/AGENTS.md` and `~/.codex/AGENTS.md` link to it) | rendered |
| `prompts/hub.md`, `prompts/tidy.md` | `~/.pi/agent/prompts/…` | rendered |
| `extensions/notes.ts` | `~/.pi/agent/extensions/notes.ts` | rendered |
| `skills/tidy`, `skills/linear-project-graph`, `skills/project-burndown` | `~/.agents/skills/…` | rendered directories |
| `skills/tla-spec-review` | `~/.agents/skills/…` | linked directory |
| each skill of pi's superpowers package (`~/.pi/agent/git/github.com/obra/superpowers/skills/*`) | `~/.agents/skills/…` | linked directories, so package updates flow through |
| `~/.claude/skills` | link to `~/.agents/skills` | linked directory |
| `herdr-mods/{dunce,reviews,wtsearch}` | `~/.config/herdr-app/mods/<mod>` | rendered (`dunce`, `reviews`) or linked (`wtsearch`) |
| `claude/themes`, `claude/bin/pi-statusline.py` | `~/.claude/…` | linked |

| Overlay path | Live path |
|---|---|
| `config.env` | read by `install.sh`; also linked to `~/.config/pi-config/config.env` |
| `models.json`, `settings.json` | `~/.pi/agent/…` |
| `hub/archived-worktrees.txt`, `notes/` | `~/.pi/agent/hub/…`, `~/.pi/agent/notes` |
| `claude/settings.json`, `claude/CLAUDE.md` | `~/.claude/…` (`CLAUDE.md` holds agent-sync's managed block) |
| `agy/settings.json` | `~/.gemini/antigravity-cli/settings.json` |
| `herdr-app/{settings.json,keys.json,mods,themes,layouts}` | `~/.config/herdr-app/…`. Herdr's own mods plus personal edits, so they stay private. `mods` stays a real directory with one link per mod, so the app can add mods |
| `extensions/herdr-agent-state.ts` | `~/.pi/agent/extensions/…` (managed by Herdr; a snapshot) |
| `agents-skills/{issue-graph,herdr,find-skills,gh-stack}` | `~/.agents/skills/…` (third-party snapshots) |
| `zshrc` | seeded to `~/.zshrc` by `bootstrap.sh` on a new Mac, only if it has no oh-my-zsh setup; the API key line is stripped |
| `agent-swap/config.local.json` | `~/.config/agent-swap/config.local.json` |
| `linear-projects.txt` | `~/.config/pi-config/linear-projects.txt` (`name|project-uuid` per line) |
| `env.zsh` | sourced from `~/.zshrc` by `bootstrap.sh` (project IDs, flags, PATH, aliases; no secrets) |

Overlay files that don't exist are skipped, so a new user can start with just `config.env`.

## Not tracked (and why)

| Item | Why |
|---|---|
| `auth.json`, `linear-auth.json`, any API key (`LINEAR_API_KEY`) | credentials. Log in again; keep keys in a password manager |
| `models-store.json`, `trust.json` | runtime cache and machine-specific trust |
| `sessions/`, `plans/`, `tmp*/`, `conductor/`, `install/`, `bin/`, `git/`, `npm/` under `~/.pi/agent` | runtime data and installs pi manages |
| `~/.config/herdr-app` runtime (`herdr-app.sock`, `telemetry/`, `data/`, `frame/`, `view.json`, `window.json`, `shared.json`, `seen.json`, `installed.json`, `icons/`, update notes, the app's own `AGENTS.md` and `*.d.ts`) | sockets, state and files the app regenerates |
| `gpui-kit.d.ts` in every mod, `herdr-mods/dunce/render-diagram` | generated typings and a compiled binary (git-ignored) |
| `~/.claude` and `~/.gemini/antigravity-cli` runtime (history, projects, sessions, logs, databases) | per-session data |
| `~/.ssh` | keys are secrets: password manager, or generate new ones |

`.gitignore` blocks the credential and runtime names as a backstop.

## Check what a disaster would cost

`./backup-check.sh` lists, for pi-config, the overlay, agent-swap and every worktree of `REPO_ROOT`, the uncommitted files, commits no remote has, and stashes. Run it now and then and push what it flags. Branches already squash-merged on GitHub still show their old commits, so expect some noise.

## Editing

Edit the source file in `~/pi-config` (core) or `~/pi-config-personal` (overlay), re-run `./install.sh` if it was a rendered file, and commit in the repo you edited. Linked files update live.

To add a file: put it in the repo, add a `core <path> <live path>` line (or `ovl` for the overlay) to `install.sh`, and run it.

Tools that write their own config can replace a link with a plain file (an editor that saves via a temp file, for example). `./install.sh --check` finds that (`ok` / `copy` / `DRIFT` / `stale` / `absent`; exit 1 on drift); copy the version you want into the repo and run `./install.sh --force`.

## install.sh

```bash
./install.sh                 # create or repair; refuses to replace a live file that differs from what it would write
./install.sh --force         # also replace differing files (backed up first)
./install.sh --check         # report only, changes nothing
./install.sh --uninstall     # turn each link back into a plain copy (rendered files stay as they are)
./install.sh --init-overlay  # create a starter overlay for a new user
```

`PI_AGENT_DIR` redirects the `~/.pi/agent` entries and `PI_CONFIG_OVERLAY` points at an overlay elsewhere. Tests: run it with `HOME=/tmp/scratch` to try it without touching your own files.

## agent-swap

**One skills home.** Every skill lives in `~/.agents/skills`: pi and agy read it directly, and `~/.claude/skills` is a single link to it, so a skill added there shows up in all three. `./install.sh` fills it (rendered, linked from the core or overlay, or linked from pi's superpowers package), retires the old duplicates in `~/.pi/agent/skills` (backed up first; pi reads both folders and would otherwise see each skill twice), and moves an old `~/.claude/skills` folder aside once everything in it exists in the shared home. pi dedupes by real path, so the superpowers links do not load twice alongside the package. Skills that name pi-only tools (`subagent`, `/handoff`) are shared as they are; Claude Code and agy skip or substitute them. `agent sync` has nothing to link into `~/.claude/skills` once it is that link.

`agent-swap/` (merged in from the former gurveerlali/agent-swap, history kept) links pi skills into Claude Code and agy and shares the rendered `~/.agents/AGENTS.md`. `bootstrap.sh` runs `agent-swap/install.sh`, which links `bin/agent*` into `~/.local/bin` and its skills into `~/.agents/skills`; its machine-specific `config.local.json` lives in your overlay. After changing links, run `agent status` and `agent sync` (a dry run by default).

## Herdr mods and third-party files

`herdr-mods/` has three mods written for this setup: `wtsearch` (cmd-shift-f worktree search), `dunce` (plain-language PR explainer with before/after diagrams; needs `pi`, `gh` and a Swift compiler for the renderer) and `reviews` (a live PR board). Herdr's own shipped mods, personal clones of them, themes, layouts and the Herdr-managed pi extension are not here: they are the app's files, so they sit in the private overlay. The same goes for third-party skill snapshots. In your own fork, keep them out of anything you publish.

`dunce/render-diagram` is a compiled binary and `gpui-kit.d.ts` is generated; both are git-ignored. Build the renderer with `swiftc render-diagram.swift -o render-diagram` in `herdr-mods/dunce`.

For the older Herdr (the multiplexer, with plugins linked via `herdr plugin link`), see `herdr/` (merged in from the former gurveerlali/herdr, history kept): a markdown viewer (`hmd`), a worktree search plugin and a config. Link its plugins with `herdr plugin link herdr/md-viewer/plugin` from this repo.

## Licence

MIT, see `LICENSE`.
