#!/usr/bin/env bash
# install.sh: symlink agent-swap into place. Safe to re-run.
#   ./install.sh              install / update links
#   ./install.sh --dry-run    show what would change, change nothing
#   ./install.sh --uninstall  remove the links that point into this repo (keeps config.local.json and pins)
# Anything already at a target path that is not our link is moved to ~/.local/state/agent-swap/backups/<ts>/.
# Env overrides: AGENT_SWAP_BIN_DIR (default ~/.local/bin), AGENT_SWAP_CONFIG_DIR (default ~/.config/agent-swap).
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
BIN_DIR="${AGENT_SWAP_BIN_DIR:-$HOME/.local/bin}"
CONF_DIR="${AGENT_SWAP_CONFIG_DIR:-$HOME/.config/agent-swap}"
SKILL_DIR="$HOME/.agents/skills"
STATE_DIR="$HOME/.local/state/agent-swap"
BACKUP="$STATE_DIR/backups/$(date +%Y%m%d-%H%M%S)"

links=(
  "$REPO/bin/agent|$BIN_DIR/agent"
  "$REPO/bin/agent-sync|$BIN_DIR/agent-sync"
  "$REPO/bin/agent-delegate|$BIN_DIR/agent-delegate"
  "$REPO/bin/agent-bench|$BIN_DIR/agent-bench"
  "$REPO/config/config.json|$CONF_DIR/config.json"
  "$REPO/skills/delegate|$SKILL_DIR/delegate"
  "$REPO/skills/plan-handoff|$SKILL_DIR/plan-handoff"
)

mode=install
case "${1:-}" in
  "") ;;
  --dry-run|-n) mode=dry ;;
  --uninstall) mode=uninstall ;;
  -h|--help) sed -n '2,7p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
  *) echo "unknown option: $1 (try --help)" >&2; exit 2 ;;
esac

say() { printf '  %s\n' "$*"; }
run() { if [[ $mode == dry ]]; then say "would: $*"; else "$@"; fi; }
# resolve symlinks without python (macOS readlink has no -f before 12.3)
resolve() {
  local p="$1" d
  while [[ -L "$p" ]]; do
    d="$(cd -P "$(dirname "$p")" && pwd)"; p="$(readlink "$p")"
    [[ "$p" == /* ]] || p="$d/$p"
  done
  if [[ -d "$p" ]]; then (cd -P "$p" && pwd); else printf '%s/%s\n' "$(cd -P "$(dirname "$p")" 2>/dev/null && pwd)" "$(basename "$p")"; fi
}
ours() { [[ -L "$1" && "$(resolve "$1")" == "$(resolve "$2")" ]]; }

if [[ $mode == uninstall ]]; then
  echo "Removing agent-swap links that point into $REPO"
  for pair in "${links[@]}"; do
    src="${pair%%|*}"; dst="${pair#*|}"
    if ours "$dst" "$src"; then rm "$dst"; say "removed $dst"; fi
  done
  say "kept $CONF_DIR/config.local.json and pins.json"
  say "kept links made by agent-sync (listed in $STATE_DIR/sync-manifest.json)"
  [[ -d "$STATE_DIR/backups" ]] && say "files replaced at install time are in $STATE_DIR/backups/"
  exit 0
fi

echo "agent-swap: installing from $REPO$([[ $mode == dry ]] && echo ' (dry run)')"
missing=0
# probe by running: on a fresh Mac, python3 and git are stubs that only offer to install the Xcode tools
command -v jq >/dev/null && jq -n 1 >/dev/null 2>&1 || { say "MISSING jq        -> brew install jq"; missing=1; }
python3 -c '' >/dev/null 2>&1 || { say "MISSING python3   -> xcode-select --install   (or brew install python)"; missing=1; }
git --version >/dev/null 2>&1 || { say "MISSING git       -> xcode-select --install"; missing=1; }
command -v perl >/dev/null || { say "MISSING perl (used by agent-delegate for timeouts)"; missing=1; }
[[ $missing == 0 ]] || { echo "Install the missing dependencies and re-run."; exit 1; }

have=()
for h in claude pi agy; do command -v "$h" >/dev/null && have+=("$h"); done
[[ ${#have[@]} -gt 0 ]] || say "WARNING: none of claude, pi, agy is on PATH. Installing anyway; agent needs at least one."

[[ $mode == dry ]] || chmod +x "$REPO"/bin/* "$REPO"/install.sh "$REPO"/tests/*.sh 2>/dev/null || true
for pair in "${links[@]}"; do
  src="${pair%%|*}"; dst="${pair#*|}"
  if ours "$dst" "$src"; then say "ok      $dst"; continue; fi
  run mkdir -p "$(dirname "$dst")"
  if [[ -e "$dst" || -L "$dst" ]]; then
    run mkdir -p "$BACKUP"; run mv "$dst" "$BACKUP/"; say "backup  $dst -> $BACKUP/"
  fi
  run ln -s "$src" "$dst"; say "linked  $dst -> $src"
done

local_conf="$CONF_DIR/config.local.json"
if [[ -f "$local_conf" ]]; then
  say "ok      $local_conf (kept)"
else
  # default harness: first installed of claude, pi, agy
  default="${have[0]:-claude}"
  # instructions source: an existing global rules file (the default harness's own first);
  # if none exists yet, the default harness's file (agent-sync skips it until you create it)
  rules_file() { case "$1" in claude) echo "~/.claude/CLAUDE.md" ;; pi) echo "~/.pi/agent/AGENTS.md" ;; agy) echo "~/.gemini/AGENTS.md" ;; esac; }
  src=""
  for cand in "$default" claude pi agy; do
    f="$(rules_file "$cand")"; p="$HOME${f:1}"
    # a symlink is already a bridge to some other file, not a source
    if [[ -f "$p" && ! -L "$p" ]]; then src="$f"; break; fi
  done
  [[ -n "$src" ]] || src="$(rules_file "$default")"
  if [[ $mode == dry ]]; then
    say "would create $local_conf (default=$default, instructions_source=$src)"
  else
    mkdir -p "$CONF_DIR"
    jq -n --arg d "$default" --arg s "$src" \
      '{_doc: "Personal overrides for agent-swap; deep-merged over config.json. Not tracked in git.", default: $d, sync: {instructions_source: $s}}' \
      > "$local_conf"
    say "created $local_conf (default=$default, instructions_source=$src)"
  fi
fi

echo
echo "Harnesses:"
for h in claude pi agy; do
  if command -v "$h" >/dev/null; then say "$h: $("$h" --version 2>/dev/null | head -1)"; else say "$h: not installed"; fi
done

case ":$PATH:" in
  *":$BIN_DIR:"*) ;;
  *) echo; echo "NOTE: $BIN_DIR is not on PATH. Add to your shell profile (~/.zshrc):  export PATH=\"$BIN_DIR:\$PATH\"" ;;
esac

[[ $mode == dry ]] && exit 0
echo
echo "Next:"
say "agent status          # which harness is active and why"
say "agent sync            # dry run of the instructions/skills/prompts sync"
say "agent sync --apply    # apply it (additive; never overwrites or deletes)"
say "restart open agent sessions (pi: /reload) so they pick up the new skills"
