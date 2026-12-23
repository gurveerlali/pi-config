// Review States panel: live GitHub PR board (My Work + Needs My Review)
// with status chips, quick actions, and Dunce ("idiot mode") explainer launcher.

import { View, div, svg } from "gpui-kit";
import { v_flex, h_flex, InputState, Input } from "gpui-base";
import { spaces, run, openOverlay, exec, hc, home, theme, notify, layout, window, checking } from "herdr";

function findNode(node, id) {
  if (node?.id === id) return node;
  for (const child of node?.children ?? []) {
    const found = findNode(child, id);
    if (found) return found;
  }
  return null;
}

function isReviewsVisible() {
  const root = layout();
  if (!root) return true;
  const panel = findNode(root, "panel");
  if (panel?.hidden) return false;
  const body = findNode(root, "panel-body");
  if (body && body.active && body.active !== "reviews") return false;
  return true;
}

const REPO = "{{MAIN_REPO}}";
const POLL_MS = 60_000;
const GH_TIMEOUT_MS = 45_000; // a hung gh must reject, not pin the spinner on

const PR_FIELDS_BASE = `
  ... on PullRequest {
    number
    title
    url
    isDraft
    headRefName
    headRefOid
    mergeStateStatus
    reviewDecision
    author { login }
    reviews(last: 15) {
      nodes {
        author { login }
        state
        submittedAt
      }
    }
    reviewThreads(first: 50) {
      nodes { isResolved }
    }
    commits(last: 1) {
      nodes {
        commit {
          statusCheckRollup {
            state
            contexts(first: 15) {
              nodes {
                __typename
                ... on CheckRun { name status conclusion }
                ... on StatusContext { context state }
              }
            }
          }
        }
      }
    }
  }
`;

// Include recent comments only for My Work (where "Ask Maximus" shows pending `/maximus review` requests).
// Skipping comments on Needs My Review avoids fetching megabytes of CI/Terraform bot plans.
const PR_FIELDS_WITH_COMMENTS = `
  ... on PullRequest {
    number
    title
    url
    isDraft
    headRefName
    headRefOid
    mergeStateStatus
    reviewDecision
    author { login }
    comments(last: 5) {
      nodes {
        author { login }
        body
        createdAt
      }
    }
    reviews(last: 15) {
      nodes {
        author { login }
        state
        submittedAt
      }
    }
    reviewThreads(first: 50) {
      nodes { isResolved }
    }
    commits(last: 1) {
      nodes {
        commit {
          statusCheckRollup {
            state
            contexts(first: 15) {
              nodes {
                __typename
                ... on CheckRun { name status conclusion }
                ... on StatusContext { context state }
              }
            }
          }
        }
      }
    }
  }
`;

function buildQuery(searchStr, includeComments = false) {
  const fields = includeComments ? PR_FIELDS_WITH_COMMENTS : PR_FIELDS_BASE;
  return `query { search(query: "${searchStr}", type: ISSUE, first: 20) { issueCount nodes { ${fields} } } }`;
}

async function querySearch(searchStr, includeComments = false) {
  const q = buildQuery(searchStr, includeComments);
  let lastErr = null;
  for (let attempt = 0; attempt < 2; attempt++) {
    const r = await exec("gh", ["api", "graphql", "-f", `query=${q}`], { timeout: GH_TIMEOUT_MS });
    if (r.code === 0) {
      const parsed = JSON.parse(r.stdout);
      if (parsed.data?.search) return parsed.data.search;
      lastErr = new Error((parsed.errors ?? []).map((e) => e.message).join("; ") || "Empty GraphQL response");
    } else {
      lastErr = new Error((r.stderr || r.stdout || `gh exited ${r.code}`).trim());
    }
  }
  throw lastErr;
}

const MAXIMUS_APP = "maximus-reviewer";
const MAXIMUS_MAX_REVIEWS = 5; // Maximus reviews each PR at most this many times

function parsePR(n) {
  if (!n || !n.number) return null;
  const threads = n.reviewThreads?.nodes ?? [];
  const unresolvedCount = threads.filter((x) => !x.isResolved).length;

  // Maximus reviews come from the maximus-reviewer app and are requested by a PR comment starting a line with
  // `/maximus review`. A request newer than the latest Maximus review (or with no review yet) shows as pending.
  const isMaximus = (login) => (login ?? "").toLowerCase().replace(/\[bot\]$/, "") === MAXIMUS_APP;
  const botReviews = (n.reviews?.nodes ?? []).filter((r) => isMaximus(r?.author?.login));
  const lastReviewAt = botReviews.reduce((m, r) => (r?.submittedAt > m ? r.submittedAt : m), "");
  const botRequested = (n.comments?.nodes ?? []).some(
    (c) => /^\/maximus review(-anyway)?\b/m.test(c?.body ?? "") && !isMaximus(c?.author?.login) && c.createdAt > lastReviewAt
  );
  let bot = null; // "done" | "pending" | null
  if (botRequested) bot = "pending";
  else if (botReviews.length > 0) bot = "done";
  const botReviewCount = botReviews.length;

  const rollup = n.commits?.nodes?.[0]?.commit?.statusCheckRollup;
  const ciRaw = rollup?.state ?? null;
  let ci = "none"; // "pass" | "pending" | "fail" | "none"
  if (ciRaw === "SUCCESS") ci = "pass";
  else if (ciRaw === "PENDING" || ciRaw === "EXPECTED") ci = "pending";
  else if (ciRaw === "FAILURE" || ciRaw === "ERROR") ci = "fail";

  const contexts = rollup?.contexts?.nodes ?? [];
  const deploying = contexts.some((c) => {
    const name = c?.name || c?.context || "";
    if (!/deploy|preview/i.test(name)) return false;
    const st = (c?.status || c?.state || "").toUpperCase();
    return st === "IN_PROGRESS" || st === "QUEUED" || st === "PENDING" || st === "WAITING";
  });

  return {
    number: n.number,
    title: n.title || "",
    url: n.url || `https://github.com/${REPO}/pull/${n.number}`,
    isDraft: Boolean(n.isDraft),
    headRefName: n.headRefName || "",
    headRefOid: n.headRefOid || "",
    mergeStateStatus: n.mergeStateStatus || "",
    reviewDecision: n.reviewDecision || "",
    author: n.author?.login || "",
    unresolvedCount,
    bot,
    botReviewCount,
    ci,
    deploying,
  };
}

