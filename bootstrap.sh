#!/usr/bin/env bash
# bootstrap.sh: take a new Mac from zero to your agent setup (pi, Claude Code, agy, Herdr) and your main repo.
# Safe to re-run; every step skips what is already done.
#   ./bootstrap.sh --overlay <owner/repo>   restoring: clone your private overlay repo, then do everything
#   ./bootstrap.sh                          overlay already at ~/pi-config-personal (or $PI_CONFIG_OVERLAY)
#   ./bootstrap.sh --init                   new user: create a starter overlay to fill in, then stop
#   add --dry-run to any of these to print what would run and change nothing
#
# On a brand-new Mac, get this repo first:
#   xcode-select --install
#   /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
#   eval "$(/opt/homebrew/bin/brew shellenv)" && brew install gh && gh auth login
#   gh repo clone <you>/pi-config ~/pi-config && ~/pi-config/bootstrap.sh --overlay <you>/pi-config-personal
#
# Logins are never automated. The script stops after installing if `gh` is not logged in, and prints a checklist at the end.
# Your values (repos, paths, post-clone command) come from the overlay's config.env.
# Overrides: PI_INSTALL_CMD (default: npm install -g @earendil-works/pi-coding-agent), AGY_INSTALL_CMD (no default:
# no agy installer URL is baked in, so it is a manual step unless you set it).
set -uo pipefail

DRY=0; INIT=0; OVERLAY_ARG=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run|-n) DRY=1 ;;
    --init) INIT=1 ;;
    --overlay) OVERLAY_ARG="${2:?--overlay needs owner/repo}"; shift ;;
    *) echo "usage: $0 [--overlay owner/repo] [--init] [--dry-run]" >&2; exit 2 ;;
  esac
  shift
done

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
OVERLAY="${PI_CONFIG_OVERLAY:-$HOME/pi-config-personal}"
export PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"

FAILED=()
step() { printf '\n==> %s\n' "$*"; }
note() { printf '    %s\n' "$*"; }
have() { command -v "$1" >/dev/null 2>&1; }
# run <description> <command...>: run (or print under --dry-run); record failures and keep going.
run() {
  local what="$1"; shift
  if [[ $DRY == 1 ]]; then note "would: $what"; return 0; fi
  if "$@"; then return 0; fi
  FAILED+=("$what"); note "FAILED: $what"; return 1
}
sh_run() { run "$1" bash -c "$2"; }
expand() { printf '%s' "${1/#\~/$HOME}"; }

# ---------------------------------------------------------------- new user: starter overlay, then stop
if [[ $INIT == 1 ]]; then
  step "Starter overlay"
  if [[ $DRY == 1 ]]; then note "would: $REPO/install.sh --init-overlay $OVERLAY"; exit 0; fi
  "$REPO/install.sh" --init-overlay "$OVERLAY"; exit $?
fi

# ---------------------------------------------------------------- 1. Homebrew and brew packages
step "Homebrew"
if have brew; then note "ok: $(command -v brew)"
else
  if ! xcode-select -p >/dev/null 2>&1; then note "Command Line Tools missing: run 'xcode-select --install', then re-run this script."; [[ $DRY == 1 ]] || exit 1; fi
  sh_run "install Homebrew" 'NONINTERACTIVE=1 /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"'
  [[ -x /opt/homebrew/bin/brew ]] && eval "$(/opt/homebrew/bin/brew shellenv)"
fi

step "Brew packages: gh jq node, gcloud"
if have brew; then
  for f in gh jq node; do
    if have "$f" || brew list --formula "$f" >/dev/null 2>&1; then note "ok: $f"; else run "brew install $f" brew install "$f"; fi
  done
  if have gcloud || [[ -x "$HOME/google-cloud-sdk/bin/gcloud" ]]; then note "ok: gcloud"
  else run "brew install --cask gcloud-cli" brew install --cask gcloud-cli; fi
elif [[ $DRY == 1 ]]; then note "would: brew install gh jq node; brew install --cask gcloud-cli"; fi

# ---------------------------------------------------------------- 2. mise
step "mise (official installer, not Homebrew: repos that pin a mise version need to self-update it)"
if have mise; then note "ok: $(mise --version 2>/dev/null | head -1)"
else sh_run "install mise" 'curl -fsSL https://mise.run | sh'; fi

