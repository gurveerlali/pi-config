---
name: project-burndown
description: Use when a project hub (a group parent running a project's worktree agents and a living Linear board ticket) needs to set up, refresh or publish the board's '## Burndown' section, daily or after a PR merges.
---

# Project burndown

A text burndown chart kept as a `## Burndown` section on the project's living Linear board ticket. Tool: `burndown.py` next to this file (`~/.pi/agent/skills/project-burndown/burndown.py`; usage in its header). Done = the ticket's PR merge date; scope = ticket created date clamped to the start date; the ideal line runs from start scope to 0 on the target date.

## Setup (once per project)

1. `mkdir ~/.pi/agent/hub/burndown/<project>/` and write `config.json` (fields documented in the header of `burndown.py`; copy another project's config if one exists): `board`, `project`, `title` (what the target is, e.g. "Demo 1"), `start`, `target` (YYYY-MM-DD; ask the user, never guess; the weekday is derived), `repo`, `hub_name`.
2. Run the refresh below, then add the section to the board (a new `## Burndown` heading before `## Merge order` if present).

## Refresh (daily and after each merge)

1. **Collect** (subagent, `gemini` is enough). The shell `LINEAR_API_KEY` may be revoked, so use the `linear_*` tools. Brief it: read the board with `linear_get_issue`, take every ticket row in the lane tables (`## A: ...` onward; one ticket per row, folded tickets keep their own row and the host PR number). For each ticket call `linear_get_issue` for `createdAt` and `state.name`. Stay under ~30 requests a minute. Write `<project>/data.json`: `{"fetched_at": ISO, "tickets": [{"id","lane","pr"|null,"created","state"}]}`. `pr` is the PR number from the row, null if none. Only ticket-row count changes mean scope changes, so keep the existing rows' `created` values and fetch only new or changed-state tickets when refreshing.
2. **Render:** `python3 ~/.pi/agent/skills/project-burndown/burndown.py ~/.pi/agent/hub/burndown/<project>/config.json --out /tmp/<project>-burndown.md`. It fails loudly if `gh` cannot read a PR; fix the number, do not skip it. `--today YYYY-MM-DD` reproduces a past day.
3. **Publish** (subagent). Brief it: `linear_get_issue` the board, replace only the text from `## Burndown` up to the next `## ` heading with the file's contents, byte-for-byte including the code block, edit in place with `linear_update_issue` on the freshly read description (others edit this ticket; keep everything else unchanged), update nothing else, then read the ticket back and confirm the section equals the file and the other sections are unchanged. Do not regenerate the description from scratch.
4. Add one line to the board's "Last updated" only if the hub already does so for other edits.

## Rules

- Target date and start date are config values; never hard-code a weekday in prose.
- Lane count is whatever the board has; the chart does not care.
- Do not edit the board without the user's consent the first time on a new project.
