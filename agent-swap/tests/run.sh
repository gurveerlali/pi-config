#!/usr/bin/env bash
# tests/run.sh: self-contained checks for agent, agent-sync and agent-delegate.
# Uses a temp HOME, temp config dir and stub claude/pi/agy binaries; touches nothing real.
set -uo pipefail
exec </dev/null   # never read the caller's stdin (agent-delegate reads piped stdin as context)

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
export HOME="$T/home"; mkdir -p "$HOME"
export AGENT_SWAP_CONFIG_DIR="$T/conf"; mkdir -p "$AGENT_SWAP_CONFIG_DIR"
cp "$REPO/config/config.json" "$AGENT_SWAP_CONFIG_DIR/"
mkdir -p "$T/stubs"
for h in claude pi agy; do printf '#!/bin/sh\necho "STUB %s $*"\n' "$h" > "$T/stubs/$h"; chmod +x "$T/stubs/$h"; done
export PATH="$REPO/bin:$T/stubs:$PATH"
unset AGENT_HARNESS AGENT_HARNESS_ACTIVE AGENT_DELEGATE_DEPTH
git config --global user.email t@example.com >/dev/null 2>&1; git config --global user.name t >/dev/null 2>&1

pass=0; fail=0
check() { # check <name> <expected-substring> <actual>
  if [[ "$3" == *"$2"* ]]; then pass=$((pass+1)); else fail=$((fail+1)); printf 'FAIL %s\n  expected: %s\n  actual:   %s\n' "$1" "$2" "$3"; fi
}
# run with a pseudo-TTY on stdin/stdout (interactive path)
tty_run() {
  if script -q /dev/null true </dev/null >/dev/null 2>&1; then
    script -q /dev/null "$@" </dev/null | tr -d '\r\004' | sed 's/^\^D//'
  else
    script -qec "$(printf '%q ' "$@")" /dev/null </dev/null | tr -d '\r'
  fi
}
export AGENT_SWAP_DRY_RUN=1

G="$T/repo"; mkdir -p "$G/sub"; cd "$G" && git init -q
# --- selection order
DEF="$(jq -r .default "$AGENT_SWAP_CONFIG_DIR/config.json")"
check "default"          "harness=$DEF why=global default" "$(tty_run agent hello)"
check "task route"       "exec: claude --permission-mode plan" "$(tty_run agent review)"
check "task + flag"      "exec: pi --thinking low q"        "$(tty_run agent quick --pi q)"
echo pi > .harness
check ".harness > task"  "harness=pi why=file"              "$(tty_run agent review x)"
check ".harness walk-up" "harness=pi why=file"              "$(cd sub && tty_run agent x)"
check "env > file"       "harness=agy why=env"              "$(AGENT_HARNESS=agy tty_run agent x)"
check "flag > env"       "harness=claude why=flag"          "$(AGENT_HARNESS=agy tty_run agent --claude x)"
check "--harness=X"      "exec: agy -c"                     "$(tty_run agent --harness=agy -c)"
rm .harness
# --- agent use
check "use -> pin"       "pinned"                           "$(agent use claude)"
check "pin selects"      "harness=claude why=pin"           "$(tty_run agent x)"
echo .harness > .gitignore; agent use --clear >/dev/null
check "use -> .harness"  "wrote"                            "$(agent use agy)"
check "file content"     "agy"                              "$(cat .harness)"
rm .harness
# --- local overlay
echo '{"default":"agy"}' > "$AGENT_SWAP_CONFIG_DIR/config.local.json"
check "local overlay"    "harness=agy why=global default"   "$(tty_run agent x)"
rm "$AGENT_SWAP_CONFIG_DIR/config.local.json"
# --- headless
check "pipe adds -p"     "exec: claude -p summarise"        "$(echo hi | agent --claude summarise)"
check "explicit -p"      "exec: pi -p x"                    "$(agent --pi -p x | cat)"
check "agy -p placement" "exec: agy --mode plan --model m -p check" "$(agent review --agy --model m check </dev/null | cat)"
check "agy stdin ctx"    "-p \$'do it\n\n<stdin>\nctx"  "$(echo ctx | agent --agy 'do it')"
check "agy stdin prompt" "exec: agy --effort low -p piped"  "$(echo piped | agent --agy --effort low)"
check "review -p prompt" "-p Review"                        "$(agent review -p | cat)"
check "unknown harness"  "unknown harness 'nope'"           "$(agent --harness nope x 2>&1)"
unset AGENT_SWAP_DRY_RUN

