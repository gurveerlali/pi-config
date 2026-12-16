// Dunce ("idiot mode") overlay: plain-language PR explanation with BEFORE/AFTER diagrams.
// Props: { repo, number, title?, url?, headRefOid?, overlay }

import { View, div, svg, image } from "gpui-kit";
import { v_flex, h_flex } from "gpui-base";
import { props, closeOverlay, exec, readTextFile, appHome, theme, notify, shared, setShared, settings, checking } from "herdr";

const DEFAULT_REPO = "{{MAIN_REPO}}";
const MODEL = "google-vertex/gemini-4-neon";
const THINKING = "medium";

const repoSlug = (repo) => repo.replace(/[^A-Za-z0-9._-]+/g, "_");

function relativeAge(ms) {
  if (!ms) return "";
  const sec = Math.max(0, Math.floor((Date.now() - ms) / 1000));
  if (sec < 45) return "just now";
  const min = Math.floor(sec / 60);
  if (min < 60) return `${min}m ago`;
  const hr = Math.floor(min / 60);
  if (hr < 24) return `${hr}h ago`;
  return `${Math.floor(hr / 24)}d ago`;
}

export default class Dunce extends View {
  init(initialProps, cx) {
    const raw = initialProps ?? props() ?? {};
    const fallback = (!raw.number ? shared("dunce.last") : null) ?? {};
    const p = raw.number ? raw : fallback;
    this.repo = p.repo || DEFAULT_REPO;
    this.number = Number(p.number) || 0;
    this.title = p.title || (this.number ? `PR #${this.number}` : "PR Explainer");
    this.url = p.url || (this.number ? `https://github.com/${this.repo}/pull/${this.number}` : null);
    this.headRefOid = p.headRefOid || null;
    this.data = null;
    this.loading = false;
    this.step = "";
    this.runStartedAt = 0;
    this.polling = false;
    this.error = null;
    this.size = { width: 760, height: 700 };

    if (checking()) return;
    if (this.number > 0) {
      setShared("dunce.last", {
        repo: this.repo,
        number: this.number,
        title: this.title,
        url: this.url,
        headRefOid: this.headRefOid,
      });
      this.loadInitial(cx);
    } else {
      this.loadLatestCached(cx);
    }
    // Poll status file while background job is running (zero process spawns).
    cx.timer.every(700, (cx) => {
      if (this.loading && !this.polling) this.pollStatus(cx);
    });
    // Tick relative timestamp gently every 30s without unnecessary churn.
    cx.timer.every(30000, (cx) => {
      if (this.data) cx.notify();
    });
  }

  loadLatestCached(cx) {
    cx.spawn(async (cx) => {
      try {
        const dir = `${appHome()}/data/dunce-cache`;
        const r = await exec("sh", ["-c", 'ls -t "$1"/*.json 2>/dev/null | head -n 1', "latest", dir]);
        const file = (r.stdout || "").trim();
        if (!file) return;
        const raw = await readTextFile(file);
        if (!raw) return;
        const cached = JSON.parse(raw);
        if (cached?.number) {
          this.repo = cached.repo || DEFAULT_REPO;
          this.number = Number(cached.number);
          this.title = cached.title || `PR #${this.number}`;
          this.url = cached.url || `https://github.com/${this.repo}/pull/${this.number}`;
          this.headRefOid = cached.headRefOid || null;
          this.data = cached;
          cx.notify();
        }
      } catch {}
    });
  }

  cachePath() {
    return `${appHome()}/data/dunce-cache/${repoSlug(this.repo)}-${this.number}.json`;
  }

  statusPath() {
    return `${appHome()}/data/dunce-cache/${repoSlug(this.repo)}-${this.number}.status.json`;
  }

