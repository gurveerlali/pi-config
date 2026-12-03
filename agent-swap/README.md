# agent-swap

One front door for the coding-agent CLIs on your machine: **Claude Code** (`claude`), **Pi** (`pi`) and **Antigravity CLI** (`agy`). Use whichever subset you have installed.

- **`agent`** starts the right harness for the task or repo, with your args passed through unchanged.
- **`agent-sync`** keeps one set of global instructions, plus your skills, prompts and MCP servers, visible to every harness. It is additive: it never overwrites or deletes.
- **`agent-delegate`** runs another harness headless as a sub-agent and prints its answer, e.g. for a second opinion or an independent review.
- **`agent-bench`** reads your local pi, Claude Code and agy logs and compares token spend per unit of work before and after you started switching harnesses.
- Two skills teach your agents to use these: **`delegate`** and **`plan-handoff`**.

```
            ┌──────────── agent ────────────┐
 you ──────►│ flag / env / .harness / pin / │──► claude | pi | agy
            │ task route / default          │
            └───────────────────────────────┘
 agent-sync      ~/.pi/agent/AGENTS.md ──► ~/.claude/CLAUDE.md (@import), ~/.gemini/AGENTS.md (symlink)
                 skills / prompts / MCP ──► linked or suggested across harnesses
 agent-delegate  harness A ──(brief + stdin)──► harness B headless, read-only ──► answer + transcript
```

## Requirements

- macOS or Linux with `bash`, `git`, `python3`, `jq` and `perl`.
  - On a fresh Mac: `xcode-select --install` gives you git and python3; `brew install jq` if `jq` is missing (macOS 15+ ships it).
- At least one of `claude`, `pi`, `agy`. You can install more later; nothing needs re-running except `agent sync`.
- `~/.local/bin` on your `PATH`. The installer tells you if it isn't.

## Install

```bash
git clone git@github.com:gurveerlali/pi-config.git ~/pi-config   # any location works
~/pi-config/agent-swap/install.sh --dry-run   # optional: see what it would do
~/pi-config/agent-swap/install.sh
agent status
agent sync            # dry run: what it would link/create
agent sync --apply    # do it
```

What `install.sh` touches. It creates only symlinks back into the clone, so `git pull` updates everything:

| Path | What |
|---|---|
| `~/.local/bin/agent`, `agent-sync`, `agent-delegate`, `agent-bench` | the commands |
| `~/.config/agent-swap/config.json` | tracked defaults (`config/config.json`) |
| `~/.config/agent-swap/config.local.json` | **your** overrides; created once, never tracked, never overwritten |
| `~/.agents/skills/delegate`, `~/.agents/skills/plan-handoff` | the skills (pi and agy read this dir; `agent sync --apply` links them into `~/.claude/skills` for Claude) |

How `install.sh` behaves:
- It's safe to re-run: existing correct links are reported as `ok`.
- If something else is already at one of those paths, it's moved to `~/.local/state/agent-swap/backups/<timestamp>/` before linking.
- If no harness is installed it still installs, with a warning.
- On first run it picks your default harness (first installed of claude, pi, agy) and your instructions source (an existing global rules file) and writes them to `config.local.json`.
- Override the locations with `AGENT_SWAP_BIN_DIR` and `AGENT_SWAP_CONFIG_DIR`.

## Uninstall

```bash
~/pi-config/agent-swap/install.sh --uninstall
```

It removes only the links that point into this repo. It keeps:
- `config.local.json` and `pins.json`;
- the backups under `~/.local/state/agent-swap/backups/`;
- anything `agent sync --apply` created (listed in `~/.local/state/agent-swap/sync-manifest.json`). Remove those by hand if you want them gone.

## Configure

Two layers:
- `config/config.json`: shared defaults, tracked in the repo.
- `~/.config/agent-swap/config.local.json`: yours, deep-merged on top (objects merge; arrays and scalars replace).

Put personal settings in the local file, never in the repo. Example:

```json
{
  "default": "claude",
  "sync": {
    "instructions_source": "~/.claude/CLAUDE.md",
    "protected_repos": ["~/work/monorepo", "~/work/monorepo-*"],
    "exclude_skills": ["my-pi-only-skill"],
    "exclude_prompts": ["my-pi-only-prompt"]
  },
  "tasks": { "quick": { "harness": "agy" } },
  "harnesses": { "agy": { "env": { "AGY_ADC_AUTH": "1" } } },
  "delegate": { "unset_env": ["TMUX_PANE"] }
}
```

| Key | Meaning |
|---|---|
| `default` | harness used when nothing else picks one |
| `tasks.<review\|plan\|edit\|quick>` | harness + per-harness flags for `agent <task>` |
| `sync.instructions_source` | the one global rules file every harness should see |
| `sync.protected_repos` | paths/globs where `agent-sync` only reports, never writes (e.g. shared repos with their own conventions) |
| `sync.exclude_skills`, `sync.exclude_prompts` | names that stay harness-specific |
| `sync.pi_loads_project_claude_resources` | pass a repo's `.claude/skills` and `.claude/commands` to pi |
| `harnesses.<h>.env` | extra env vars when launching that harness |
| `delegate.unset_env` | env vars removed from delegated sub-agents (e.g. a terminal multiplexer's pane id, so a sub-agent can't drive your session) |
| `delegate.timeout_seconds`, `delegate.max_depth` | sub-agent timeout (900s) and nesting limit (1) |

