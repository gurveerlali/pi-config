#!/usr/bin/env node
// Generates & caches a plain-language ("idiot mode") explanation + BEFORE/AFTER
// flow diagrams for a GitHub PR using `gh`, `pi`, and `render-diagram`.
//
// Usage: node explain-pr.mjs <owner/repo> <prNumber> [--model <id>] [--thinking <level>]

import { execFile, execFileSync } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import os from "node:os";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";

const execFileAsync = promisify(execFile);

const DEFAULT_MODEL = "google-vertex/gemini-4-neon";
const DEFAULT_THINKING = "medium";
const MAX_DIFF_CHARS = 32000;

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const APP_HOME = process.env.HERDR_APP_HOME || path.join(os.homedir(), ".config", "herdr-app");
const CACHE_DIR = path.join(APP_HOME, "data", "dunce-cache");
const RENDERER = path.join(__dirname, "render-diagram");

const SKIP_DIFF_PATTERNS = [
  /(?:^|\/)pnpm-lock\.yaml$/,
  /(?:^|\/)package-lock\.json$/,
  /(?:^|\/)yarn\.lock$/,
  /(?:^|\/)go\.sum$/,
  /(?:^|\/)Cargo\.lock$/,
  /\.pb\.go$/,
  /\.sql\.go$/,
  /\.gen\.go$/,
  /\.generated\./,
  /\.snap$/,
  /\.min\.(?:js|css)$/,
  /openapi.*\.(?:json|yaml|yml)$/,
];

function parseArgs(argv) {
  const pos = [];
  let model = DEFAULT_MODEL;
  let thinking = DEFAULT_THINKING;
  for (let i = 0; i < argv.length; i++) {
    if (argv[i] === "--model" && argv[i + 1]) { model = argv[++i]; continue; }
    if (argv[i] === "--thinking" && argv[i + 1]) { thinking = argv[++i]; continue; }
    pos.push(argv[i]);
  }
  const [repo, numStr] = pos;
  const number = Number(numStr);
  if (!repo || !Number.isFinite(number) || number <= 0) {
    throw new Error("Usage: explain-pr.mjs <owner/repo> <prNumber>");
  }
  return { repo, number, model, thinking };
}

function runCmd(cmd, args, opts = {}) {
  return execFileSync(cmd, args, {
    encoding: "utf8",
    maxBuffer: 25 * 1024 * 1024,
    ...opts,
  });
}

async function runCmdAsync(cmd, args, opts = {}) {
  const { stdout } = await execFileAsync(cmd, args, {
    encoding: "utf8",
    maxBuffer: 25 * 1024 * 1024,
    ...opts,
  });
  return stdout;
}

function filterAndTrimDiff(rawDiff) {
  const chunks = rawDiff.split(/^diff --git /m).filter(Boolean);
  const kept = [];
  let skippedCount = 0;
  for (const chunk of chunks) {
    const firstLine = chunk.slice(0, chunk.indexOf("\n"));
    const match = /b\/(.+)$/.exec(firstLine);
    const filePath = match ? match[1].trim() : "";
    if (filePath && SKIP_DIFF_PATTERNS.some((re) => re.test(filePath))) {
      skippedCount++;
      continue;
    }
    kept.push("diff --git " + chunk);
  }
  let joined = kept.join("");
  let truncated = false;
  if (joined.length > MAX_DIFF_CHARS) {
    joined = joined.slice(0, MAX_DIFF_CHARS) + "\n... [diff truncated for brevity]\n";
    truncated = true;
  }
  return { diff: joined, skippedCount, truncated };
}

function extractJson(text) {
  const trimmed = text.trim();
  // Try fenced block first
  const fence = /```(?:json)?\s*([\s\S]*?)```/i.exec(trimmed);
  const candidate = fence ? fence[1].trim() : trimmed;
  try {
    return JSON.parse(candidate);
  } catch {
    const start = candidate.indexOf("{");
    const end = candidate.lastIndexOf("}");
    if (start >= 0 && end > start) {
      return JSON.parse(candidate.slice(start, end + 1));
    }
    throw new Error("Model did not return valid JSON");
  }
}

