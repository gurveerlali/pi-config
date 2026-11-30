// Working notes ("second brain") for {{OWNER}}'s {{REPO_NAME}} worktrees.
//
// One markdown note per unit of work lives in ~/.pi/agent/notes/<key>.md, keyed by the
// worktree's BRANCH (not its folder: folders get reused for other tickets):
//   {{BRANCH_PREFIX}}/eng-123-anything        -> eng-123
//   {{BRANCH_PREFIX}}/review-<login>-pr123    -> pr-123
//   {{BRANCH_PREFIX}}/task-<topic>             -> task-<topic>
// ~/.pi/agent/notes/_{{REPO_NAME}}.md holds machine-wide noise (flaky tests, slow hooks) shared by
// every {{REPO_NAME}} worktree.
//
// On the first run of a session in a {{REPO_NAME}} worktree, the note, the Handoff sections of
// any notes it links to (eng-NNNN / pr-NNNN mentioned under "## Links"), and _{{REPO_NAME}}.md are
// added to the system prompt with instructions to keep the note up to date.
// /handoff asks the agent to rewrite the note now. The Hub reads the Handoff section for
// its board and daily digest.

import { execFileSync } from "node:child_process";
import * as fs from "node:fs";
import * as os from "node:os";
import * as path from "node:path";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

const NOTES_DIR = path.join(os.homedir(), ".pi", "agent", "notes");
const MAIN_REPO = "{{REPO_ROOT}}".replace(/^~/, os.homedir());
const SHARED_NOTE = "_{{REPO_NAME}}.md";
const MAX_NOTE_CHARS = 8000;
const MAX_LINKED = 4;

const TEMPLATE = `---
key: <key>
updated: <ISO timestamp>
---
## Handoff
- Did: <one line>
- Left: <one line>
- Needs {{OWNER}}: <one line, or "nothing">

## PRs & worktrees
- #<n> <open|draft|merged|closed> · base <branch> · <worktree path>

## Links
- <stacked on / depends on / blocks: eng-NNNN or pr-NNNN, and why>

## Waiting on others
- <who, what, since when>

## Notes
- Decisions: <only what is not already in an ADR or the PR; point to the ADR instead>
- Dead ends: <what was tried, why it failed, so nobody re-proves it>
- Reviewer habits: <per-reviewer, for this PR>
- Follow-ups promised: <ticket IDs>
- In flight: <what was half-done when the session stopped>`;

function git(cwd: string, args: string[]): string | undefined {
	try {
		return execFileSync("git", ["-C", cwd, ...args], { encoding: "utf8", stdio: ["ignore", "pipe", "ignore"] }).trim();
	} catch {
		return undefined;
	}
}

