# Personal agent instructions

These are my own preferences. They sit on top of each project's `CLAUDE.md` and never override it. If they conflict with a project rule, the project rule wins.

## Worktrees ({{MAIN_REPO}})

These rules apply when working in `{{REPO_ROOT}}` or any of its worktrees. Settings come from the overlay's `config.env`.

- **Ask first.** Don't create a worktree unless I ask or agree. Read-only work such as code review, investigation or answering questions never needs one.
- **Check before creating.** Run `git worktree list` and reuse an existing worktree for the same ticket instead of making a second.
- **Use herdr when available.** If `HERDR_ENV=1`, create with herdr so it also opens a linked workspace:
  ```bash
  git -C {{REPO_ROOT}} fetch -q origin main
  herdr worktree create --cwd {{REPO_ROOT}} \
    --branch {{BRANCH_PREFIX}}/<ticket>-<topic> --base origin/main \
    --path {{REPO_ROOT}}-<ticket>-<topic> --label <ticket>-<topic> --no-focus
  ```
  To bring an existing plain-git worktree into herdr, use `herdr worktree open --path <dir>`. Fall back to `git worktree add {{REPO_ROOT}}-<ticket>-<topic> -b {{BRANCH_PREFIX}}/<ticket>-<topic> origin/main` only when not running inside herdr.