**Add a harness:** add an entry under `harnesses` with:
- `bin`;
- `headless`, `ephemeral`, `readonly`, `write` (flag arrays);
- `prompt_after_headless` and `env`;
- `instructions`, `skills`, `reads_shared_skills`, `prompts` and `mcp`.

Then add its flags to each `tasks.*.args`.

## `agent`

```bash
agent "fix the flaky test"            # default harness
agent --claude | --pi | --agy ...     # or --harness <name>
agent review | plan | edit | quick [prompt]
agent use claude                      # pin the current repo; agent use --clear
agent which [task]                    # print the selected harness and why
agent status                          # harness + reason, versions, routes, pins, sync state
agent sync [--apply]                  # runs agent-sync
agent delegate --to pi "..."          # runs agent-delegate
```

**Selection order**, first match wins:
1. Flag: `--harness X`, `--claude`, `--pi`, `--agy`
2. `AGENT_HARNESS` environment variable
3. A `.harness` file, searched from the current directory up to the git root
4. A pin in `~/.config/agent-swap/pins.json` (exact path or glob key such as `"~/work/*"`)
5. Task route (`review`, `plan`, `edit`, `quick`). `review` with no prompt reviews your uncommitted changes and unpushed commits.
6. `default`

`agent use <h>` writes a `.harness` file only when git ignores it, or when you're outside a git repo. Otherwise, and always in `protected_repos`, it stores a pin instead, so nothing gets committed by accident.

**Headless mode:** pass `-p`, or pipe stdin/stdout, and `agent` adds the harness's headless flag. agy's `-p` takes the prompt as its value, so `agent` places it just before the prompt (the last argument) and folds piped stdin into it. Put the prompt last for agy. If the prompt's first word is a subcommand name, start with `agent -- ...`.

## `agent-sync`

Dry run by default. `--apply` makes the changes, `--apply-mcp` also adds MCP servers, and `--summary` prints one line.

- **Instructions:** `sync.instructions_source` is the single source.
  - Claude gets a `~/.claude/CLAUDE.md` that `@imports` it, plus a section for Claude-only overrides.
  - pi and agy get a symlink.
  - An existing file that doesn't already import or link the source is reported as a conflict and left alone.
- **Skills and prompts:** anything that exists in only one place is symlinked into each harness that can't see it.
  - pi and agy read `~/.agents/skills` natively.
  - Prompts go between `~/.pi/agent/prompts`, `~/.claude/commands` and `~/.gemini/config/global_workflows`.
  - **Same name with different content is a conflict: it's reported, never overwritten.**
- **MCP:** compares `~/.claude.json`, `~/.pi/agent/mcp.json` and `~/.gemini/config/mcp_config.json`, then prints (or with `--apply-mcp` runs) the `add` commands for anything missing.
- **Project** (inside a git repo):
  - It reports which instruction files each harness will load.
  - Outside `protected_repos`, `--apply` adds a missing bridge: a `CLAUDE.md` containing `@AGENTS.md`, or an `AGENTS.md -> CLAUDE.md` symlink.
- It never deletes. Everything it creates is recorded in `~/.local/state/agent-swap/sync-manifest.json`.

### Caveat: agy doesn't read `CLAUDE.md`

The three harnesses look for different file names:

| | Claude Code | Pi | agy |
|---|---|---|---|
| Global rules | `~/.claude/CLAUDE.md` | `~/.pi/agent/AGENTS.md` | `~/.gemini/AGENTS.md` / `GEMINI.md` |
| Project rules | `CLAUDE.md` | `AGENTS.md` or `CLAUDE.md` | `AGENTS.md`, `GEMINI.md` only |
| Skills | `~/.claude/skills`, `.claude/skills` | `~/.pi/agent/skills`, `~/.agents/skills`, `.agents/skills` | `~/.gemini/config/skills`, `~/.agents/skills`, `.agents/skills` |

- **Globally**, `agent sync --apply` handles this: `~/.gemini/AGENTS.md` becomes a symlink to your instructions source. If you already have a `~/.gemini/AGENTS.md`, it's reported and kept; merge it by hand.
- **In a repo that only has `CLAUDE.md`**, agy sees no project rules. Run `agent sync --apply` in the repo to add an `AGENTS.md -> CLAUDE.md` symlink, or create one yourself. Check first that the repo is happy to have it committed. In `protected_repos` it only reports.
- `@imports` inside a `CLAUDE.md` are a Claude feature. agy and pi read the file literally, so rules pulled in by `@path` lines aren't visible to them.
- Pi doesn't load a repo's `.claude/skills` unless `sync.pi_loads_project_claude_resources` is true.

