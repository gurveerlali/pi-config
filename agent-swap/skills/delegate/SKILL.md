---
name: delegate
description: "Use when you want a second opinion, an independent code review, a different model's take, or to hand a self-contained task to another coding-agent harness (Claude Code, Pi or Antigravity agy) running headless, and bring its answer back into this session. Also use when the user says delegate, handoff, ask claude/pi/agy, or get another agent to check this."
---

# Delegate to another harness

agent-swap supports up to three coding agents: Claude Code (`claude`), Pi (`pi`) and Antigravity CLI (`agy`). Use whichever are installed (`agent status` lists them). `agent-delegate` runs one of them headless in the current directory, prints its final answer to stdout, and saves a transcript.

```bash
agent-delegate --to claude "brief"          # read-only (plan mode) by default
agent-delegate --to pi --model <model-id> "brief"
agent-delegate --to agy "brief"
git diff origin/main...HEAD | agent-delegate --to claude "Review this diff for bugs"   # stdin becomes <context>
agent-delegate --to pi --write "brief"      # only when the user wants the other agent to edit files
agent-delegate --to claude --dry-run "brief"   # show the exact command
```

`$AGENT_HARNESS_ACTIVE` names the harness you are running in, if `agent` started you. Normally pick a **different** one.

## When to delegate
- A second opinion on a design, a bug diagnosis, or a risky diff before you call it done.
- An independent review: the other agent has not seen your reasoning, so it catches what you rationalised.
- Model-specific strengths: e.g. Gemini via `agy` for very long context, Claude via `claude` for review.
- The user asks for it.

Do not delegate trivial lookups, or work that needs this session's context and cannot be written down in a brief.

## Write a self-contained brief
The sub-agent starts with **no memory of this conversation**. Include:
1. The goal and why it matters, in one or two sentences.
2. Exact file paths, branch, commands or diff to look at (or pipe them in on stdin).
3. What you already concluded, if you want it challenged, or nothing if you want an unbiased view.
4. Constraints: read-only, do not commit, scope limits.
5. The answer you want back: format and length, e.g. "a numbered list of issues with file:line, most severe first, under 300 words".

## Run it and use the result
- Run it with your shell tool. It can take minutes; the default timeout is 900s (`--timeout` to change). If your harness has a background-job tool, use it for long runs.
- Stdout is the sub-agent's answer. Stderr ends with `agent-delegate: <h> exit <rc>; transcript <path>`.
- Treat the answer as advice, not truth: verify its claims against the code before acting, and tell the user which points you accepted or rejected and why.
- Quote or summarise the useful parts in your reply and mention the transcript path.

## Plan then implement
When one harness plans and another implements, use the `plan-handoff` skill: the plan file is the handoff, and its readiness check (the implementer reads the plan read-only and lists gaps) is a delegation with this tool.

## Guard rails
- Read-only is the default. Use `--write` only when the user asked for the other agent to change files, and never on the same files you are editing concurrently.
- Nesting is blocked: a delegated agent cannot delegate again (`AGENT_DELEGATE_DEPTH`, max from `~/.config/agent-swap/config.json`).
- If a harness is not installed or not signed in (agy needs `agy` run once to sign in), say so and pick another.
- Never put secrets in the brief; transcripts are saved to `~/.local/state/agent-swap/delegations/`.