function matchesQuery(pr, rawQuery) {
  const q = (rawQuery || "").trim().toLowerCase();
  if (!q) return true;
  const numQ = q.startsWith("#") ? q.slice(1) : q;
  if (String(pr.number).includes(numQ)) return true;
  if ((pr.title || "").toLowerCase().includes(q)) return true;
  if ((pr.headRefName || "").toLowerCase().includes(q)) return true;
  if ((pr.author || "").toLowerCase().includes(q.replace(/^@/, ""))) return true;
  return false;
}

async function queryPRByNumber(repo, number) {
  const [owner, name] = repo.split("/");
  const q = `query { repository(owner: "${owner}", name: "${name}") { pullRequest(number: ${number}) { ${PR_FIELDS_BASE} } } }`;
  const r = await exec("gh", ["api", "graphql", "-f", `query=${q}`], { timeout: GH_TIMEOUT_MS });
  if (r.code !== 0) throw new Error((r.stderr || r.stdout || `gh exited ${r.code}`).trim());
  const parsed = JSON.parse(r.stdout);
  const pr = parsed.data?.repository?.pullRequest;
  return pr ? [parsePR(pr)].filter(Boolean) : [];
}

function parsePRInput(raw) {
  const s = (raw || "").trim();
  if (!s) return null;
  const urlMatch = /github\.com\/([^/\s]+\/[^/\s]+)\/pull\/(\d+)/i.exec(s);
  if (urlMatch) return { repo: urlMatch[1], number: Number(urlMatch[2]) };
  const numMatch = /^#?(\d+)$/.exec(s);
  if (numMatch) return { repo: REPO, number: Number(numMatch[1]) };
  return null;
}

export default class Reviews extends View {
  init(_props, cx) {
    this.myWork = [];
    this.myWorkTotal = 0;
    this.toReview = [];
    this.toReviewTotal = 0;
    this.openMyWork = true;
    this.openMyReady = true;
    this.openMyDrafts = true;
    this.openToReview = true;
    this.loading = false;
    this.error = null;
    this.selected = null;
    this.busy = {}; // `${action}:${number}` -> true
    this.showStartBar = false;
    this.startInput = InputState.new({ placeholder: "PR # or GitHub URL…" });
    this.startInput.on("submit", (_e, cx) => this.submitStartReview(cx));
    this.query = "";
    this.searchFocused = false;
    this.searchingRemote = false;
    this.remoteQuery = "";
    this.remoteResults = null; // null = not searched remotely yet, [] = searched & empty
    this.remoteError = null;
    this.searchInput = InputState.new({ placeholder: "Search PRs (#num, title, author)…" });
    this.searchInput.on("change", (_e, cx) => {
      const next = this.searchInput.value();
      if (next !== this.query) {
        this.query = next;
        if (!next.trim()) {
          this.remoteResults = null;
          this.remoteQuery = "";
          this.remoteError = null;
        }
        cx.notify();
      }
    });
    this.searchInput.on("submit", (_e, cx) => this.searchGitHub(cx));
    this.searchInput.on("focus", (_e, cx) => { this.searchFocused = true; cx.notify(); });
    this.searchInput.on("blur", (_e, cx) => { this.searchFocused = false; cx.notify(); });
    this.handle = cx.focus_handle();
    this.lastFetchedAt = 0;

    if (checking()) return;
    if (isReviewsVisible()) this.refresh(cx);
    cx.timer.every(POLL_MS, (cx) => {
      if (window()?.active === false || !isReviewsVisible()) return;
      this.refresh(cx);
    });
  }

  refresh(cx) {
    if (this.loading) return;
    this.loading = true;
    cx.notify();

    cx.spawn(async (cx) => {
      try {
        const [mw, tr] = await Promise.all([
          querySearch(`repo:${REPO} is:pr is:open author:@me sort:updated-desc`, true),
          querySearch(`repo:${REPO} is:pr is:open review-requested:@me sort:updated-desc`, false),
        ]);
        this.myWork = (mw?.nodes ?? []).map(parsePR).filter(Boolean);
        this.myWorkTotal = mw?.issueCount ?? this.myWork.length;
        this.toReview = (tr?.nodes ?? []).map(parsePR).filter(Boolean);
        this.toReviewTotal = tr?.issueCount ?? this.toReview.length;
        this.error = null;
      } catch (e) {
        this.error = String(e?.message || e);
      } finally {
        // Stamp the attempt, not just the success: a failure waits for the next poll instead of refetching at once.
        this.lastFetchedAt = Date.now();
        this.loading = false;
        cx.notify();
      }
    });
  }