function normalizeGraph(g, fallbackTone) {
  if (!g || !Array.isArray(g.nodes) || g.nodes.length === 0) return null;
  const nodes = g.nodes.slice(0, 8).map((n, i) => ({
    id: String(n.id || `n${i}`),
    label: String(n.label || n.id || `Step ${i + 1}`).slice(0, 48),
    tone: ["bad", "good", "neutral"].includes(String(n.tone || "").toLowerCase())
      ? String(n.tone).toLowerCase()
      : fallbackTone,
  }));
  const ids = new Set(nodes.map((n) => n.id));
  const edges = (Array.isArray(g.edges) ? g.edges : [])
    .filter((e) => e && ids.has(String(e.from)) && ids.has(String(e.to)) && String(e.from) !== String(e.to))
    .slice(0, 12)
    .map((e) => ({
      from: String(e.from),
      to: String(e.to),
      label: e.label ? String(e.label).slice(0, 36) : "",
    }));
  return { nodes, edges };
}

function repoSlug(repo) {
  return repo.replace(/[^A-Za-z0-9._-]+/g, "_");
}

async function renderDiagramAsync(graph, outAbsPath) {
  const stdout = await new Promise((resolve, reject) => {
    const child = execFile(RENDERER, ["-", outAbsPath], { encoding: "utf8", maxBuffer: 5 * 1024 * 1024 }, (err, out) => {
      if (err) reject(err);
      else resolve(out);
    });
    child.stdin.end(JSON.stringify(graph));
  });
  const dims = JSON.parse(stdout.trim());
  const relPath = path.relative(APP_HOME, outAbsPath).split(path.sep).join("/");
  return { path: relPath, width: dims.width, height: dims.height };
}

function buildPrompt(pr, diffText) {
  const fileSummary = (pr.files || [])
    .slice(0, 40)
    .map((f) => `  - ${f.path} (+${f.additions}/-${f.deletions})`)
    .join("\n");

  return `You are explaining a GitHub Pull Request in "idiot mode" — crystal-clear, everyday plain English for a busy reviewer who wants the big picture in 10 seconds without wading through code jargon.

Rules:
1. NO file paths, NO function/symbol names, NO internal service codes (like "orc-consumer", "gat-main", "wrk-notify", "ui-admin", "CSP", "nonce", "ACH return R01"). Translate every concept into plain everyday words (e.g. "Customer app", "Admin portal", "Payment service", "Bank transfer", "Security rules", "Customer inbox").
2. "oneSentence": ONE plain-English sentence explaining what was missing/broken before and what this change does now. Max 35 words.
3. "bullets": 3 to 5 crisp, plain-English bullet points of what actually changed (each 8–18 words, starting with the plain subject, no markdown bolding or leading bullet dashes).
4. "before" and "after": Two parallel left-to-right flow diagrams so the reader can visually compare how things worked BEFORE vs AFTER.
   - Each diagram has 4 to 5 nodes and 3 to 6 edges, arranged cleanly in 3 to 4 left-to-right columns (avoid long 5-node chains — stack two parallel sources/targets when natural so the diagram stays compact and readable).
   - Keep the SAME core neutral actors/components (tone: "neutral") in similar positions in both BEFORE and AFTER so the comparison is instant.
   - In BEFORE, mark broken/problematic/missing boxes with tone: "bad" (shown in red).
   - In AFTER, mark fixed/new/improved boxes with tone: "good" (shown in green).
   - Node labels: 2–3 plain words max (e.g. "Built-in error pages", "Customer app", "Security rules").
   - Edge labels: 2–3 plain words describing what flows or happens (e.g. "opens page", "sends rules", "only approved styles").

Return ONLY a single valid JSON object (no commentary, no markdown wrapper) with this exact shape:
{
  "oneSentence": "string",
  "bullets": ["string", "string", "string"],
  "before": {
    "nodes": [{ "id": "short_id", "label": "2-4 words", "tone": "bad" | "neutral" }],
    "edges": [{ "from": "short_id", "to": "short_id", "label": "2-4 words" }]
  },
  "after": {
    "nodes": [{ "id": "short_id", "label": "2-4 words", "tone": "good" | "neutral" }],
    "edges": [{ "from": "short_id", "to": "short_id", "label": "2-4 words" }]
  }
}

PR #${pr.number}: ${pr.title}
Branch: ${pr.headRefName} -> ${pr.baseRefName}
Size: +${pr.additions} / -${pr.deletions} across ${(pr.files || []).length} files

PR Description:
${(pr.body || "(no description)").slice(0, 6000)}

Changed files:
${fileSummary || "  (none)"}

Diff:
${diffText || "(empty diff)"}
`;
}

const MAX_CACHED_PRS = 30;