# ---------------------------------------------------------------- 3. Agent CLIs and the Herdr app
step "Claude Code"
if have claude; then note "ok: $(claude --version 2>/dev/null | head -1)"
else sh_run "install Claude Code" 'curl -fsSL https://claude.ai/install.sh | bash'; fi

step "Herdr (core + app)"
if have hc; then note "ok: hc"; else sh_run "install herdr-core" 'curl -fsSL https://releases.herdr.dev/core/install.sh | sh'; fi
if have herdr-app || [[ -d /Applications/Herdr.app ]]; then note "ok: Herdr app"
else sh_run "install Herdr app" 'curl -fsSL https://releases.herdr.dev/app/install.sh | sh'; fi

step "pi"
if have pi; then note "ok: pi"
else sh_run "install pi" "${PI_INSTALL_CMD:-npm install -g @earendil-works/pi-coding-agent}"; fi

step "agy (Antigravity CLI)"
if have agy; then note "ok: agy"
elif [[ -n "${AGY_INSTALL_CMD:-}" ]]; then sh_run "install agy" "$AGY_INSTALL_CMD"
else note "not installed. Install the Antigravity CLI from Google (or set AGY_INSTALL_CMD and re-run)."; FAILED+=("install agy (manual)"); fi

# ---------------------------------------------------------------- 4. GitHub login gate
step "GitHub login"
if [[ $DRY == 0 ]] && ! gh auth status >/dev/null 2>&1; then
  note "gh is not logged in, so private repos cannot be cloned yet."
  note "Run:  gh auth login   then re-run ./bootstrap.sh"
  exit 1
fi
note "ok"

# ---------------------------------------------------------------- 5. Overlay and config
clone() { # clone <owner/name> <dir>
  if [[ -d "$2/.git" ]]; then note "ok: $2"; else run "clone $1" gh repo clone "$1" "$2"; fi
}

step "Overlay (your private settings)"
if [[ -n "$OVERLAY_ARG" ]]; then clone "$OVERLAY_ARG" "$OVERLAY"; fi
if [[ ! -f "$OVERLAY/config.env" ]]; then
  if [[ $DRY == 1 ]]; then note "would stop here: no overlay at $OVERLAY. Use --overlay <owner/repo> or --init."
  else note "No overlay at $OVERLAY. Restoring? re-run with --overlay <owner/repo>. New here? run ./bootstrap.sh --init"; exit 1; fi
else
  note "ok: $OVERLAY"
  # shellcheck disable=SC1090
  set -a; source "$OVERLAY/config.env"; set +a
fi
MAIN_REPO="${MAIN_REPO:-}"; REPO_ROOT="$(expand "${REPO_ROOT:-}")"; AGENT_SWAP_REPO="${AGENT_SWAP_REPO:-}"; POST_CLONE_CMD="${POST_CLONE_CMD:-}"

step "agent-swap (optional: shares AGENTS.md and skills across Claude Code, pi and agy)"
if [[ -n "$AGENT_SWAP_REPO" ]]; then
  AGENT_SWAP_DIR="${AGENT_SWAP_DIR:-$HOME/agent-swap}"
  clone "$AGENT_SWAP_REPO" "$AGENT_SWAP_DIR"
  [[ -x "$AGENT_SWAP_DIR/install.sh" ]] && run "agent-swap install.sh" "$AGENT_SWAP_DIR/install.sh"
else note "AGENT_SWAP_REPO not set in config.env; skipped"; fi

step "Shell: oh-my-zsh, ~/.zshrc, env"
if [[ -d "$HOME/.oh-my-zsh" || ! -f "$OVERLAY/zshrc" ]]; then note "ok: oh-my-zsh (or the overlay has no zshrc, so not needed)"
else sh_run "install oh-my-zsh" 'ZSH= RUNZSH=no KEEP_ZSHRC=yes sh -c "$(curl -fsSL https://raw.githubusercontent.com/ohmyzsh/ohmyzsh/master/tools/install.sh)" "" --unattended'; fi
ENV_LINE="[ -f \"$OVERLAY/env.zsh\" ] && source \"$OVERLAY/env.zsh\""
if [[ -f "$OVERLAY/zshrc" ]] && ! grep -qs 'oh-my-zsh.sh' "$HOME/.zshrc"; then
  if [[ $DRY == 1 ]]; then note "would: back up ~/.zshrc and seed it from the overlay's zshrc (secrets are not in it)"
  else
    [[ -f "$HOME/.zshrc" ]] && cp -p "$HOME/.zshrc" "$HOME/.zshrc.pre-bootstrap"
    cp "$OVERLAY/zshrc" "$HOME/.zshrc"; note "seeded ~/.zshrc from the overlay (old one: ~/.zshrc.pre-bootstrap)"
  fi