  openUrl(url, cx) {
    if (!url) return;
    cx.spawn(async () => {
      try { await exec("open", [url]); }
      catch (e) { notify({ title: "Could not open URL", body: String(e), level: "error" }); }
    });
  }

  copyLink(pr, cx) {
    cx.spawn(async () => {
      try {
        const r = await exec("sh", ["-c", 'printf "%s" "$1" | pbcopy', "copy", pr.url]);
        if (r.code !== 0) throw new Error(r.stderr || "pbcopy failed");
        notify({ title: `Copied #${pr.number} link`, body: pr.url, timeout: 2200 });
      } catch (e) {
        notify({ title: "Copy failed", body: String(e), level: "error" });
      }
    });
  }

  openDunce(pr) {
    openOverlay({
      mod: "dunce",
      kind: "dialog",
      width: 880,
      height: 760,
      props: {
        repo: REPO,
        number: pr.number,
        title: pr.title,
        url: pr.url,
        headRefOid: pr.headRefOid,
      },
    });
  }

  reaskBot(pr, cx) {
    if (pr.botReviewCount >= MAXIMUS_MAX_REVIEWS) return;
    const key = `bot:${pr.number}`;
    if (this.busy[key]) return;
    this.busy[key] = true;
    cx.notify();

    cx.spawn(async (cx) => {
      try {
        const r = await exec("gh", [
          "pr", "comment", String(pr.number),
          "--repo", REPO,
          "--body", "/maximus review",
        ]);
        if (r.code !== 0) throw new Error((r.stderr || r.stdout || `exit ${r.code}`).trim());
        pr.bot = "pending";
        notify({ title: `Asked Maximus to review #${pr.number}`, body: pr.title, timeout: 3000 });
      } catch (e) {
        notify({ title: `Asking Maximus failed (#${pr.number})`, body: String(e?.message || e), level: "error" });
      } finally {
        delete this.busy[key];
        cx.notify();
      }
    });
  }

  mergeMain(pr, cx) {
    const key = `merge:${pr.number}`;
    if (this.busy[key]) return;
    this.busy[key] = true;
    cx.notify();

    cx.spawn(async (cx) => {
      try {
        const r = await exec("gh", [
          "pr", "update-branch", String(pr.number),
          "--repo", REPO,
        ]);
        if (r.code !== 0) throw new Error((r.stderr || r.stdout || `exit ${r.code}`).trim());
        notify({ title: `Merged main into #${pr.number}`, body: pr.headRefName, timeout: 3500 });
        this.refresh(cx);
      } catch (e) {
        notify({ title: `Merge main failed (#${pr.number})`, body: String(e?.message || e), level: "error" });
      } finally {
        delete this.busy[key];
        cx.notify();
      }
    });
  }

