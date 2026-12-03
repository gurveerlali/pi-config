---
name: tidy
description: Use when {{OWNER}} asks to tidy, clean up, retag, relabel, re-sort or reorder their open worktree spaces in the Herdr app, or when the sidebar names, kind tags or order look wrong or stale (e.g. a ticket space whose branch now has a PR). Also closes worktrees whose PRs have merged, and lists closed-unmerged ones for their yes.
---

# tidy

Closes worktrees whose PRs have merged, then renames, kind-tags and reorders the Herdr spaces for the remaining {{REPO_NAME}} worktrees, following the Hub's rules (`~/.pi/agent/prompts/hub.md`: "Label", "Archived spaces", "Space order", "Cleanup"). If those rules and this file disagree, hub.md wins; tell {{OWNER}}.

Commands: `herdr-app --skill` (window) and `hc --skill` (terminals). Never use the old `herdr` CLI. Never launch bare `herdr-app`, and never restart the app or core.

## Hard rules

- **Git changes only in step 1b (Clean up).** Outside it, never create, remove or modify worktrees or branches. Never create spaces.
- **Merged and closed PRs are always removed** ({{OWNER}}'s instruction, hub.md "Cleanup"), even when dirty or holding commits the PR head lacks. Nothing is lost silently: uncommitted changes are stashed first and the deleted branch's SHA is reported. The only such worktree left alone is one whose space has an agent `working` right now; the next run takes it. Never `--force`. Never touch `{{REPO_ROOT}}` itself.
- **No state files.** Build everything fresh each run.
- **ARC is never renamed or retagged**, even if its branch has a PR. Archived = the space's folder is a line in `~/.pi/agent/hub/archived-worktrees.txt`.
- **Group parents (`herdr.group`) are never renamed or moved by tidy; members are sorted within their group.** A space whose terminal carries `herdr.group=<its own name>` (e.g. `<project>`) is a group parent: never rename it and leave its kind tag alone (project hubs carry `HUB`). A space whose terminal carries `herdr.group=<parent name>` is a group member: rename and retag it by the normal rules, and sort it among its group's members (step 5); the `spaces-kind` sidebar mod nests members under their parent. Check labels with `hc get <terminal>`.
- The hub's own space (folder `{{REPO_ROOT}}`, named `{{REPO_NAME}}`) stays first, carries the `HUB` kind tag (set by hand; tidy never changes it), and is never renamed.

## 1. Gather

```sh
herdr-app ls                                   # spaces > tabs > terminals (id, name, folder)
git -C {{REPO_ROOT}} worktree list --porcelain     # worktree paths + branches
cat ~/.pi/agent/hub/archived-worktrees.txt
```

Per space, take `folder` and get the branch with `git -C <folder> branch --show-current`. Use `hc get <terminal>` for current labels. For each candidate branch: `gh pr list --head <branch> --state all --json number,state --repo {{MAIN_REPO}}`.

## 1b. Clean up merged and closed PRs

For every {{REPO_NAME}} worktree (from `git worktree list`, excluding `{{REPO_ROOT}}`), whether or not it has a space, find its PR: for a `{{BRANCH_PREFIX}}/review-<login>-pr<n>` branch it is PR `<n>` (`gh pr view <n> --json number,state,headRefOid`); otherwise `gh pr list --head <branch> --state all --json number,state,headRefOid` (take the newest). Skip worktrees with no PR or an OPEN PR.

For a MERGED or CLOSED PR, run the hub.md "Cleanup" checks:

1. `git -C <path> status --porcelain` is empty.
2. Commits landed: fetch the PR head if missing (`git -C {{REPO_ROOT}} fetch -q origin <headRefOid>`), then `git -C <path> merge-base --is-ancestor HEAD <headRefOid>`, or every line of `git -C <path> cherry <headRefOid> HEAD` starts with `-`.
3. No agent in its space is `working` (`hc get` on each terminal).

Then:

MERGED and CLOSED are handled the same way:

- **Agent working (check 3 fails) → keep** this run and report it.
- **Otherwise → always remove**, whatever checks 1 and 2 say:
  1. If check 1 failed (dirty): `git -C <path> stash push --include-untracked -m "tidy: <path> <branch> #<PR>"`, and report the stash message (recover later with `git -C {{REPO_ROOT}} stash list`). If the stash fails, keep the worktree and report why.
  2. `herdr-app do space.close --id <space> --confirmed true` if it has a space (ends its terminals).
  3. `git -C {{REPO_ROOT}} worktree remove <path>`. If git refuses, report why; never `--force`.
  4. `git -C {{REPO_ROOT}} branch -d <branch>`; if that refuses, use `-D`. If check 2 failed (commits not in the merged head, e.g. the author rebased), report the branch's last SHA (`git rev-parse <branch>` before deleting) so it can be recovered from the reflog.
- For a CLOSED PR, say "closed, not merged" next to it in the report, so a closed PR of {{OWNER}}'s own with unlanded commits is visible (its SHA is in the report and the reflog).
- Archived worktrees follow the same rules (archiving protects labels, not cleanup). Removing one does not edit the archive list; report it so {{OWNER}} can drop the line.

After any removal, run `git -C {{REPO_ROOT}} worktree prune`, then continue with step 2 using a fresh `herdr-app ls`.

## 2. Classify (by branch, not space name; first match wins)

| Kind | Test | Space name |
|---|---|---|
| hub | folder `{{REPO_ROOT}}`, name `{{REPO_NAME}}` | unchanged, tag `HUB` (never changed by tidy) |
| ARC | folder in archive list | unchanged |
| REV | branch `{{BRANCH_PREFIX}}/review-<login>-pr<n>` | `<login><n>` (login lowercased, strip chars outside `[a-z0-9_-]`) |
| PR | branch has an OPEN or MERGED PR (ignore CLOSED) | `<PR number>` |
| ENG | other `{{BRANCH_PREFIX}}/<ticket>-<topic>` (e.g. `eng-123-...`) | `<ticket number>`, e.g. `123` |
| TSK | anything else, incl. folders outside {{REPO_NAME}} such as `~/.pi/agent` | `task-<topic>` |

For TSK, keep the space's current name if it is a `task-*` name **or any custom name {{OWNER}} chose** (e.g. `<project>`): only rename a TSK space whose current name is a leftover number-style label (a bare number like `5458`, or `<login><n>` from an old review), deriving `<topic>` from the branch or folder (`{{REPO_ROOT}}-task-demo-slides` → `task-demo-slides`). PR, ENG and REV names are always enforced.

This covers rename on promotion: a ticket or task branch that gained a PR classifies as PR and is renamed to `<n>`.

**Unreadable spaces:** if the folder is gone, git can't read a branch (the agent moved its work to a new worktree), or `branch --show-current` is empty because HEAD is detached (an agent mid-rebase or mid-merge), do not guess. Skip it entirely (no rename, tag or classification) and report it. Leave it where it is in the order.

## 3. Rename

Only when the current name differs. Always one JSON object; flag form drops numeric names:

```sh
herdr-app do space.rename '{"id":"<space>","name":"4968"}'
```

## 4. Tag every terminal

Every terminal in every tab of the space, not just the first. Skip terminals whose id is null in `herdr-app ls`. Skip if `hc get` already shows the right value.

```sh
hc label <terminal> herdr.kind=<PR|ENG|REV|TSK|ARC>   # HUB is set by hand on group parents; tidy never sets or clears it
```

ARC spaces: leave existing tags alone. (If an ARC space has no tag at all, report it rather than tag it.)

## 5. Reorder

Target order (group parents and members excluded, see Groups): hub, PR ascending by number, ENG ascending by ticket number, REV ascending by PR number, TSK (alphabetical), ARC last (keep their current relative order). Skipped (unreadable) spaces are not part of the target; ignore them when comparing.

Then, for each group, place its members directly under the parent, sorted by the same blocks (PR ascending, ENG ascending, REV ascending, TSK alphabetical). The parent itself never moves.

Helper scripts kept next to this file: `clean.py` (step 1b; pass path suffixes to skip, e.g. a live lead's worktree) and `retag_order.py` (steps 2–5, including group-member sorting). Copy them to `/tmp` or run them in place.

`space.move` index is 1-based (1 = first):

```sh
herdr-app do space.move '{"id":"<space>","index":<n>}'
```

Moves shift other spaces. So:

1. Re-read `herdr-app ls` before each pass. Move spaces from index 1 upward, only those not already at their target position.
2. Repeat passes until the order matches or a pass makes no change. Cap at about 5 passes.
3. Report anything still out of place. Spaces outside `{{REPO_ROOT}}` (e.g. `task-<topic>`) have stuck before; just report them.

## 6. Report

- {{REPO_NAME}} worktrees (from `git worktree list`, excluding `{{REPO_ROOT}}` itself and archived ones with spaces) that have **no space**: one line each. Do not create spaces.
- Output a short summary: worktrees removed (space, path, branch, PR, merged or closed, plus any stash message or unlanded-commit SHA), merged or closed ones kept because an agent is working, renames (old → new), retags, moves, and anything unfixed (unreadable spaces, stuck order, missing spaces). If nothing changed, say so.

## Common mistakes

- Classifying by space name. A space named `123` may now be PR `5870`.
- Treating CLOSED PRs as PR.
- Renaming or retagging ARC because its branch got a PR.
- `--name 4968` flag form (numeric name silently dropped).
- Tagging only the first terminal.
- Single reorder pass, or looping forever.
- Removing a merged or closed PR's worktree while its agent is working.
- Removing a dirty worktree without stashing first, or deleting a branch with unlanded commits without reporting its SHA.
- Using `--force` on `git worktree remove`.
