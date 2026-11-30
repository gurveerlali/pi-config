#!/usr/bin/env bash
# backup-check.sh: list work that exists only on this machine, i.e. what you would lose if it died today.
#   ./backup-check.sh        check pi-config, the overlay, agent-swap and every worktree of REPO_ROOT
# Reports, per repo: uncommitted changes, commits on local branches that no remote has, and stashes.
# Read-only. Exit 1 if anything is at risk. Uses config.env from the overlay for REPO_ROOT.
set -uo pipefail
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
OVERLAY="${PI_CONFIG_OVERLAY:-$HOME/pi-config-personal}"
REPO_ROOT=""
[[ -f "$OVERLAY/config.env" ]] && REPO_ROOT="$(sed -n 's/^REPO_ROOT="\([^"]*\)".*/\1/p' "$OVERLAY/config.env")"
REPO_ROOT="${REPO_ROOT/#\~/$HOME}"

risk=0
check() { # check <dir> <label>
  local d="$1" label="$2" out="" n
  [[ -e "$d/.git" ]] || return 0
  n=$(git -C "$d" status --porcelain 2>/dev/null | wc -l | tr -d ' ')
  [[ $n -gt 0 ]] && out+="    $n uncommitted file(s)\n"
  n=$(git -C "$d" log --branches --not --remotes --oneline 2>/dev/null | wc -l | tr -d ' ')
  [[ $n -gt 0 ]] && out+="    $n commit(s) on local branches that no remote has:\n$(git -C "$d" log --branches --not --remotes --format='      %h %d %s' --decorate=short 2>/dev/null | head -5)\n"
  n=$(git -C "$d" stash list 2>/dev/null | wc -l | tr -d ' ')
  [[ $n -gt 0 ]] && out+="    $n stash(es)\n"
  if [[ -n "$out" ]]; then risk=1; printf 'AT RISK  %s (%s)\n%b' "$label" "$d" "$out"; else printf 'ok       %s\n' "$label"; fi
}

check "$REPO" "pi-config"
check "$OVERLAY" "pi-config-personal"
[[ -e "$HOME/agent-swap/.git" ]] && check "$HOME/agent-swap" "agent-swap"

if [[ -n "$REPO_ROOT" && -e "$REPO_ROOT/.git" ]]; then
  # Commits are shared by all worktrees, so count unpushed commits once on the main checkout.
  check "$REPO_ROOT" "$(basename "$REPO_ROOT") (main checkout: all local branches, stashes)"
  while IFS= read -r wt; do
    [[ "$wt" == "$REPO_ROOT" ]] && continue
    n=$(git -C "$wt" status --porcelain 2>/dev/null | wc -l | tr -d ' ')
    if [[ $n -gt 0 ]]; then risk=1; printf 'AT RISK  worktree %s: %s uncommitted file(s)\n' "$wt" "$n"; fi
  done < <(git -C "$REPO_ROOT" worktree list --porcelain | sed -n 's/^worktree //p')
else
  echo "skip     REPO_ROOT not set or not a git repo; set it in $OVERLAY/config.env"
fi

if [[ $risk == 0 ]]; then echo "Nothing at risk."; else echo "Push or commit the items marked AT RISK."; fi
exit $risk