# --- delegate
check "delegate dry"     "agy --mode plan --model m -p b"   "$(agent-delegate --to agy --dry-run --model m b)"
check "delegate write"   "claude --no-session-persistence --permission-mode acceptEdits -p b" "$(agent-delegate --to claude --write --dry-run b)"
check "delegate runs"    "STUB pi --no-session --tools read,grep,find,ls" "$(agent-delegate --to pi hello 2>/dev/null)"
echo '{"delegate":{"unset_env":["FOO_PANE"]}}' > "$AGENT_SWAP_CONFIG_DIR/config.local.json"
check "delegate unset_env dry" "env: -u FOO_PANE"           "$(agent-delegate --to pi --dry-run x)"
printf '#!/bin/sh\necho "FOO_PANE=${FOO_PANE:-unset}"\n' > "$T/stubs/pi"
check "delegate unset_env run" "FOO_PANE=unset"             "$(FOO_PANE=1 agent-delegate --to pi x 2>/dev/null)"
printf '#!/bin/sh\necho "STUB pi $*"\n' > "$T/stubs/pi"
rm "$AGENT_SWAP_CONFIG_DIR/config.local.json"
check "depth guard"      "depth 1 reached max 1"            "$(AGENT_DELEGATE_DEPTH=1 agent-delegate --to pi x 2>&1)"

# --- sync sandbox
P="$HOME/.pi/agent"; C="$HOME/.claude"
mkdir -p "$P/skills/"{same,diff,only-pi} "$C/skills/"{same,diff} "$P/prompts" "$C/commands" "$HOME/.agents/skills" "$HOME/.gemini"
for s in same only-pi; do printf -- '---\nname: %s\ndescription: x\n---\nbody\n' "$s" > "$P/skills/$s/SKILL.md"; done
cp "$P/skills/same/SKILL.md" "$C/skills/same/"
printf -- '---\nname: diff\ndescription: x\n---\npi\n' > "$P/skills/diff/SKILL.md"
printf -- '---\nname: diff\ndescription: x\n---\nclaude\n' > "$C/skills/diff/SKILL.md"
echo 'pi review' > "$P/prompts/review.md"; echo 'claude review' > "$C/commands/review.md"; echo 'cc' > "$C/commands/cconly.md"
echo 'rules' > "$P/AGENTS.md"; echo 'mine' > "$HOME/.gemini/AGENTS.md"
echo '{"mcpServers":{"fs":{"command":"npx","args":["-y","srv"]}}}' > "$P/mcp.json"
cd "$HOME"
dry="$(agent-sync --no-project)"
check "sync dry no-op"   "would link"                       "$dry"
[[ ! -e "$C/CLAUDE.md" ]] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL dry run wrote files"; }
out="$(agent-sync --apply --no-project)"
check "skill conflict"   "[conflict] diff"                  "$out"
check "prompt conflict"  "[conflict] review"                "$out"
check "agy rules kept"   "exists and is not a link"         "$out"
check "claude import"    "@~/.pi/agent/AGENTS.md"           "$(cat "$C/CLAUDE.md")"
check "linked only-pi"   "$P/skills/only-pi"                "$(readlink "$C/skills/only-pi")"
check "linked prompt"    "$C/commands/cconly.md"            "$(readlink "$P/prompts/cconly.md")"
check "mcp suggestion"   "claude mcp add-json -s user fs"   "$out"
check "untouched diff"   "claude"                           "$(tail -1 "$C/skills/diff/SKILL.md")"
check "untouched agy"    "mine"                             "$(cat "$HOME/.gemini/AGENTS.md")"
check "idempotent"       "0 applied"                        "$(agent-sync --apply --no-project | tail -1)"