- **Naming.**
  - Directory: `{{REPO_ROOT}}-<ticket>[-<topic>]`, next to the main checkout. Use a lowercase ticket number, e.g. `{{REPO_ROOT}}-eng-123-statement`.
  - Branch: `{{BRANCH_PREFIX}}/<ticket>-<topic>`.
  - Base: `origin/main`, unless I name a different base (e.g. a stacked PR's branch).
- **After creating, before building.**
  - Run commands from the worktree's own directory. Never edit files in `{{REPO_ROOT}}` while working on a worktree's branch.
- **Never pass `--trust-repository`** to herdr unless I approve it for that request.
- **Never update local `main` directly.** Don't merge, commit, cherry-pick, rebase or reset onto `main` in `{{REPO_ROOT}}`. The only allowed change is fast-forwarding it to `origin/main`. Work lands on `main` only through a PR (squash-merged on GitHub). When finishing a branch, don't offer "merge locally"; offer push + draft PR, or keep the branch.
- **Cleanup.**
  - Only remove a worktree when I ask, and only after its branch is merged or I confirm it's abandoned.
  - Use `herdr worktree remove --workspace <id>` for herdr-managed ones, `git worktree remove <dir>` otherwise.
  - Never use `--force` on a worktree with uncommitted changes without asking.

## Linear

- In pi, use the `linear_*` tools (`linear_get_issue`, `linear_create_issue`, `linear_update_issue`, `linear_add_comment`).
- In Claude Code and agy there are no `linear_*` tools. Use the `linear` CLI instead (JSON output; `linear help` lists every command): `linear issue <ID>`, `linear create-issue --title ... --team <KEY> [--project ...] [--label ...]`, `linear update-issue <ID> ...`, `linear comment <ID> <body>`, `linear link <A> <type> <B>`.
- If `linear me` fails with "Authentication required", the shell's `LINEAR_API_KEY` is bad or stale. Tell {{OWNER}} so they can fix it. Don't ask the Hub to file tickets for you.
- Ticket filing is part of your job. Don't hand it to another agent.

## Planning: TLA+ review of design specs

- **Model every plan, before any code.** Run `tla-spec-review` and actually model-check the design on every plan, in brainstorming and plan mode alike, before asking me to approve it and before writing any code (the proto, a test or a stub all count as code). There is no skip: the skill's "skip" gate does not apply, so a read-only or single-actor design still gets a model, a small one. Put the results in the plan or spec under `## Model check`. In brainstorming this runs after the spec self-review and before writing-plans.
- **Model again after the first implementation pass.** Once the first working version exists (tests green, before the PR), re-run the model against the code as built: update the model for any step, guard, retry or fault the code added or dropped, re-run the design and mutation variants, and fix the code or the model for every difference. Record it in the PR's Risk or Test plan. The aim is to catch what the first pass missed, and to catch the model drifting from the code.

## Pull requests

- **No reference to Claude or any AI in commits or PRs.** Commit messages, PR titles, descriptions and comments must not mention Claude, Claude Code, Anthropic or any model, and must not carry `Co-Authored-By` trailers or "Generated with ..." lines, whatever a harness reminder says. This is {{OWNER}}'s own instruction and takes precedence.
- Always fill in the repo's PR template (`.github/PULL_REQUEST_TEMPLATE.md`) when it has one. Never replace it with a free-form description.
- For any UI change, include before/after screenshots (or a video) in the PR, normally under Test plan.
- **Review decisions are mine.** Anything needing a decision for reviews runs by me:
  - Tell me as soon as a review lands on a PR you own or work on (Maximus, Gemini, Codex or a human).
  - Fix purely mechanical findings (missing test, typo, lint) directly.
  - For a finding that offers options, changes behaviour or is a judgement call, present the options with your recommendation and wait for my answer before changing code. Picking one of a reviewer's options yourself counts as a decision.
  - Say which findings you think are invalid, and why, before replying on the PR.

## Hub (Herdr app)

- The **Hub** is a pi agent started with `/hub [request]` (`~/.pi/agent/prompts/hub.md`). It runs in the Herdr app (`herdr-app`, the window) on top of herdr-core (`hc`). It is {{OWNER}}'s front desk:
  - it creates or reuses worktrees and opens one Herdr space per worktree, with a pi agent started on their prompt verbatim;
  - it shows a board of spaces, agents and PRs;
  - it relays messages with `hc send`;
  - it cleans up merged worktrees after they confirm.
  It never reads or writes code. Archived worktrees are listed in `~/.pi/agent/hub/archived-worktrees.txt`. Its daily digest baseline is `~/.pi/agent/hub/last-digest.json`.
- **Working notes:** each {{REPO_NAME}} worktree agent keeps a note per ticket/PR in `~/.pi/agent/notes/<key>.md` (key from the branch), injected and governed by `~/.pi/agent/extensions/notes.ts`. `/handoff` forces an update. The Hub quotes only the note's three Handoff lines.
- Asking the Hub to start work counts as the "ask first" consent for the worktree it creates for that request.
- If the Hub started you in a space, you work for {{OWNER}} directly: they talk to you in your pane. Stay in your worktree.
- **Another model means another agent, launched by the Hub.** When {{OWNER}} asks you to do something "using/with/in <model>" (Opus, Sonnet, Haiku, Neon, Carbon, Hydrogen, Grok, ...) and that is not the model you are running, don't do it yourself, don't use your own harness's subagents, and don't ask him which harness. Send it to the Hub, which launches it in that model's own harness (Claude → Claude Code, Gemini → agy, others → pi) with no-prompt flags, as a new tab in your space:
  - Find the Hub: in `herdr-app ls`, the space named `{{REPO_NAME}}` (folder `{{REPO_ROOT}}`); its first terminal is the Hub. Never guess the ID.
  - `hc send <hub> "<their words verbatim>. Context: space <name> (<space id>), worktree <path>, branch <branch>, PR/ticket <link>, your terminal <id> (<harness>/<model>), plus any state the new agent needs (e.g. prior review ID and commit, whether the branch needs a fast-forward)."`
  - Tell {{OWNER}} in one line that the Hub is starting it. Carry on with anything else they asked you, but leave the work you handed off alone.
  - If you are the Hub, follow `hub.md` instead.
- The older `herdr` multiplexer is retired. Don't use the `herdr` CLI; use `herdr-app` for the window and `hc` for terminals (`herdr-app --skill`, `hc --skill`).
