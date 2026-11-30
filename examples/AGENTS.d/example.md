
## Repo-specific rules (example)

Every `*.md` in your overlay's `AGENTS.d/` is appended to `~/.pi/agent/AGENTS.md`, with `{{KEY}}` placeholders from `config.env` filled in.
Put rules that only apply to your repo or employer here, for example:

- After creating a worktree in `{{REPO_ROOT}}`, run the repo's setup command.
- Every PR gets a given reviewer.