# --- install.sh (fresh HOME, no harnesses on PATH)
I="$T/ihome"; mkdir -p "$I/.local/bin"
inst() { env -u AGENT_SWAP_CONFIG_DIR HOME="$I" PATH=/usr/bin:/bin bash "$REPO/install.sh" "$@" 2>&1; }
echo old > "$I/.local/bin/agent"
check "install dry"      "would: ln -s"                     "$(inst --dry-run)"
[[ ! -L "$I/.local/bin/agent-sync" ]] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL install --dry-run wrote links"; }
out="$(inst)"
check "install no harness" "none of claude, pi, agy"        "$out"
check "install backup"   "backup  $I/.local/bin/agent"      "$out"
check "backup content"   "old"                              "$(cat "$I"/.local/state/agent-swap/backups/*/agent)"
check "install link"     "$REPO/bin/agent"                  "$(readlink "$I/.local/bin/agent")"
check "install local cfg" '"default": "claude"'             "$(cat "$I/.config/agent-swap/config.local.json")"
nb="$(ls "$I/.local/state/agent-swap/backups" | wc -l | tr -d ' ')"
out="$(inst)"
check "install idempotent" "0"                              "$(grep -cE 'linked|backup' <<<"$out")"
check "no new backup"    "$nb"                              "$(ls "$I/.local/state/agent-swap/backups" | wc -l | tr -d ' ')"
ln -s /elsewhere "$I/.agents/skills/other"
inst --uninstall >/dev/null
[[ ! -e "$I/.local/bin/agent" && -L "$I/.agents/skills/other" && -f "$I/.config/agent-swap/config.local.json" ]] \
  && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL uninstall removed the wrong things"; }

# --- agent-bench: synthetic pi / Claude Code / agy logs, known prices
B="$T/bench"; W="$B/w"; mkdir -p "$W"
python3 -I - "$B" "$W" <<'PY'
import json, os, sqlite3, sys, datetime as dt
B, W = sys.argv[1], sys.argv[2]
for d in ("acme", "acme-eng-1-x", "acme-bob-pr10", "acme-bob-pr11", "acme-carol-pr20", "misc"):
    os.makedirs(f"{W}/{d}", exist_ok=True)
def pi_session(path, cwd, ts, model, usage, level="medium"):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as f:
        f.write(json.dumps({"type": "session", "cwd": cwd, "timestamp": ts}) + "\n")
        f.write(json.dumps({"type": "thinking_level_change", "thinkingLevel": level, "timestamp": ts}) + "\n")
        f.write(json.dumps({"type": "message", "timestamp": ts, "message": {"role": "user", "content": "SECRET-PROMPT-TEXT"}}) + "\n")
        f.write(json.dumps({"type": "message", "timestamp": ts, "message": {"role": "assistant", "model": model,
                 "content": [{"type": "text", "text": "SECRET-REPLY-TEXT"}], "usage": usage}}) + "\n")
u = lambda **k: {"input": 0, "output": 0, "cacheRead": 0, "cacheWrite": 0, **k}
pi_session(f"{B}/pi/a/1.jsonl", f"{W}/acme-bob-pr10", "2026-11-01T12:00:00Z", "claude-opus-5-5", u(cacheRead=1_000_000, output=100_000))  # $2.20
pi_session(f"{B}/pi/b/2.jsonl", f"{W}/acme-bob-pr11", "2026-11-02T12:00:00Z", "claude-opus-5-5", u(output=200_000), "high")             # $4.00
pi_session(f"{B}/pi/subagent-3.jsonl", f"{W}/acme-bob-pr11/sub", "2026-11-02T13:00:00Z", "claude-opus-5-5", u(output=50_000))        # $1.00
pi_session(f"{B}/pi/c/4.jsonl", f"{W}/misc", "2026-11-03T12:00:00Z", "mystery-1", u(output=10))
pi_session(f"{B}/pi/d/5.jsonl", f"{W}/acme", "2026-11-03T12:00:00Z", "claude-sonnet-5-5", u(input=1_000_000))                          # coord $2.00
os.makedirs(f"{B}/claude/p")
line = {"type": "assistant", "requestId": "req_1", "cwd": f"{W}/acme-carol-pr20", "timestamp": "2026-11-28T12:00:00Z",
        "message": {"model": "claude-opus-5-5", "content": [{"type": "text", "text": "SECRET-REPLY-TEXT"}],
                    "usage": {"input_tokens": 0, "output_tokens": 100_000, "cache_read_input_tokens": 0,
                              "cache_creation_input_tokens": 200_000,
                              "cache_creation": {"ephemeral_5m_input_tokens": 200_000, "ephemeral_1h_input_tokens": 0}}}}