## `agent-delegate`

```bash
agent-delegate --to claude "Review internal/foo for concurrency bugs; list file:line issues"
git diff origin/main...HEAD | agent-delegate --to agy "Review this diff"   # stdin becomes <context>
agent-delegate --to pi --write "Add a unit test for X"                     # edits allowed
agent-delegate --to claude --dry-run "..."                                 # print the command only
```

- Read-only by default: Claude `--permission-mode plan`, pi read-only tools, agy `--mode plan`. Add `--write` to allow edits.
- No saved session. Timeout from `delegate.timeout_seconds`. Nested delegation is blocked (`delegate.max_depth`).
- The sub-agent's answer goes to stdout. A transcript is saved under `~/.local/state/agent-swap/delegations/`, so don't put secrets in briefs.

## `agent-bench`

Benchmarks token spend per unit of work: a baseline period (one harness, before you started switching) against the period after it. It reads only usage and metadata fields from your local logs, and nothing leaves your machine.

```bash
agent-bench                          # "after" starts the day you installed agent-swap
agent-bench --split 2026-11-27       # first day of the "after" period
agent-bench --redact                 # hash worktree names and PR numbers before sharing
agent-bench --fetch-prices           # refresh config/prices.json from Google's billing catalog
```

It writes `report.md`, `chart.svg`, `units.csv` and `turns_summary.csv` to `~/.local/state/agent-swap/bench/<date>/` (change with `--out`).

**Sources**
| Harness | Read from | Notes |
|---|---|---|
| pi | `~/.pi/agent/sessions/**/*.jsonl` | Includes subagent sessions. |
| Claude Code | `~/.claude/projects/**/*.jsonl` | Deduplicated by request. |
| agy | `~/.gemini/antigravity-cli/conversations/*.db` | Usage is decoded from protobuf: field 2 is uncached input, 5 cache read, 3 output. The mapping is inferred from the data; turn-by-turn totals are self-consistent and match pi's Gemini token mix. |

**Units of work** come from each session's working directory:
- **Reviews:** worktrees named `<repo>-<login>-prNNNN`, `<repo>-review-prNNNN`, `<repo>-pr-NNNN` or `<repo>-<login>-NNNN`.
- **Authored work:** worktrees whose name contains a ticket key (`--ticket-prefix`, default `eng`). With `gh` available, only tickets with a merged PR are counted.
- **Coordination:** sessions in the repo root itself, counted per active day.
- **Other:** everything else; reported, but not in the headline.

Repo roots are detected automatically (a directory with 3 or more `<name>-*` sibling worktrees). If your worktrees are named differently, pass `--map rules.json` with a list of `[regex, kind, key-template]` rules.

**Model and thinking level:** the report also splits spend by model and thinking level (pi's thinking level, Claude Code's effort, agy's model level). For Gemini it compares low, medium and high per call and per unit of work. It also estimates what the extra thinking cost on its own, so the harness doesn't get credit or blame for a model choice.

**Method:** cost is list price per token (`config/prices.json`: Vertex AI global endpoint from the Cloud Billing Catalog, plus Haiku at Anthropic first-party list price). The counterfactual prices each after-period unit at the baseline median for its kind, with a 90% bootstrap interval. The report splits after-period units into those where another harness did work and those still done only in the baseline harness. The second group is a control for drift between periods. Caveats (window size, model mix, list vs negotiated prices, unmeasured quality) are printed in every report.

## Skills

Both skills live in `skills/` and are linked into `~/.agents/skills`. Agents load them on their own when the description matches, or you can ask by name.

- **`delegate`** covers when to get a second opinion or an independent review from another harness, and how to write a self-contained brief. It runs `agent-delegate` and treats the answer as advice to verify, not truth.
- **`plan-handoff`** is for planning in one harness and implementing in another. The plan file, not the conversation, is the handoff. Before implementing, the implementer does a read-only readiness check through `agent-delegate` that lists gaps in the plan.

## agy (Antigravity CLI)

- **Install:** `curl -fsSL https://antigravity.google/cli/install.sh | bash`. It puts `agy` in `~/.local/bin`.
- **Sign-in:** by default, run `agy` once and sign in with your Google account.
- **Use gcloud ADC instead** (no browser; billed to your ADC quota project, like Claude Code or Pi on Vertex):
  - Set `"harnesses": {"agy": {"env": {"AGY_ADC_AUTH": "1"}}}` in `config.local.json`.
  - Run `gcloud auth application-default login`.
  - Also export `AGY_ADC_AUTH=1` in your shell profile if you want a bare `agy` to use ADC too.

## Troubleshooting

- `agent: command not found`: `~/.local/bin` isn't on `PATH`.
- `missing config`: re-run `install.sh`.
- `agent status` shows every harness, its version and why it was chosen.
- `agent sync` reports conflicts instead of fixing them. Resolve them by hand, or exclude the name.

## Tests

```bash
tests/run.sh    # temp HOME + stub binaries; touches nothing real
```

## Licence

MIT, see `LICENSE`.
