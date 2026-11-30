---
name: tla-spec-review
description: Use when a design spec has just been written (e.g. docs/superpowers/specs/*-design.md during brainstorming) and before asking the user to review it or invoking writing-plans, especially when the design has concurrent actors, retries, webhooks, workflows or money movement.
---

# TLA+ Spec Review

## Overview

A written design spec gets one more review phase before the user sees it: translate its state, actions and invariants into a TLA+ model, run the TLC model checker, and feed every counterexample back into the spec. Reading finds the races you think of; TLC tries every interleaving within small bounds and shows the one you didn't.

**Announce:** "I'm using tla-spec-review to model-check the design spec."

Position in the brainstorming flow: write spec → spec self-review → **this skill** → user reviews spec → writing-plans.

## Gate: model or skip

Model the design when **any** of these hold (ADR-2026-11-25 D1):
- two or more independently scheduled actors (workflows, workers, webhooks, cron, an operator) write the same row, balance or money;
- a read-then-act step (check status, then write later);
- a Temporal workflow ID with more than one starter;
- an arithmetic invariant that must hold across DB constraints and retries.

Skip when: single-actor or read-only logic, CRUD, UI, docs; no spec file (brainstorming's chat-design path); or the user says skip. On skip, add one line to the spec, `## Model check` → `Skipped: <reason>`, and continue.

"I already found the races by reading" is not a skip reason. Fixes found by reading are exactly what the model must check: a fix nobody model-checked is a guess.

## Steps

1. **Inventory from the spec.** Actors; state variables (status columns, balances, ledger entries); each atomic step (one DB transaction, one RPC, one Temporal start; an activity is not atomic across workflows). The environment, explicitly: retries after a lost response, redelivery, concurrent delivery, crash between two writes, operator redrive.
2. **Properties before actions.** Turn each promise in the spec into an `INVARIANT` or action property (`[][Step]_vars`): at most one credit, terminal states final, totals balance at rest. A promise you cannot state as a property is a finding: the spec is ambiguous.
3. **Write the model** in `.tmp/tla/<topic>/<Topic>.tla` (if the repo doesn't already ignore `.tmp/`, add it to `.git/info/exclude`, not `.gitignore`). One entity, small bounds (two deliveries, one fault, one retry). One program counter per actor; each named step is one action that tests and sets it; flat state; comment every action with the spec section it models.
4. **Variants** (one `.cfg` each): the design as written; with each fault; one **mutation** per guard, with that guard removed, which **must** be violated. A property no mutation breaks checks nothing.
5. **Run TLC, one property per run, one worker**, 60 s cap per check (see Running TLC). Save output to `.tmp/tla/<topic>/results/<variant>-<property>.log`.
6. **Triage every counterexample** against the spec:

   | Class | Action |
   |---|---|
   | Design flaw | Fix the spec |
   | Model bug (spec has a guard the model lacked, or property too strict) | Fix the model; record what and why |
   | Spec ambiguity | Clarify the spec |
   | Policy question | Ask the user |

   Re-run until every property holds or each remaining violation is accepted with a reason. **For a proposed fix, model the fix and remove each piece in turn**: each removal must produce a counterexample, or that piece is unneeded.
7. **Feed back into the spec**: add a `## Model check` section (template below), commit, then go to the user review gate. Mention the findings in the review message. Each confirmed finding names a test that writing-plans must include.

## `## Model check` section template

```markdown
## Model check
Scope and bounds: <what was modelled, bounds, what was left out>
| Variant | Property | Result | States | Time |
|---|---|---|---|---|   (HOLDS / VIOLATED / EXPECTED; mutations must be EXPECTED)
Findings: <class, trace as named steps, spec change made>
Tests for the plan: <one integration test replaying each confirmed trace>
Model changes: <every property/variant change, with reason>
<details><summary>TLA+ model</summary> ...spec and cfgs... </details>
```

Word results as "holds within these bounds", never "proven". `.tmp/` is gitignored scratch; the committed record is this section. Commit a model under `<repo>/spec/tla/` with a `checks.toml` only if the user asks.

## Running TLC

**Runner:** if the repo documents its own TLA+ runner (a task or command in its CLAUDE.md or docs), follow it alongside this skill and run from `.tmp/tla/<topic>/`. Otherwise use the fallback below.

**Fallback:** pinned temurin-21 and tla2tools 1.7.4:

```bash
J=~/.cache/tla/tla2tools-1.7.4.jar
[ -f "$J" ] || { mkdir -p ~/.cache/tla && curl -sSLo "$J" https://github.com/tlaplus/tlaplus/releases/download/v1.7.4/tla2tools.jar; }
shasum -a 256 "$J" | grep -q 936a262061c914694dfd669a543be24573c45d5aa0ff20a8b96b23d01e050e88 || { echo "tla2tools checksum mismatch"; rm -f "$J"; }
mise exec java@temurin-21 -- java -XX:+UseParallelGC -cp "$J" tlc2.TLC \
  -deadlock -workers 1 -difftrace -cleanup -metadir states/<run> -config <Variant>.cfg <Topic>.tla
```
<!-- /FALLBACK -->

Fallback has no 60 s cap built in and macOS has no `timeout`: prefix the java command with `perl -e 'alarm 60; exec @ARGV' --`. `-deadlock` turns deadlock checking **off**; assert termination as a property if it matters. Give each run its own `-metadir`; run checks sequentially. If Java or the jar cannot be installed, stop and tell the user. Never skip silently.

Reading output: `Model checking completed. No error has been found.` = HOLDS. `Invariant X is violated` / `Action property ... is violated` / `Temporal properties were violated` = VIOLATED; the trace follows, one state per action. Over 60 s: shrink the bounds or the state (no global logs, no history variables), don't wait.

## Common mistakes

| Mistake | Fix |
|---|---|
| Fixing races by reading, then going straight to user review | Model the fixed design and mutate each fix |
| Modelling a whole activity as one atomic step | Split it at each RPC or transaction |
| Leaving the environment implicit | Retries, redelivery, concurrent delivery and crashes are explicit actions |
| A property every mutation still satisfies | The property is vacuous; rewrite it |
| Weakening a property to make TLC pass, unrecorded | Record every property change and why |
| Reporting "proven correct" | "Holds within these bounds", plus what the model left out |