else note "ok: ~/.zshrc already set up"; fi
if [[ ! -f "$OVERLAY/env.zsh" ]]; then note "overlay has no env.zsh; skipped"
elif grep -qsF "$OVERLAY/env.zsh" "$HOME/.zshrc" || grep -qs 'pi-config-personal/env.zsh' "$HOME/.zshrc"; then note "ok: ~/.zshrc sources the overlay's env.zsh"
elif [[ $DRY == 1 ]]; then note "would: add the env.zsh source line to ~/.zshrc"
else printf '\n# Agent env (project IDs, models, flags, aliases) lives in the private pi-config overlay.\n%s\n' "$ENV_LINE" >> "$HOME/.zshrc"; note "added env.zsh source line to ~/.zshrc"; fi
if grep -qs 'mise activate' "$HOME/.zshrc"; then note "ok: ~/.zshrc activates mise"
elif [[ $DRY == 1 ]]; then note "would: add 'eval \"\$(mise activate zsh)\"' to ~/.zshrc"
else printf '\n# mise\neval "$(mise activate zsh)"\n' >> "$HOME/.zshrc"; note "added mise activate to ~/.zshrc"; fi

step "Links (install.sh --force: renders and links; anything replaced is backed up first)"
run "pi-config install.sh" env PI_CONFIG_OVERLAY="$OVERLAY" "$REPO/install.sh" --force

step "agent-sync --apply (share AGENTS.md and skills with Claude Code and agy)"
if have agent-sync; then run "agent-sync --apply" agent-sync --apply; else note "agent-sync not on PATH (agent-swap not installed?); skipped"; fi

step "Main repo"
if [[ -n "$MAIN_REPO" && -n "$REPO_ROOT" ]]; then
  clone "$MAIN_REPO" "$REPO_ROOT"
  if [[ -n "$POST_CLONE_CMD" ]]; then
    if [[ $DRY == 1 ]]; then note "would: cd $REPO_ROOT && $POST_CLONE_CMD"
    elif [[ -d "$REPO_ROOT" ]]; then
      ( cd "$REPO_ROOT" && bash -c "$POST_CLONE_CMD" ) || { FAILED+=("post-clone command ($POST_CLONE_CMD): re-run it by hand after logging in"); note "FAILED: $POST_CLONE_CMD"; }
    fi
  fi
else note "MAIN_REPO / REPO_ROOT not set in config.env; skipped"; fi

# ---------------------------------------------------------------- 6. Checklist
step "Manual steps left (logins are never automated)"
cat <<'EOF'
    [ ] gh auth login                                  (if not done)
    [ ] gcloud auth login && gcloud auth application-default login     (if you use Vertex / agy ADC)
    [ ] pi: start it once and log in; run /reload so the packages in settings.json install
    [ ] pi: Linear login, if you use Linear (recreates linear-auth.json)
    [ ] agy: first run (theme, render mode, workspace trust prompts)
    [ ] claude: first run to confirm the login works
    [ ] secrets from your password manager: any API key (e.g. LINEAR_API_KEY) goes in ~/.zshrc, never in the repos
    [ ] open a new shell, then:  <pi-config>/install.sh --check   (expect "All links ok.")
    [ ] not backed up by design: ~/.ssh keys (restore from your password manager or generate new ones and add them to GitHub), gh/gcloud/pi/Linear logins, LINEAR_API_KEY
    [ ] run <pi-config>/backup-check.sh regularly: it lists commits, stashes and files that exist only on this machine
EOF
if ((${#FAILED[@]})); then
  printf '\nSteps that need attention:\n'; printf '    - %s\n' "${FAILED[@]}"
  exit 1
fi
printf '\nDone.\n'