function pruneCache(keepKey) {
  try {
    const entries = fs.readdirSync(CACHE_DIR);
    const prFiles = [];
    for (const f of entries) {
      if (!f.endsWith(".json") || f.endsWith(".status.json")) continue;
      const key = f.slice(0, -5);
      try {
        const st = fs.statSync(path.join(CACHE_DIR, f));
        prFiles.push({ key, mtimeMs: st.mtimeMs });
      } catch {}
    }
    prFiles.sort((a, b) => b.mtimeMs - a.mtimeMs);
    const evict = new Set(prFiles.slice(MAX_CACHED_PRS).map((x) => x.key));
    evict.delete(keepKey);
    if (!evict.size) return;
    for (const f of entries) {
      for (const k of evict) {
        if (f === `${k}.json` || f === `${k}.status.json` || f.startsWith(`${k}-`)) {
          try { fs.unlinkSync(path.join(CACHE_DIR, f)); } catch {}
          break;
        }
      }
    }
  } catch {}
}

function writeAtomic(filePath, obj) {
  const tmp = `${filePath}.tmp-${process.pid}-${Date.now()}`;
  fs.writeFileSync(tmp, JSON.stringify(obj, null, 2));
  fs.renameSync(tmp, filePath);
}

async function main() {
  const { repo, number, model, thinking } = parseArgs(process.argv.slice(2));
  fs.mkdirSync(CACHE_DIR, { recursive: true });

  const slug = repoSlug(repo);
  const statusFile = path.join(CACHE_DIR, `${slug}-${number}.status.json`);
  const startedAt = Date.now();
  const setStatus = (patch) => {
    try {
      writeAtomic(statusFile, { repo, number, pid: process.pid, startedAt, updatedAt: Date.now(), ...patch });
    } catch {}
  };

  setStatus({ state: "running", step: "Reading PR diff from GitHub…" });

  try {
    const [prJson, rawDiff] = await Promise.all([
      runCmdAsync("gh", [
        "pr", "view", String(number),
        "--repo", repo,
        "--json", "number,title,body,url,headRefOid,headRefName,baseRefName,files,additions,deletions",
      ]),
      runCmdAsync("gh", ["pr", "diff", String(number), "--repo", repo]).catch(() => ""),
    ]);
    const pr = JSON.parse(prJson);
    const { diff } = filterAndTrimDiff(rawDiff);

    setStatus({ state: "running", step: `Explaining with ${model.split("/").pop()} (${thinking})…` });

    const prompt = buildPrompt(pr, diff);
    const rawModelOut = runCmd("pi", [
      "-p",
      "--no-session",
      "--no-tools",
      "--no-extensions",
      "--no-mcp",
      "--model", model,
      "--thinking", thinking,
    ], { input: prompt });

    setStatus({ state: "running", step: "Drawing BEFORE / AFTER diagrams…" });

    const parsed = extractJson(rawModelOut);
    const oneSentence = String(parsed.oneSentence || "").trim();
    const bullets = (Array.isArray(parsed.bullets) ? parsed.bullets : [])
      .map((b) => String(b).replace(/^[\s•\-*]+/, "").trim())
      .filter(Boolean)
      .slice(0, 6);

    const beforeGraph = normalizeGraph(parsed.before, "neutral");
    const afterGraph = normalizeGraph(parsed.after, "neutral");

    const stamp = Date.now();

    // Remove old PNGs for this PR so cache directory stays tidy
    const prefix = `${slug}-${number}-`;
    for (const f of fs.readdirSync(CACHE_DIR)) {
      if (f.startsWith(prefix) && f.endsWith(".png")) {
        try { fs.unlinkSync(path.join(CACHE_DIR, f)); } catch {}
      }
    }

    const [beforeImg, afterImg] = await Promise.all([
      beforeGraph ? renderDiagramAsync(beforeGraph, path.join(CACHE_DIR, `${prefix}before-${stamp}.png`)) : null,
      afterGraph ? renderDiagramAsync(afterGraph, path.join(CACHE_DIR, `${prefix}after-${stamp}.png`)) : null,
    ]);

    const record = {
      repo,
      number: pr.number,
      title: pr.title,
      url: pr.url,
      headRefOid: pr.headRefOid,
      updatedAt: Date.now(),
      model,
      thinking,
      oneSentence,
      bullets,
      before: beforeImg,
      after: afterImg,
    };

    const cacheFile = path.join(CACHE_DIR, `${slug}-${number}.json`);
    writeAtomic(cacheFile, record);
    setStatus({ state: "done", step: "Done", cacheUpdatedAt: record.updatedAt });
    pruneCache(`${slug}-${number}`);

    process.stdout.write(JSON.stringify(record));
  } catch (err) {
    const msg = (err?.stderr || err?.message || String(err)).trim();
    setStatus({ state: "error", error: msg });
    throw err;
  }
}

main().catch((err) => {
  process.stderr.write((err?.stderr || err?.message || String(err)) + "\n");
  process.exit(1);
});