  loadInitial(cx) {
    cx.spawn(async (cx) => {
      let cached = null;
      try {
        const raw = await readTextFile(this.cachePath());
        if (raw) cached = JSON.parse(raw);
      } catch {
        cached = null;
      }
      if (cached && cached.oneSentence) {
        this.data = cached;
        if (cached.title) this.title = cached.title;
        if (cached.url) this.url = cached.url;
        cx.notify();
      }

      // Check if a background generation is already in flight for this PR.
      try {
        const sRaw = await readTextFile(this.statusPath());
        if (sRaw) {
          const st = JSON.parse(sRaw);
          if (st?.state === "running" && Date.now() - (st.startedAt || 0) < 180_000) {
            this.loading = true;
            this.runStartedAt = st.startedAt || Date.now();
            this.step = st.step || "Generating explanation…";
            cx.notify();
            return;
          }
        }
      } catch {}

      if (!cached || !cached.oneSentence) {
        this.generate(cx);
      }
    });
  }

  pollStatus(cx) {
    if (!this.loading || !this.number) return;
    this.polling = true;
    cx.spawn(async (cx) => {
      try {
        const sRaw = await readTextFile(this.statusPath());
        if (sRaw) {
          const st = JSON.parse(sRaw);
          // Ignore stale status from an older run before we kicked off
          if ((st.startedAt || 0) >= this.runStartedAt - 2000) {
            if (st.state === "running") {
              if (st.step && st.step !== this.step) {
                this.step = st.step;
                cx.notify();
              }
              if (Date.now() - (st.startedAt || this.runStartedAt) > 180_000) {
                this.loading = false;
                this.error = "Timed out after 3 minutes while generating explanation.";
                cx.notify();
              }
              return;
            }
            if (st.state === "done") {
              const raw = await readTextFile(this.cachePath());
              if (raw) {
                const parsed = JSON.parse(raw);
                this.data = parsed;
                if (parsed.title) this.title = parsed.title;
                if (parsed.url) this.url = parsed.url;
              }
              this.error = null;
              this.loading = false;
              this.step = "";
              cx.notify();
              return;
            }
            if (st.state === "error") {
              this.error = st.error || "Failed to generate explanation.";
              this.loading = false;
              this.step = "";
              cx.notify();
              return;
            }
          }
        }
        if (Date.now() - this.runStartedAt > 180_000) {
          this.loading = false;
          this.error = "Timed out waiting for background explainer.";
          cx.notify();
        }
      } catch {
        // Transient read while status file is being written; try next tick.
      } finally {
        this.polling = false;
      }
    });
  }

  generate(cx) {
    if (this.loading || !this.number) return;
    this.loading = true;
    this.error = null;
    this.runStartedAt = Date.now();
    this.step = "Reading PR diff from GitHub…";
    cx.notify();

    const script = `${appHome()}/mods/dunce/explain-pr.mjs`;
    // Detach into background so herdr.exec's 30s limit never kills model generation.
    const launch = 'nohup node "$1" "$2" "$3" --model "$4" --thinking "$5" >/dev/null 2>&1 </dev/null & echo $!';
    cx.spawn(async (cx) => {
      try {
        const r = await exec("sh", [
          "-c",
          launch,
          "dunce-bg",
          script,
          this.repo,
          String(this.number),
          MODEL,
          THINKING,
        ]);
        if (r.code !== 0) {
          throw new Error((r.stderr || r.stdout || `exit ${r.code}`).trim());
        }
      } catch (e) {
        this.error = String(e?.message || e);
        this.loading = false;
        this.step = "";
        cx.notify();
      }
    });
  }

  openInBrowser(cx) {
    if (!this.url) return;
    cx.spawn(async () => {
      try {
        await exec("open", [this.url]);
      } catch (e) {
        notify({ title: "Could not open PR", body: String(e), level: "error" });
      }
    });
  }

  copyOneSentence(cx) {
    const text = this.data?.oneSentence;
    if (!text) return;
    cx.spawn(async () => {
      try {
        const r = await exec("sh", ["-c", 'printf "%s" "$1" | pbcopy', "copy", text]);
        if (r.code !== 0) throw new Error(r.stderr || "pbcopy failed");
        notify({ title: "Copied summary", body: text, timeout: 2200 });
      } catch (e) {
        notify({ title: "Copy failed", body: String(e), level: "error" });
      }
    });
  }