with open(f"{B}/claude/p/s.jsonl", "w") as f:   # same requestId twice: counted once -> $3.00
    f.write(json.dumps(line) + "\n" + json.dumps(line) + "\n")
def vi(n):
    out = bytearray()
    while True:
        b, n = n & 0x7F, n >> 7
        out.append(b | (0x80 if n else 0))
        if not n: return bytes(out)
fv = lambda f, v: vi(f << 3) + vi(v)
fb = lambda f, b: vi(f << 3 | 2) + vi(len(b)) + b
os.makedirs(f"{B}/agy")
c = sqlite3.connect(f"{B}/agy/conv.db")
c.executescript("create table trajectory_metadata_blob(id text, data blob); create table steps(idx integer, metadata blob);"
                "create table gen_metadata(idx integer, data blob, size integer)")
c.execute("insert into trajectory_metadata_blob values('main', ?)", (fb(1, fb(1, f"file://{W}/acme-carol-pr20".encode())),))
c.execute("insert into steps values(0, ?)", (fb(1, fv(1, int(dt.datetime(2026, 11, 28, 12).timestamp()))),))
usage = fv(1, 1427) + fv(2, 1_000_000) + fv(3, 100_000) + fv(5, 1_000_000) + fv(9, 60_000) + fv(10, 40_000)
c.execute("insert into gen_metadata values(0, ?, 0)", (fb(1, fv(3, 1427) + fb(4, usage) + fb(7, b"gemini-4-neon") + fb(8, b"Gemini 4 Neon (High)")),))  # $4.65
c.commit()
PY
bench() { agent-bench --no-gh --split 2026-11-27 --pi-dir "$B/pi" --claude-dir "$B/claude" --agy-dir "$B/agy" --out "$B/out" "$@" 2>&1; }
out="$(bench)"
check "bench runs"        "wrote $B/out/report.md"               "$out"
units="$(cat "$B/out/units.csv")"
check "bench pi pricing"  "before,review,pr10,2.2000"            "$units"
check "bench subagent"    "before,review,pr11,5.0000"            "$units"
check "bench coord"       "before,coord,2026-11-03,2.0000"       "$units"
check "bench dedupe+agy"  "after,review,pr20,7.6500,0.0000,3.0000,4.6500" "$units"
rep="$(cat "$B/out/report.md")"
check "bench pairs"       '| pr20 | $3.00 (1) | $4.65 (1) |'    "$rep"
check "bench cf median"   'would have cost **$3.60**'            "$rep"
check "bench unpriced"    "mystery-1"                            "$rep"
check "bench level pi"    "| before | pi | claude-opus-5-5 | high | 1 | \$4.00 |" "$rep"
check "bench level agy"   "| after | agy | gemini-4-neon | high | 1 | \$4.65 |"    "$rep"
check "bench level cc"    "| after | claude | claude-opus-5-5 | default | 1 | \$3.00 |" "$rep"
check "bench chart"       "<svg"                                 "$(cat "$B/out/chart.svg")"
check "bench no content"  "0"                                    "$(grep -rc SECRET "$B/out" | awk -F: '{s+=$2} END {print s}')"
bench --redact >/dev/null
check "bench redact"      "0"                                    "$(grep -c 'pr20\|pr10' "$B/out/units.csv" "$B/out/report.md" | awk -F: '{s+=$2} END {print s}')"

echo; echo "passed: $pass  failed: $fail"
[[ $fail == 0 ]]
