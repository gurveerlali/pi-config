---
name: plan-handoff
description: "Use when planning in one harness (Claude Code, Pi or agy) and implementing in another, or when picking up a plan another agent wrote. The plan file is the handoff, not the conversation. Also use when the user says hand off the plan, plan here and build there, or implement this plan."
---

# Plan in one harness, implement in another

The implementer never sees the planner's conversation. The **plan file** carries everything: write it so a fresh agent can build without guessing.

## Planner

### 1. Write the plan file
Put it in the worktree: `docs/superpowers/plans/<YYYY-MM-DD>-<topic>.md`. Leave it uncommitted unless the user wants it in the PR. Required sections:

1. **Goal and acceptance criteria**: what done looks like, checkable.
2. **Decisions**: each with the alternatives you rejected and why. This stops the implementer re-opening them.
3. **Constraints**: repo rules, what must not change, merge order, environments not to touch.
4. **Files to change**: paths, and what changes in each.
5. **Steps, in order**: each with its test and the exact command to run it.
6. **Open questions**, each marked `user-to-decide` or `implementer-to-decide` (with a default for the latter).

Link the spec if one exists. State the worktree path and branch at the top.

### 2. Readiness check (a delegation)
Before handing off, have the implementer's harness read the plan cold, read-only (see the `delegate` skill):

```bash
agent-delegate --to <implementer> "Read <plan path> and the spec it links, in this repo. You are about to implement it. Do not edit anything. List every ambiguity, gap, missing command or unstated assumption that would make you guess, most blocking first. Say 'ready' if there are none."
```

Fix each gap in the plan (or move it to open questions), then re-run until it says ready or only user-to-decide items remain. Treat the answer as advice and verify it against the code.

### 3. Hand off
Tell the user the plan path, worktree, branch, and the planner's terminal if known (so the implementer can `hc send` back). Resolve all `user-to-decide` questions first.

## Implementer
- Start in the **same worktree and branch** the plan names. Don't create another.
- Read the spec and the plan fully before editing anything.
- Follow the steps in order and run each step's test.
- When something is unclear, ask the planner instead of guessing: `hc send <planner terminal> "<question>"`, or `agent-delegate --to <planner> "<question + plan path>"`. Ask the user for `user-to-decide` items.
- Stay within the plan's constraints. If the plan is wrong, say so and propose a change rather than silently deviating.
- Report back: steps done, tests run and results, deviations.