  renderDiagramCard(label, diagram, t) {
    if (!diagram?.path) return null;
    const zoom = Number(settings()?.zoom) || 1;
    const rawW = this.size?.width ?? 880;
    const logicalW = Math.min(rawW, rawW / zoom, 880);
    const availW = Math.max(280, logicalW - 96);
    const natW = Math.max(1, diagram.width || 760);
    const natH = Math.max(1, diagram.height || 180);
    const scale = Math.min(1, availW / natW);
    const drawW = Math.round(natW * scale);
    const drawH = Math.round(natH * scale);

    return v_flex().gap(8).w_full().min_w(0)
      .child(div().text_size(11.5).font_medium().text_color(t.muted).child(label))
      .child(
        div()
          .w_full()
          .min_w(0)
          .overflow_hidden()
          .rounded(10)
          .bg("#ffffff")
          .border_1()
          .border_color(t.border)
          .px(12)
          .py(14)
          .flex()
          .items_center()
          .justify_center()
          .child(image(diagram.path).w(drawW).h(drawH).flex_none())
      );
  }

  render(cx) {
    const t = theme();
    const overlayId = props()?.overlay;
    const stop = (_e, cx) => cx.stop_propagation();
    const stale = Boolean(this.data?.headRefOid && this.headRefOid && this.data.headRefOid !== this.headRefOid);

    const metaParts = [];
    if (this.data) {
      metaParts.push("From the PR on GitHub");
      if (this.data.updatedAt) metaParts.push(`updated ${relativeAge(this.data.updatedAt)}`);
    } else if (this.loading) {
      metaParts.push("Reading PR from GitHub…");
    }

    return v_flex()
      .id("dunce-root")
      .size_full()
      .min_h(0)
      .bg(t.background)
      .text_color(t.foreground)
      .text_size(13.5)
      .on_size_change((size, cx) => {
        if (Math.abs((size?.width ?? 0) - (this.size?.width ?? 0)) > 4) {
          this.size = size;
          cx.notify();
        }
      })
      // Header bar
      .child(
        h_flex()
          .h(46)
          .flex_none()
          .px(16)
          .gap(8)
          .items_center()
          .border_b(1)
          .border_color(t.border)
          .child(svg("mods/dunce/dunce.svg").size(17).flex_none().text_color(t.accent))
          .child(
            div()
              .id("dunce-pr-num")
              .flex_none()
              .font_semibold()
              .text_color(t.accent)
              .cursor_pointer()
              .hover((s) => s.underline())
              .on_mouse_down("left", stop)
              .on_click((_e, cx) => this.openInBrowser(cx))
              .child(this.number ? `#${this.number}` : "Dunce")
          )
          .child(
            div()
              .flex_1()
              .min_w(0)
              .truncate()
              .text_color(t.foreground)
              .child(this.title)
          )
          .child(
            div()
              .id("dunce-refresh")
              .size(28)
              .flex_none()
              .flex()
              .items_center()
              .justify_center()
              .rounded(6)
              .text_color(this.loading ? t.accent : t.muted)
              .cursor_pointer()
              .hover((s) => s.bg(t.hover).text_color(t.foreground))
              .on_mouse_down("left", stop)
              .on_click((_e, cx) => this.generate(cx))
              .child(
                this.loading
                  ? svg("mods/workspace-chrome/spinner.svg").size(14).text_color(t.accent).spin(900)
                  : svg("mods/dunce/refresh.svg").size(14)
              )
          )
          .child(
            div()
              .id("dunce-close")
              .size(28)
              .flex_none()
              .flex()
              .items_center()
              .justify_center()
              .rounded(6)
              .text_color(t.muted)
              .cursor_pointer()
              .hover((s) => s.bg(t.hover).text_color(t.foreground))
              .on_mouse_down("left", stop)
              .on_click(() => { if (overlayId) closeOverlay(overlayId); })
              .child(svg("mods/pane/close.svg").size(14))
          )
      )
      // Body
      .child(
        v_flex()
          .id("dunce-body")
          .flex_1()
          .min_h(0)
          .overflow_y_scrollbar()
          .px(22)
          .py(18)
          .gap(18)
          // Meta line
          .when(metaParts.length > 0 || stale || (this.loading && Boolean(this.data)), (el) =>
            el.child(
              h_flex()
                .gap(8)
                .items_center()
                .text_size(12)
                .text_color(t.muted)
                .child(metaParts.join(" · "))
                .when(stale && !this.loading, (e) =>
                  e.child(
                    div()
                      .id("dunce-stale")
                      .px(6)
                      .py(1)
                      .rounded(4)
                      .bg(t.raised)
                      .text_color(t.accent)
                      .text_size(11)
                      .cursor_pointer()
                      .hover((s) => s.bg(t.hover))
                      .on_click((_e, cx) => this.generate(cx))
                      .child("New commits · refresh")
                  )
                )
                .when(this.loading && Boolean(this.data), (e) =>
                  e.child(div().text_color(t.accent).text_size(11.5).child(this.step || "Refreshing…"))
                )
            )
          )
          // Error banner
          .when(Boolean(this.error), (el) =>
            el.child(
              v_flex()
                .p(14)
                .gap(10)
                .rounded(8)
                .bg(t.raised)
                .border_1()
                .border_color(t.ansi1)
                .child(div().font_semibold().text_color(t.ansi1).child("Could not generate explanation"))
                .child(div().text_size(12).text_color(t.muted).child(this.error))
                .child(
                  h_flex().child(
                    div()
                      .id("dunce-retry")
                      .px(12)
                      .py(6)
                      .rounded(6)
                      .bg(t.solid)
                      .text_color(t.solid_foreground)
                      .text_size(12)
                      .cursor_pointer()
                      .on_click((_e, cx) => this.generate(cx))
                      .child("Try again")
                  )
                )
            )
          )
          // Initial loading state (no cached data yet)
          .when(!this.data && this.loading, (el) =>
            el.child(
              v_flex()
                .py(56)
                .gap(12)
                .items_center()
                .justify_center()
                .child(svg("mods/workspace-chrome/spinner.svg").size(22).text_color(t.accent).spin(900))
                .child(div().text_size(14.5).font_medium().text_color(t.foreground).child(`Explaining PR #${this.number} in plain English…`))
                .child(div().text_size(12).text_color(t.muted).child(this.step || "Reading PR diff & drawing BEFORE / AFTER diagrams"))
            )
          )
          // Empty state (opened without PR number)
          .when(!this.number, (el) =>
            el.child(div().py(40).text_color(t.muted).child("Open this view from a PR card's dunce button."))
          )
          // Generated / cached content
          .when(Boolean(this.data), (el) =>
            el
              .child(
                v_flex()
                  .gap(8)
                  .child(
                    h_flex()
                      .gap(6)
                      .items_center()
                      .child(div().text_size(17).font_medium().text_color(t.foreground).child("In one sentence"))
                      .when(Boolean(this.data.oneSentence), (r) =>
                        r.child(
                          div()
                            .id("dunce-copy-sentence")
                            .size(24)
                            .flex_none()
                            .flex()
                            .items_center()
                            .justify_center()
                            .rounded(6)
                            .text_color(t.muted)
                            .cursor_pointer()
                            .hover((s) => s.bg(t.hover).text_color(t.foreground))
                            .on_mouse_down("left", stop)
                            .on_click((_e, cx) => this.copyOneSentence(cx))
                            .child(svg("mods/dunce/copy.svg").size(14))
                        )
                      )
                  )
                  .child(div().text_size(14).text_color(t.foreground).child(this.data.oneSentence || ""))
              )
              .when((this.data.bullets ?? []).length > 0, (e) =>
                e.child(
                  v_flex()
                    .gap(8)
                    .child(div().text_size(17).font_medium().text_color(t.foreground).child("What changed"))
                    .child(
                      v_flex()
                        .gap(6)
                        .pl(4)
                        .children(
                          this.data.bullets.map((b) =>
                            h_flex()
                              .gap(8)
                              .items_start()
                              .text_size(13.8)
                              .text_color(t.foreground)
                              .child(div().flex_none().text_color(t.muted).child("•"))
                              .child(div().flex_1().min_w(0).child(b))
                          )
                        )
                    )
                )
              )
              .when(Boolean(this.data.before), (e) => e.child(this.renderDiagramCard("BEFORE", this.data.before, t)))
              .when(Boolean(this.data.after), (e) => e.child(this.renderDiagramCard("AFTER", this.data.after, t)))
          )
      );
  }
}