  async findWorktreeForBranch(branch) {
    if (!branch) return null;
    try {
      const repoDir = `${home()}/{{REPO_DIR}}`;
      const r = await exec("git", ["worktree", "list", "--porcelain"], { cwd: repoDir });
      if (r.code !== 0) return null;
      for (const block of r.stdout.split(/\n\n+/)) {
        const lines = block.split("\n");
        const wt = lines.find((l) => l.startsWith("worktree "))?.slice(9);
        const br = lines.find((l) => l.startsWith("branch "))?.slice(7).replace(/^refs\/heads\//, "");
        if (wt && br === branch) return wt;
      }
    } catch {}
    return null;
  }

  triagePR(pr, cx) {
    const key = `triage:${pr.number}`;
    if (this.busy[key]) return;
    this.busy[key] = true;
    cx.notify();

    const task = `Triage the open review comments on PR #${pr.number} (${pr.title}). Use gh_pr_unresolved_comments to inspect unresolved threads, fix valid issues, and draft concise replies.`;

    cx.spawn(async (cx) => {
      try {
        const existing = spaces().find((s) => s.branch === pr.headRefName);
        if (existing) {
          run("space.select", { id: existing.id });
          run("tab.new", {
            space: existing.id,
            name: `triage #${pr.number}`,
            argv: ["pi"],
            task,
          });
          notify({ title: `Started triage tab in ${existing.name}`, body: `PR #${pr.number}`, timeout: 2500 });
        } else {
          const wt = await this.findWorktreeForBranch(pr.headRefName);
          const folder = wt || `${home()}/{{REPO_DIR}}`;
          const res = await exec("herdr-app", [
            "do", "space.new",
            JSON.stringify({
              name: `PR #${pr.number}`,
              folder,
              tab: `triage #${pr.number}`,
              argv: ["pi"],
              task,
            }),
          ]);
          if (res.code !== 0) throw new Error((res.stderr || res.stdout).trim());
          try {
            const created = JSON.parse(res.stdout);
            if (created.terminal) await hc(["label", created.terminal, "herdr.kind=PR"]);
          } catch {}
          notify({ title: `Opened triage space for #${pr.number}`, body: wt ? wt : "Using {{REPO_ROOT}}", timeout: 3000 });
        }
      } catch (e) {
        notify({ title: `Triage failed (#${pr.number})`, body: String(e?.message || e), level: "error" });
      } finally {
        delete this.busy[key];
        cx.notify();
      }
    });
  }

  startReviewForPR(repo, number, title, url, cx) {
    const key = `review:${number}`;
    if (this.busy[key]) return;
    this.busy[key] = true;
    cx.notify();

    const prUrl = url || `https://github.com/${repo}/pull/${number}`;
    const task = `Review PR #${number} on ${repo} (${prUrl})${title ? `: ${title}` : ""}. Use gh_pr_context and gh_pr_diff to inspect the changes, check for bugs, edge cases, and risks, and give me a concise review summary before posting anything.`;

    cx.spawn(async (cx) => {
      try {
        const res = await exec("herdr-app", [
          "do", "space.new",
          JSON.stringify({
            name: `PR #${number}`,
            folder: `${home()}/{{REPO_DIR}}`,
            tab: `review #${number}`,
            argv: ["pi"],
            task,
          }),
        ]);
        if (res.code !== 0) throw new Error((res.stderr || res.stdout).trim());
        try {
          const created = JSON.parse(res.stdout);
          if (created.terminal) await hc(["label", created.terminal, "herdr.kind=REV"]);
        } catch {}
        notify({ title: `Started review for #${number}`, body: title || prUrl, timeout: 3000 });
      } catch (e) {
        notify({ title: `Start review failed (#${number})`, body: String(e?.message || e), level: "error" });
      } finally {
        delete this.busy[key];
        cx.notify();
      }
    });
  }

  clearSearch(cx) {
    this.query = "";
    this.remoteQuery = "";
    this.remoteResults = null;
    this.remoteError = null;
    this.searchingRemote = false;
    this.searchInput.set_value("");
    cx.notify();
  }

  searchGitHub(cx) {
    const raw = (this.query || "").trim();
    if (!raw || this.searchingRemote) return;
    this.searchingRemote = true;
    this.remoteError = null;
    this.remoteQuery = raw;
    cx.notify();

    cx.spawn(async (cx) => {
      try {
        const direct = parsePRInput(raw);
        let results = [];
        if (direct) {
          results = await queryPRByNumber(direct.repo, direct.number);
        } else {
          const safe = raw.replace(/"/g, '\\"');
          const res = await querySearch(`repo:${REPO} is:pr ${safe} sort:updated-desc`);
          results = (res?.nodes ?? []).map(parsePR).filter(Boolean);
        }
        if (this.remoteQuery === raw) {
          this.remoteResults = results;
          this.remoteError = null;
        }
      } catch (e) {
        if (this.remoteQuery === raw) {
          this.remoteError = String(e?.message || e);
          this.remoteResults = [];
        }
      } finally {
        if (this.remoteQuery === raw) {
          this.searchingRemote = false;
          cx.notify();
        }
      }
    });
  }

  toggleStartBar(cx) {
    this.showStartBar = !this.showStartBar;
    if (this.showStartBar) {
      const selReview = this.toReview.find((p) => p.number === this.selected) ?? this.toReview[0];
      if (selReview && !this.startInput.value().trim()) {
        this.startInput.set_value(`#${selReview.number}`);
      }
    }
    cx.notify();
  }

  submitStartReview(cx) {
    const parsed = parsePRInput(this.startInput.value());
    if (!parsed) {
      notify({ title: "Enter a PR number or GitHub PR URL", body: "Example: #5926 or 5926", level: "warning" });
      return;
    }
    const found = [...this.toReview, ...this.myWork].find((p) => p.number === parsed.number);
    this.showStartBar = false;
    this.startInput.set_value("");
    this.startReviewForPR(parsed.repo, parsed.number, found?.title || "", found?.url || "", cx);
    cx.notify();
  }

  selectCard(pr, cx) {
    this.selected = pr.number;
    const match = spaces().find((s) => s.branch && s.branch === pr.headRefName);
    if (match && !match.active) {
      run("space.select", { id: match.id });
    }
    cx.notify();
  }

  statusDotColor(pr, t) {
    if (pr.ci === "fail" || pr.reviewDecision === "CHANGES_REQUESTED") return t.ansi1;
    if (pr.ci === "pending" || pr.deploying) return t.working;
    if (pr.reviewDecision === "APPROVED" && pr.ci === "pass") return t.ansi2;
    return t.dim;
  }

  renderChip(id, text, color, bg, onClick) {
    const el = div()
      .id(id)
      .px(7)
      .py(2)
      .rounded(6)
      .bg(bg)
      .text_size(11.5)
      .text_color(color)
      .flex_none();
    if (onClick) {
      el.cursor_pointer().hover((s) => s.opacity(0.85)).on_mouse_down("left", (_e, cx) => cx.stop_propagation()).on_click(onClick);
    }
    return el.child(text);
  }

  renderActionBtn(id, label, busy, t, onClick) {
    return div()
      .id(id)
      .px(8)
      .py(3)
      .rounded(6)
      .border_1()
      .border_color(t.border)
      .bg(t.background)
      .text_size(11.5)
      .text_color(busy ? t.dim : t.foreground)
      .flex_none()
      .when(!busy, (e) => e.cursor_pointer().hover((s) => s.bg(t.hover)))
      .on_mouse_down("left", (_e, cx) => cx.stop_propagation())
      .on_click((e, cx) => { cx.stop_propagation(); if (!busy) onClick(e, cx); })
      .child(label);
  }

  renderCard(pr, section, activeBranch, t) {
    const isActive = (activeBranch && pr.headRefName === activeBranch) || this.selected === pr.number;
    const chipBg = isActive ? t.background : t.raised;
    const stop = (_e, cx) => cx.stop_propagation();

    // Review state chip
    let reviewLabel = "Needs review";
    let reviewColor = t.foreground;
    if (pr.isDraft) { reviewLabel = "Draft"; reviewColor = t.muted; }
    else if (pr.reviewDecision === "APPROVED") { reviewLabel = "Approved"; reviewColor = t.ansi2; }
    else if (pr.reviewDecision === "CHANGES_REQUESTED") { reviewLabel = "Changes req"; reviewColor = t.ansi1; }

    // CI chip
    let ciLabel = null;
    let ciColor = t.muted;
    if (pr.ci === "pending") { ciLabel = "CI …"; ciColor = t.accent; }
    else if (pr.ci === "pass") { ciLabel = "CI ✓"; ciColor = t.ansi2; }
    else if (pr.ci === "fail") { ciLabel = "CI ✕"; ciColor = t.ansi1; }

    const askingBot = Boolean(this.busy[`bot:${pr.number}`]);
    const capped = pr.botReviewCount >= MAXIMUS_MAX_REVIEWS;
    const merging = Boolean(this.busy[`merge:${pr.number}`]);
    const triaging = Boolean(this.busy[`triage:${pr.number}`]);
    const reviewing = Boolean(this.busy[`review:${pr.number}`]);
    const isBehind = pr.mergeStateStatus === "BEHIND";

    return v_flex()
      .id(`pr-card-${section}-${pr.number}`)
      .w_full()
      .p(11)
      .gap(8)
      .rounded(10)
      .bg(isActive ? t.raised : t.background)
      .border(isActive ? 2 : 1)
      .border_color(isActive ? t.accent : t.border)
      .cursor_pointer()
      .hover((s) => s.border_color(isActive ? t.accent : t.input))
      .on_click((_e, cx) => this.selectCard(pr, cx))
      // Row 1: ↗ #num title + status dot
      .child(
        h_flex()
          .gap(6)
          .items_center()
          .min_w(0)
          .child(
            div()
              .id(`pr-open-${section}-${pr.number}`)
              .size(18)
              .flex_none()
              .flex()
              .items_center()
              .justify_center()
              .rounded(4)
              .text_color(t.muted)
              .hover((s) => s.bg(t.hover).text_color(t.foreground))
              .on_mouse_down("left", stop)
              .on_click((_e, cx) => { cx.stop_propagation(); this.openUrl(pr.url, cx); })
              .child(svg("mods/reviews/external.svg").size(12))
          )
          .child(
            div()
              .flex_none()
              .font_semibold()
              .text_size(13)
              .text_color(t.accent)
              .child(`#${pr.number}`)
          )
          .child(
            div()
              .flex_1()
              .min_w(0)
              .truncate()
              .text_size(13)
              .text_color(t.foreground)
              .child(pr.title)
          )
          .child(
            div()
              .size(8)
              .flex_none()
              .rounded(4)
              .bg(this.statusDotColor(pr, t))
          )
      )
      // Row 2: Status chips
      .child(
        h_flex()
          .gap(5)
          .flex_wrap()
          .items_center()
          .child(this.renderChip(`chip-rev-${section}-${pr.number}`, reviewLabel, reviewColor, chipBg))
          .when(Boolean(ciLabel), (el) =>
            el.child(
              this.renderChip(`chip-ci-${section}-${pr.number}`, ciLabel, ciColor, chipBg, (_e, cx) => {
                cx.stop_propagation();
                this.openUrl(`${pr.url}/checks`, cx);
              })
            )
          )
          .when(pr.unresolvedCount > 0, (el) =>
            el.child(this.renderChip(`chip-open-${section}-${pr.number}`, `${pr.unresolvedCount} open`, t.foreground, chipBg))
          )
          .when(pr.bot === "done", (el) =>
            el.child(this.renderChip(`chip-max-${section}-${pr.number}`, "Maximus ✓", t.ansi2, chipBg))
          )
          .when(pr.bot === "pending", (el) =>
            el.child(this.renderChip(`chip-max-${section}-${pr.number}`, "Maximus …", t.working, chipBg))
          )
          .when((section === "review" || section === "search") && Boolean(pr.author), (el) =>
            el.child(this.renderChip(`chip-author-${section}-${pr.number}`, `@${pr.author}`, t.muted, chipBg))
          )
      )
      // Row 3: Action buttons + Dunce & Link icons
      .child(
        h_flex()
          .gap(6)
          .items_center()
          .child(
            h_flex()
              .flex_1()
              .min_w(0)
              .gap(5)
              .flex_wrap()
              .items_center()
              .when(section === "mine", (el) =>
                el
                  .child(
                    this.renderActionBtn(
                      `act-max-${pr.number}`,
                      askingBot ? "Asking…" : capped ? `Max reviews (${MAXIMUS_MAX_REVIEWS})` : "Ask Maximus",
                      askingBot || capped,
                      t,
                      (_e, cx) => this.reaskBot(pr, cx)
                    )
                  )
                  .child(
                    this.renderActionBtn(
                      `act-triage-${pr.number}`,
                      triaging ? "Opening…" : "Triage",
                      triaging,
                      t,
                      (_e, cx) => this.triagePR(pr, cx)
                    )
                  )
                  .when(isBehind, (e) =>
                    e.child(
                      this.renderActionBtn(
                        `act-merge-${pr.number}`,
                        merging ? "Merging…" : "Merge main",
                        merging,
                        t,
                        (_e, cx) => this.mergeMain(pr, cx)
                      )
                    )
                  )
              )
              .when(section === "review" || section === "search", (el) =>
                el.child(
                  this.renderActionBtn(
                    `act-review-${section}-${pr.number}`,
                    reviewing ? "Starting…" : "Review",
                    reviewing,
                    t,
                    (_e, cx) => this.startReviewForPR(REPO, pr.number, pr.title, pr.url, cx)
                  )
                )
              )
          )
          // Right-aligned Dunce & Copy Link buttons
          .child(
            h_flex()
              .flex_none()
              .gap(2)
              .items_center()
              .child(
                div()
                  .id(`btn-dunce-${section}-${pr.number}`)
                  .size(26)
                  .flex()
                  .items_center()
                  .justify_center()
                  .rounded(6)
                  .text_color(t.accent)
                  .cursor_pointer()
                  .hover((s) => s.bg(t.hover))
                  .on_mouse_down("left", stop)
                  .on_click((_e, cx) => { cx.stop_propagation(); this.openDunce(pr); })
                  .child(svg("mods/reviews/dunce.svg").size(16))
              )
              .child(
                div()
                  .id(`btn-link-${section}-${pr.number}`)
                  .size(26)
                  .flex()
                  .items_center()
                  .justify_center()
                  .rounded(6)
                  .text_color(t.accent)
                  .cursor_pointer()
                  .hover((s) => s.bg(t.hover))
                  .on_mouse_down("left", stop)
                  .on_click((_e, cx) => { cx.stop_propagation(); this.copyLink(pr, cx); })
                  .child(svg("mods/reviews/link.svg").size(15))
              )
          )
      )
      // Optional Row 4: Deploying status chip
      .when(pr.deploying, (el) =>
        el.child(
          h_flex().child(
            this.renderChip(`chip-deploy-${section}-${pr.number}`, "Deploying…", t.accent, chipBg)
          )
        )
      );
  }

  renderSubGroup(id, title, count, open, onToggle, items, sectionKey, activeBranch, t) {
    if (count === 0) return null;
    return v_flex()
      .gap(7)
      .child(
        h_flex()
          .id(`sub-${id}`)
          .px(6)
          .py(2)
          .gap(6)
          .items_center()
          .cursor_pointer()
          .rounded(6)
          .hover((s) => s.bg(t.hover))
          .on_click(onToggle)
          .child(
            svg(open ? "mods/reviews/chevron-down.svg" : "mods/reviews/chevron-right.svg")
              .size(11)
              .flex_none()
              .text_color(t.dim)
          )
          .child(div().flex_1().text_size(11.5).font_medium().text_color(t.muted).child(title))
          .child(
            div()
              .px(6)
              .py(1)
              .rounded(8)
              .bg(t.raised)
              .text_size(11)
              .text_color(t.dim)
              .child(String(count))
          )
      )
      .when(open, (el) =>
        el.child(v_flex().gap(8).children(items.map((pr) => this.renderCard(pr, sectionKey, activeBranch, t))))
      );
  }

  renderMyWorkSection(activeBranch, t) {
    const filtering = Boolean(this.query.trim());
    const list = filtering ? this.myWork.filter((pr) => matchesQuery(pr, this.query)) : this.myWork;
    const ready = list.filter((pr) => !pr.isDraft);
    const drafts = list.filter((pr) => pr.isDraft);
    const badge = filtering ? `${list.length}/${this.myWorkTotal}` : String(this.myWorkTotal);

    return v_flex()
      .gap(8)
      .child(
        h_flex()
          .id("sec-my-work")
          .px(4)
          .py(2)
          .gap(6)
          .items_center()
          .cursor_pointer()
          .rounded(6)
          .hover((s) => s.bg(t.hover))
          .on_click((_e, cx) => { this.openMyWork = !this.openMyWork; cx.notify(); })
          .child(
            svg(this.openMyWork ? "mods/reviews/chevron-down.svg" : "mods/reviews/chevron-right.svg")
              .size(13)
              .flex_none()
              .text_color(t.muted)
          )
          .child(div().flex_1().text_size(13).font_medium().text_color(t.foreground).child("My Work"))
          .child(
            div()
              .px(7)
              .py(1)
              .rounded(10)
              .bg(t.raised)
              .text_size(11.5)
              .text_color(t.muted)
              .child(badge)
          )
      )
      .when(this.openMyWork, (el) => {
        if (list.length === 0) {
          return el.child(div().px(8).py(6).text_size(12).text_color(t.dim).child(this.loading ? "Loading…" : filtering ? "No matching PRs" : "No open pull requests"));
        }
        return el.child(
          v_flex()
            .gap(10)
            .when(ready.length > 0, (e) =>
              e.child(
                this.renderSubGroup(
                  "my-ready",
                  "Open",
                  ready.length,
                  this.openMyReady,
                  (_e, cx) => { this.openMyReady = !this.openMyReady; cx.notify(); },
                  ready,
                  "mine",
                  activeBranch,
                  t
                )
              )
            )
            .when(drafts.length > 0, (e) =>
              e.child(
                this.renderSubGroup(
                  "my-drafts",
                  "Draft",
                  drafts.length,
                  this.openMyDrafts,
                  (_e, cx) => { this.openMyDrafts = !this.openMyDrafts; cx.notify(); },
                  drafts,
                  "mine",
                  activeBranch,
                  t
                )
              )
            )
        );
      });
  }

  renderSection(id, title, count, open, onToggle, items, sectionKey, activeBranch, t) {
    return v_flex()
      .gap(8)
      .child(
        h_flex()
          .id(`sec-${id}`)
          .px(4)
          .py(2)
          .gap(6)
          .items_center()
          .cursor_pointer()
          .rounded(6)
          .hover((s) => s.bg(t.hover))
          .on_click(onToggle)
          .child(
            svg(open ? "mods/reviews/chevron-down.svg" : "mods/reviews/chevron-right.svg")
              .size(13)
              .flex_none()
              .text_color(t.muted)
          )
          .child(div().flex_1().text_size(13).font_medium().text_color(t.foreground).child(title))
          .child(
            div()
              .px(7)
              .py(1)
              .rounded(10)
              .bg(t.raised)
              .text_size(11.5)
              .text_color(t.muted)
              .child(String(count))
          )
      )
      .when(open, (el) =>
        el.child(
          items.length > 0
            ? v_flex().gap(8).children(items.map((pr) => this.renderCard(pr, sectionKey, activeBranch, t)))
            : div().px(8).py(6).text_size(12).text_color(t.dim).child(this.loading ? "Loading…" : "No open pull requests")
        )
      );
  }

  render(cx) {
    const t = theme();
    const stop = (_e, cx) => cx.stop_propagation();
    const activeBranch = spaces().find((s) => s.active)?.branch ?? null;

    return v_flex()
      .id("reviews")
      .size_full()
      .min_h(0)
      .rounded(10)
      .overflow_hidden()
      .bg(t.background)
      .border_1()
      .border_color(t.border)
      .text_color(t.foreground)
      .text_size(13)
      .track_focus(this.handle)
      .on_key_down((e, cx) => {
        if (e.key === "escape") {
          if (this.showStartBar) {
            this.showStartBar = false;
            this.handle.focus();
            cx.stop_propagation();
            cx.notify();
          } else if (this.query || this.searchFocused) {
            this.clearSearch(cx);
            this.searchFocused = false;
            this.handle.focus();
            cx.stop_propagation();
          }
        }
      })
      // Panel Header
      .child(
        h_flex()
          .h(44)
          .flex_none()
          .px(12)
          .gap(8)
          .items_center()
          .border_b(1)
          .border_color(t.border)
          .child(svg("mods/reviews/pr.svg").size(16).flex_none().text_color(t.accent))
          .child(div().flex_1().min_w(0).truncate().text_size(14).font_medium().child("Review States"))
          .child(
            div()
              .id("btn-start-review")
              .h(28)
              .px(11)
              .flex()
              .flex_none()
              .items_center()
              .rounded(7)
              .bg(t.solid)
              .text_color(t.solid_foreground)
              .text_size(12)
              .font_medium()
              .cursor_pointer()
              .hover((s) => s.opacity(0.9))
              .on_mouse_down("left", stop)
              .on_click((_e, cx) => this.toggleStartBar(cx))
              .child("Start Review")
          )
          .child(
            div()
              .id("btn-reviews-refresh")
              .size(26)
              .flex()
              .flex_none()
              .items_center()
              .justify_center()
              .rounded(6)
              .text_color(this.loading ? t.accent : t.muted)
              .cursor_pointer()
              .hover((s) => s.bg(t.hover).text_color(t.foreground))
              .on_mouse_down("left", stop)
              .on_click((_e, cx) => this.refresh(cx))
              .child(
                this.loading
                  ? svg("mods/workspace-chrome/spinner.svg").size(13).text_color(t.accent).spin(900)
                  : svg("mods/reviews/refresh.svg").size(13)
              )
          )
          .child(
            div()
              .id("btn-reviews-close")
              .size(26)
              .flex()
              .flex_none()
              .items_center()
              .justify_center()
              .rounded(6)
              .text_color(t.muted)
              .cursor_pointer()
              .hover((s) => s.bg(t.hover).text_color(t.foreground))
              .on_mouse_down("left", stop)
              .on_click(() => run("layout.hide", { id: "panel" }))
              .child(svg("mods/pane/close.svg").size(13))
          )
      )
      // Search bar (live local filter + Enter to search all repo PRs on GitHub)
      .child(
        h_flex()
          .flex_none()
          .px(10)
          .py(7)
          .gap(6)
          .items_center()
          .border_b(1)
          .border_color(t.border)
          .child(
            h_flex()
              .id("reviews-search-box")
              .flex_1()
              .min_w(0)
              .h(28)
              .px(8)
              .gap(6)
              .items_center()
              .rounded(7)
              .bg(t.raised)
              .border_1()
              .border_color(this.searchFocused ? t.accent : t.border)
              .cursor_text()
              .on_mouse_down("left", stop)
              .child(
                this.searchingRemote
                  ? svg("mods/workspace-chrome/spinner.svg").size(12).flex_none().text_color(t.accent).spin(900)
                  : svg("mods/reviews/search.svg").size(12).flex_none().text_color(t.muted)
              )
              .child(Input.new(this.searchInput).flex_1().min_w(0).h_full().text_size(12).text_color(t.foreground))
              .when(Boolean(this.query), (el) =>
                el.child(
                  div()
                    .id("reviews-search-clear")
                    .size(18)
                    .flex()
                    .flex_none()
                    .items_center()
                    .justify_center()
                    .rounded(4)
                    .text_color(t.muted)
                    .cursor_pointer()
                    .hover((s) => s.bg(t.hover).text_color(t.foreground))
                    .on_mouse_down("left", stop)
                    .on_click((_e, cx) => { cx.stop_propagation(); this.clearSearch(cx); })
                    .child(svg("mods/pane/close.svg").size(11))
                )
              )
          )
      )
      // Optional inline Start Review input bar
      .when(this.showStartBar, (el) =>
        el.child(
          h_flex()
            .flex_none()
            .px(10)
            .py(8)
            .gap(6)
            .items_center()
            .bg(t.raised)
            .border_b(1)
            .border_color(t.border)
            .child(
              div()
                .id("start-review-input")
                .flex_1()
                .min_w(0)
                .h(28)
                .px(8)
                .flex()
                .items_center()
                .rounded(6)
                .bg(t.background)
                .border_1()
                .border_color(t.accent)
                .cursor_text()
                .on_mouse_down("left", stop)
                .child(Input.new(this.startInput).h_full().text_size(12).text_color(t.foreground))
            )
            .child(
              div()
                .id("start-review-go")
                .h(28)
                .px(10)
                .flex()
                .flex_none()
                .items_center()
                .rounded(6)
                .bg(t.solid)
                .text_color(t.solid_foreground)
                .text_size(12)
                .font_medium()
                .cursor_pointer()
                .on_mouse_down("left", stop)
                .on_click((_e, cx) => this.submitStartReview(cx))
                .child("Go")
            )
        )
      )
      // Error banner
      .when(Boolean(this.error), (el) =>
        el.child(
          div()
            .px(12)
            .py(8)
            .bg(t.raised)
            .border_b(1)
            .border_color(t.border)
            .text_size(11.5)
            .text_color(t.ansi1)
            .child(this.error)
        )
      )
      // Scrollable PR sections
      .child((() => {
        const filtering = Boolean(this.query.trim());
        const filteredToReview = filtering ? this.toReview.filter((pr) => matchesQuery(pr, this.query)) : this.toReview;
        const toReviewBadge = filtering ? `${filteredToReview.length}/${this.toReviewTotal}` : String(this.toReviewTotal);

        return v_flex()
          .id("reviews-scroll")
          .flex_1()
          .min_h(0)
          .overflow_y_scrollbar()
          .p(10)
          .gap(14)
          // Prompt to search all of GitHub when typing a query not yet searched remotely
          .when(filtering && this.remoteQuery !== this.query.trim() && !this.searchingRemote, (el) =>
            el.child(
              h_flex()
                .id("btn-search-github")
                .px(10)
                .py(7)
                .gap(6)
                .items_center()
                .rounded(8)
                .bg(t.raised)
                .border_1()
                .border_color(t.border)
                .cursor_pointer()
                .hover((s) => s.border_color(t.accent).bg(t.hover))
                .on_click((_e, cx) => this.searchGitHub(cx))
                .child(svg("mods/reviews/search.svg").size(12).flex_none().text_color(t.accent))
                .child(
                  div()
                    .flex_1()
                    .min_w(0)
                    .truncate()
                    .text_size(12)
                    .text_color(t.foreground)
                    .child(`Search all PRs on GitHub for "${this.query.trim()}"`)
                )
                .child(div().flex_none().text_size(11).text_color(t.dim).child("↵"))
            )
          )
          // GitHub Search Results section (after pressing Enter or clicking search)
          .when(this.remoteResults !== null || this.searchingRemote, (el) =>
            el.child(
              v_flex()
                .gap(8)
                .child(
                  h_flex()
                    .px(4)
                    .py(2)
                    .gap(6)
                    .items_center()
                    .child(div().flex_1().text_size(13).font_medium().text_color(t.accent).child(`GitHub: "${this.remoteQuery}"`))
                    .child(
                      div()
                        .px(7)
                        .py(1)
                        .rounded(10)
                        .bg(t.raised)
                        .text_size(11.5)
                        .text_color(t.muted)
                        .child(this.searchingRemote ? "…" : String((this.remoteResults ?? []).length))
                    )
                )
                .when(Boolean(this.remoteError), (e) =>
                  e.child(div().px(8).py(4).text_size(11.5).text_color(t.ansi1).child(this.remoteError))
                )
                .when(this.searchingRemote, (e) =>
                  e.child(div().px(8).py(6).text_size(12).text_color(t.dim).child("Searching GitHub…"))
                )
                .when(!this.searchingRemote && (this.remoteResults ?? []).length === 0 && !this.remoteError, (e) =>
                  e.child(div().px(8).py(6).text_size(12).text_color(t.dim).child("No matching PRs found on GitHub"))
                )
                .when(!this.searchingRemote && (this.remoteResults ?? []).length > 0, (e) =>
                  e.child(
                    v_flex()
                      .gap(8)
                      .children(this.remoteResults.map((pr) => this.renderCard(pr, "search", activeBranch, t)))
                  )
                )
            )
          )
          .child(this.renderMyWorkSection(activeBranch, t))
          .child(
            this.renderSection(
              "to-review",
              "Needs My Review",
              toReviewBadge,
              this.openToReview,
              (_e, cx) => { this.openToReview = !this.openToReview; cx.notify(); },
              filteredToReview,
              "review",
              activeBranch,
              t
            )
          );
      })());
  }
}