export function keyForBranch(branch: string): string | undefined {
	const b = branch.replace(/^{{BRANCH_PREFIX}}\//, "");
	let m = b.match(/^review-[a-z0-9_-]*?-?pr(\d+)$/i);
	if (m) return `pr-${m[1]}`;
	m = b.match(/^([a-z]{2,5})-(\d+)/i);
	if (m) return `${m[1].toLowerCase()}-${m[2]}`;
	m = b.match(/^task-([a-z0-9-]+)$/i);
	if (m) return `task-${m[1].toLowerCase()}`;
	return undefined;
}

function isRepoWorktree(cwd: string): boolean {
	const common = git(cwd, ["rev-parse", "--path-format=absolute", "--git-common-dir"]);
	return !!common && path.resolve(common) === path.join(MAIN_REPO, ".git");
}

function readIf(file: string): string | undefined {
	try {
		return fs.readFileSync(file, "utf8");
	} catch {
		return undefined;
	}
}

function section(note: string, heading: string): string | undefined {
	const m = note.match(new RegExp(`^## ${heading}\\s*\\n([\\s\\S]*?)(?=^## |(?![\\s\\S]))`, "m"));
	return m?.[1].trim() || undefined;
}

function cap(text: string): string {
	if (text.length <= MAX_NOTE_CHARS) return text;
	return `${text.slice(0, MAX_NOTE_CHARS)}\n[note truncated at ${MAX_NOTE_CHARS} chars: shorten it when you next update it]`;
}

function buildSection(key: string, branch: string, cwd: string): string {
	const file = path.join(NOTES_DIR, `${key}.md`);
	const note = readIf(file);
	const parts: string[] = [];

	parts.push(
		`Your working note for this unit of work is ${file} (key \`${key}\`, from branch \`${branch}\`; worktree ${cwd}).`,
		"It is {{OWNER}}'s personal memory across sessions and worktrees, and the Hub shows its Handoff lines on their board and daily digest.",
		"",
		"Rules:",
		"- Update the note when you finish a task, when you stop to wait on {{OWNER}} for a decision, or when they ask (/handoff). Skip it for quick Q&A turns where nothing changed.",
		"- Always rewrite `## Handoff` as exactly three lines (Did / Left / Needs {{OWNER}}) and set `updated:` to the current time. Edit the other sections in place; keep the whole note under ~60 lines.",
		"- Record dead ends with the reason, so the next agent does not re-prove them. Record decisions that reached this ticket from elsewhere (other worktrees, Slack, Linear).",
		"- Do not copy repo knowledge (CLAUDE.md, skills, ADRs, ubiquitous language) into the note; point to it. If a lesson applies beyond this ticket, say so to {{OWNER}} and propose a repo skill, CLAUDE.md line or ADR instead.",
		`- Machine-wide noise (flaky tests, pre-existing errors, slow hooks, missing credentials) goes in ${path.join(NOTES_DIR, SHARED_NOTE)}, one line each, not in the ticket note.`,
		"- The note may be stale. Trust git, gh and Linear over it when they disagree, and fix the note.",
		"",
	);

	if (note) {
		parts.push(`Current note (${file}):`, "```markdown", cap(note.trim()), "```");
		const links = section(note, "Links") ?? "";
		const linked = [...new Set((links.match(/\b(?:eng|pr)-\d+\b/gi) ?? []).map((k) => k.toLowerCase()))]
			.filter((k) => k !== key)
			.slice(0, MAX_LINKED);
		for (const k of linked) {
			const other = readIf(path.join(NOTES_DIR, `${k}.md`));
			const handoff = other && section(other, "Handoff");
			if (handoff) parts.push("", `Handoff of linked note ${k} (full note: ${path.join(NOTES_DIR, `${k}.md`)}):`, handoff);
		}
	} else {
		parts.push(
			"No note exists yet. Before your first update, check whether another note mentions this branch or its PRs (`grep -l` in the notes folder); otherwise create it from this template:",
			"```markdown",
			TEMPLATE.replace("<key>", key),
			"```",
		);
	}

	const shared = readIf(path.join(NOTES_DIR, SHARED_NOTE));
	if (shared?.trim()) parts.push("", `Known machine-wide noise (${SHARED_NOTE}):`, cap(shared.trim()));

	return parts.join("\n");
}

export default function notesExtension(pi: ExtensionAPI) {
	let key: string | undefined;
	let promptSection: string | undefined;

	pi.on("session_start", async (_event, ctx) => {
		key = undefined;
		promptSection = undefined;
		if (!isRepoWorktree(ctx.cwd)) return;
		const branch = git(ctx.cwd, ["rev-parse", "--abbrev-ref", "HEAD"]);
		if (!branch || branch === "main" || branch === "HEAD") return;
		key = keyForBranch(branch);
		if (!key) return;
		fs.mkdirSync(NOTES_DIR, { recursive: true });
		// Built once per session so the prompt stays stable (and cached) while the agent edits the note.
		promptSection = buildSection(key, branch, ctx.cwd);
	});

	pi.on("before_agent_start", async (event) => {
		if (!promptSection) return;
		event.systemPromptOptions.sections["working-note"] = promptSection;
	});

	pi.registerCommand("handoff", {
		description: "Rewrite this worktree's working note (~/.pi/agent/notes/<key>.md) now",
		handler: async (args, ctx) => {
			if (!key) {
				ctx.ui.notify("No working note: not a {{REPO_NAME}} worktree on a {{BRANCH_PREFIX}}/eng-*, review-* or task-* branch.", "warning");
				return;
			}
			const extra = args?.trim() ? ` Also note: ${args.trim()}` : "";
			pi.sendUserMessage(
				`Update your working note ${path.join(NOTES_DIR, `${key}.md`)} now, following the working-note rules: rewrite the three Handoff lines, set updated:, and bring the other sections up to date. Reply with just the three Handoff lines.${extra}`,
			);
		},
	});
}
