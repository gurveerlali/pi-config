#!/usr/bin/env bash
# install.sh: put the pi-config core and your private overlay in place for pi, Claude Code, agy, the Herdr app and
# agent-swap. Safe to re-run.
#   ./install.sh                create/repair (refuses to replace a live file that differs from what it would write)
#   ./install.sh --force        same, but also replace differing files (they are backed up first)
#   ./install.sh --check        report status only; changes nothing; exit 1 on drift
#   ./install.sh --uninstall    turn each link back into a plain copy (rendered files are left as they are)
#   ./install.sh --init-overlay [dir]   create a starter overlay (default ~/pi-config-personal) for a new user
#
# Two layers:
#   core     this repo, generic. Files with {{KEY}} placeholders are RENDERED from the overlay's config.env into the
#            live path (a real file, not a link). Files without placeholders are symlinked.
#   overlay  your private repo ($PI_CONFIG_OVERLAY, default ~/pi-config-personal): config.env, AGENTS.d/*.md,
#            tool settings, env.zsh, notes. Its files are symlinked to the live paths.
# Edit the SOURCE (core file or overlay file) and re-run ./install.sh; editing a rendered live file is reported as drift.
# Anything replaced is first copied/moved to <repo>/../pi-config-backup-<timestamp>/<live path relative to $HOME>.
# Nothing is ever deleted.
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
PI_DIR="${PI_AGENT_DIR:-$HOME/.pi/agent}"
AGENTS_HOME="${AGENTS_DIR:-$HOME/.agents}"   # harness-neutral home of the shared AGENTS.md (and ~/.agents/skills)
SKILLS_HOME="$AGENTS_HOME/skills"            # the one home of every skill: pi and agy read it; ~/.claude/skills links to it
OVERLAY="${PI_CONFIG_OVERLAY:-$HOME/pi-config-personal}"
BACKUP="$(dirname "$REPO")/pi-config-backup-$(date +%Y%m%d-%H%M%S)"

MODE=install; INIT_DIR=""
case "${1:-}" in
  "") ;;
  --force) MODE=force ;;
  --check) MODE=check ;;
  --uninstall) MODE=uninstall ;;
  --init-overlay) MODE=init; INIT_DIR="${2:-$OVERLAY}" ;;
  *) echo "usage: $0 [--force|--check|--uninstall|--init-overlay [dir]]" >&2; exit 2 ;;
esac

say() { printf '  %-8s %s\n' "$1" "$2"; }
resolve() { python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$1"; }
is_ours() { [[ -L "$1" && "$(resolve "$1")" == "$(resolve "$2")" ]]; }
points_into() { [[ -L "$1" ]] && [[ "$(resolve "$1")" == "$2"/* ]]; }   # live link already points into dir $2
same() { diff -rq "$1" "$2" >/dev/null 2>&1; }
bk_path() { printf '%s/%s' "$BACKUP" "${1#"$HOME"/}"; }                # $1 is a live path
backup_copy() { mkdir -p "$(dirname "$(bk_path "$1")")"; cp -pR "$1" "$(bk_path "$1")"; }
backup_move() { mkdir -p "$(dirname "$(bk_path "$1")")"; mv "$1" "$(bk_path "$1")"; }

# ------------------------------------------------------------------ init-overlay
if [[ $MODE == init ]]; then
  D="${INIT_DIR/#\~/$HOME}"
  [[ -e "$D/config.env" ]] && { echo "$D/config.env already exists; not touching it." >&2; exit 1; }
  mkdir -p "$D/AGENTS.d" "$D/hub" "$D/notes"
  cp "$REPO/examples/config.env" "$D/config.env"
  cp "$REPO/examples/env.zsh" "$D/env.zsh"
  : > "$D/hub/archived-worktrees.txt"
  [[ -d "$D/.git" ]] || git -C "$D" init -q -b main
  echo "Created overlay at $D. Next:"
  echo "  1. edit $D/config.env (your name, branch prefix, main repo, repo root, ...)"
  echo "  2. optional: add repo-specific rules as $D/AGENTS.d/<name>.md (see $REPO/examples/AGENTS.d/example.md)"
  echo "  3. make it a private repo (gh repo create <you>/pi-config-personal --private --source $D --push)"
  echo "  4. run $REPO/install.sh"
  exit 0
fi

CONFIG="$OVERLAY/config.env"
if [[ ! -f "$CONFIG" ]]; then
  echo "No overlay found: $CONFIG is missing." >&2
  echo "New here?  $0 --init-overlay      Restoring?  gh repo clone <you>/pi-config-personal $OVERLAY" >&2
  exit 2
fi
RENDER=(python3 "$REPO/render.py" --config "$CONFIG")

drift=0

# ------------------------------------------------------------------ link a path to a source (file or directory)
do_link() { # do_link <src> <dst>
  local src="$1" dst="$2"
  if [[ -L "$src" ]]; then say BROKEN "$src is a symlink; sources in the repos must be real files or directories (copy the content in)"; drift=1; return; fi
  if [[ $MODE == check ]]; then
    if is_ours "$dst" "$src"; then say ok "$dst"
    elif [[ -L "$dst" ]]; then say other "$dst -> $(readlink "$dst")"; drift=1
    elif [[ -e "$dst" ]]; then
      if same "$dst" "$src"; then say copy "$dst (real copy, same as source; run ./install.sh)"
      else say DRIFT "$dst (real copy, differs: diff -r $src $dst)"; fi
      drift=1
    else say absent "$dst"; drift=1; fi
    return
  fi
  if [[ $MODE == uninstall ]]; then
    if is_ours "$dst" "$src"; then
      local tmp="$dst.pi-config-tmp"; rm -rf "$tmp"; cp -pR "$src" "$tmp"
      rm "$dst"; mv "$tmp" "$dst"; say copied "$dst"
    else say skip "$dst (not our link)"; fi
    return
  fi
  mkdir -p "$(dirname "$dst")"
  if is_ours "$dst" "$src"; then say ok "$dst"; return; fi
  if [[ -e "$dst" || -L "$dst" ]] && ! same "$dst" "$src" && [[ $MODE != force ]]; then
    say REFUSE "$dst differs from source. Compare: diff -r $src $dst ; copy the one you want into the repo, or re-run with --force"
    drift=1; return
  fi
  if [[ -f "$dst" && ! -L "$dst" ]]; then
    backup_copy "$dst"                                   # regular file: copy aside, then atomically rename a link over it
    ln -sfn "$src" "$dst.pi-config-tmp"; mv -f "$dst.pi-config-tmp" "$dst"
    say linked "$dst (old copy in $BACKUP)"
  elif [[ -e "$dst" || -L "$dst" ]]; then
    backup_move "$dst"; ln -s "$src" "$dst"              # directory or foreign link: move aside, then link
    say linked "$dst (old one moved to $BACKUP)"
  else
    ln -s "$src" "$dst"; say linked "$dst"
  fi
}

# ------------------------------------------------------------------ render a source into a real file/directory
do_render() { # do_render <file|tree> <src> <dst> [extra files appended to a file render...]
  local kind="$1" src="$2" dst="$3"; shift 3
  local tmp="$dst.pi-config-tmp" extra=()
  [[ $# -gt 0 ]] && extra=(--append "$@")
  if [[ $MODE == uninstall ]]; then say skip "$dst (rendered file, not a link)"; return; fi
  mkdir -p "$(dirname "$dst")"; rm -rf "$tmp"
  if ! "${RENDER[@]}" "$kind" "$src" "$tmp" ${extra[@]+"${extra[@]}"}; then
    say ERROR "$dst: could not render $src"; rm -rf "$tmp"; drift=1; return
  fi
  # Files a tree builds or generates on the live side (listed in <src>/.generated, one name per line) are carried
  # over into the new tree so a re-render never drops them, and they don't count as drift.
  if [[ $kind == tree && -f "$src/.generated" && -d "$dst" && ! -L "$dst" ]]; then
    local g
    while read -r g; do [[ -n "$g" && -e "$dst/$g" ]] && cp -pR "$dst/$g" "$tmp/$g"; done < "$src/.generated"
  fi
  local state
  if [[ ! -e "$dst" && ! -L "$dst" ]]; then state=absent
  elif points_into "$dst" "$REPO"; then state=oldlink                 # a link into this repo from an older install
  elif [[ -L "$dst" ]]; then state=foreign
  elif same "$tmp" "$dst"; then state=same
  else state=differs; fi
  if [[ $MODE == check ]]; then
    rm -rf "$tmp"
    case $state in
      same) say ok "$dst" ;;
      absent) say absent "$dst"; drift=1 ;;
      oldlink) say stale "$dst (old link into the repo; run ./install.sh to render it)"; drift=1 ;;
      foreign) say other "$dst -> $(readlink "$dst")"; drift=1 ;;
      differs) say DRIFT "$dst (differs from rendered $src: edit the source and re-run ./install.sh)"; drift=1 ;;
    esac
    return
  fi
  case $state in
    same) rm -rf "$tmp"; say ok "$dst"; return ;;
    foreign|differs)
      if [[ $MODE != force ]]; then
        rm -rf "$tmp"
        say REFUSE "$dst differs from rendered output. If you edited it, copy the change into $src (or the overlay) first; or re-run with --force (it is backed up)"
        drift=1; return
      fi ;;
  esac
  if [[ $kind == tree ]]; then
    if [[ -f "$tmp/render-diagram.swift" && ! -e "$tmp/render-diagram" ]]; then   # dunce's renderer is built, not committed
      if command -v swiftc >/dev/null; then swiftc -O "$tmp/render-diagram.swift" -o "$tmp/render-diagram" 2>/dev/null && say built "$dst/render-diagram" || say WARN "swiftc failed; $dst/render-diagram not built"
      else say WARN "no swiftc; $dst/render-diagram not built"; fi
    fi
    [[ -e "$dst" || -L "$dst" ]] && backup_move "$dst"
    mv "$tmp" "$dst"
  else
    [[ $state == differs || $state == foreign ]] && backup_copy "$dst"
    mv -f "$tmp" "$dst"                                              # atomic: readers never see it missing
  fi
  say rendered "$dst"
}

# ------------------------------------------------------------------ entry helpers
# core <repo rel> <live path>: link it, or render it if it contains {{KEY}} placeholders.
core() {
  local src="$REPO/$1" dst="$2"
  [[ -e "$src" ]] || { say missing "$src (not in repo)"; drift=1; return; }
  if python3 "$REPO/render.py" needs "$src"; then
    if [[ -d "$src" ]]; then do_render tree "$src" "$dst"; else do_render file "$src" "$dst"; fi
  else do_link "$src" "$dst"; fi
}
# ovl <overlay rel> <live path>: link a personal file from the overlay (skipped if the overlay doesn't have it).
ovl() {
  local src="$OVERLAY/$1" dst="$2"
  if [[ ! -e "$src" ]]; then say skip "$dst (overlay has no $1)"; return; fi
  do_link "$src" "$dst"
}
# config_has KEY: true if config.env gives KEY a non-empty value.
config_has() { grep -Eq "^$1=\"?[^\" #]" "$CONFIG"; }
# A child directory may list config keys it needs in a `.requires` file; it is skipped when one is empty.
requires_ok() { local k; [[ -f "$1/.requires" ]] || return 0; while read -r k; do [[ -z "$k" ]] || config_has "$k" || return 1; done < "$1/.requires"; }
# core_children <repo dir rel> <live dir>: the live dir stays a real directory (the app may add things to it);
# each child directory of the repo dir is linked or rendered into it.
core_children() {
  local srcdir="$REPO/$1" dstdir="$2" c
  if [[ -L "$dstdir" ]]; then   # any link here (old install, any checkout): it must be a real directory, else linking children writes through it
    if [[ $MODE == check ]]; then say stale "$dstdir (is a link; run ./install.sh to make it a real directory)"; drift=1; return; fi
    if [[ $MODE == uninstall ]]; then return; fi
    backup_move "$dstdir"; say unlinked "$dstdir (old directory link moved to $BACKUP; contents stay in the repo)"
  fi
  [[ $MODE == check || $MODE == uninstall ]] || mkdir -p "$dstdir"
  for c in "$srcdir"/*/; do
    c="${c%/}"
    if ! requires_ok "$c"; then say skip "$dstdir/$(basename "$c") (needs $(tr '\n' ' ' < "$c/.requires")set in config.env)"; continue; fi
    core "$1/$(basename "$c")" "$dstdir/$(basename "$c")"
  done
}

# ovl_children <overlay dir rel> <live dir>: like core_children, for directories kept in the overlay.
ovl_children() {
  local srcdir="$OVERLAY/$1" dstdir="$2" c
  [[ -d "$srcdir" ]] || { say skip "$dstdir (overlay has no $1)"; return; }
  if [[ -L "$dstdir" ]]; then
    if [[ $MODE == check ]]; then say stale "$dstdir (is a link; run ./install.sh to make it a real directory)"; drift=1; return; fi
    if [[ $MODE == uninstall ]]; then return; fi
    backup_move "$dstdir"; say unlinked "$dstdir (old directory link moved to $BACKUP)"
  fi
  [[ $MODE == check || $MODE == uninstall ]] || mkdir -p "$dstdir"
  for c in "$srcdir"/*/; do c="${c%/}"; ovl "$1/$(basename "$c")" "$dstdir/$(basename "$c")"; done
}

# agents_link <live path>: point a harness's instructions file straight at the shared $AGENTS_HOME/AGENTS.md.
# An old rendered copy (a real file) or a link that reaches it only through a chain is moved to $BACKUP first.
agents_link() {
  local src="$AGENTS_HOME/AGENTS.md" dst="$1"
  if [[ $MODE != check && $MODE != uninstall && -e "$src" ]]; then
    if [[ -f "$dst" && ! -L "$dst" ]]; then
      backup_move "$dst"; say migrated "$dst (old rendered copy moved to $BACKUP)"
    elif [[ -L "$dst" && "$(readlink "$dst")" != "$src" ]]; then
      backup_move "$dst"; say relinked "$dst (was -> $(readlink "$BACKUP/${dst#"$HOME"/}" 2>/dev/null || echo '?'))"
    fi
  fi
  do_link "$src" "$dst"
}

# ------------------------------------------------------------------ the entries
# Shared instructions: rendered once to $AGENTS_HOME/AGENTS.md (AGENTS_DIR redirects), then linked into each
# harness: pi, agy, and Codex if ~/.codex exists. Claude Code @imports it from claude/CLAUDE.md in the overlay.
agents_extra=(); for f in "$OVERLAY"/AGENTS.d/*.md; do [[ -f "$f" ]] && agents_extra+=("$f"); done
do_render file "$REPO/AGENTS.md" "$AGENTS_HOME/AGENTS.md" ${agents_extra[@]+"${agents_extra[@]}"}
agents_link "$PI_DIR/AGENTS.md"
agents_link "$HOME/.gemini/AGENTS.md"
if [[ -d "$HOME/.codex" ]]; then agents_link "$HOME/.codex/AGENTS.md"; fi

# ------------------------------------------------------------------ one skills home
# pi_package_skills <package skills dir>: link each skill of a pi git package into $SKILLS_HOME, so package updates flow through.
# (pi dedupes by real path, so it does not load these twice: once from the package and once from here.)
pi_package_skills() {
  local d="$1" c
  if [[ ! -d "$d" ]]; then say skip "$d (pi package not installed; run pi once, then re-run ./install.sh)"; return; fi
  for c in "$d"/*/; do c="${c%/}"; if [[ -f "$c/SKILL.md" ]]; then do_link "$c" "$SKILLS_HOME/$(basename "$c")"; fi; done
}
# shared_skills_dir: ~/.claude/skills is one link to $SKILLS_HOME. An old folder is moved to the backup first, but only when
# every skill in it also exists in $SKILLS_HOME (otherwise it would hide a skill that lives nowhere else).
shared_skills_dir() {
  local dst="$HOME/.claude/skills" e missing=""
  if is_ours "$dst" "$SKILLS_HOME"; then say ok "$dst"; return; fi
  if [[ $MODE == uninstall ]]; then return; fi
  if [[ $MODE == check ]]; then
    if [[ -L "$dst" ]]; then say other "$dst -> $(readlink "$dst")"; elif [[ -e "$dst" ]]; then say stale "$dst (real folder; run ./install.sh to link it to $SKILLS_HOME)"; else say absent "$dst"; fi
    drift=1; return
  fi
  if [[ -d "$dst" ]]; then
    for e in "$dst"/*; do [[ -e "$e" || -L "$e" ]] || continue; [[ -e "$SKILLS_HOME/$(basename "$e")" ]] || missing+=" $(basename "$e")"; done
    if [[ -n $missing && $MODE != force ]]; then
      say REFUSE "$dst has skills that are not in $SKILLS_HOME:$missing. Add them there (or re-run with --force; the old folder is backed up)"
      drift=1; return
    fi
  fi
  mkdir -p "$(dirname "$dst")"
  if [[ -e "$dst" || -L "$dst" ]]; then backup_move "$dst"; ln -s "$SKILLS_HOME" "$dst"; say linked "$dst -> $SKILLS_HOME (old one moved to $BACKUP)"
  else ln -s "$SKILLS_HOME" "$dst"; say linked "$dst -> $SKILLS_HOME"; fi
}
# retire_pi_skill <name>: pi reads $SKILLS_HOME too, so drop the copy in $PI_DIR/skills (it would be a duplicate).
# Only a link or an identical copy goes (to the backup), and only once $SKILLS_HOME has the skill.
retire_pi_skill() {
  local n="$1" old="$PI_DIR/skills/$1" new="$SKILLS_HOME/$1"
  if [[ $MODE == uninstall ]]; then return; fi
  if [[ ! -e "$old" && ! -L "$old" ]]; then return; fi
  if [[ $MODE == check ]]; then say stale "$old (duplicate of $new; run ./install.sh to retire it)"; drift=1; return; fi
  if [[ ! -e "$new" ]]; then say skip "$old (not in $SKILLS_HOME, kept)"; return; fi
  if [[ -L "$old" || $MODE == force ]] || same "$old" "$new"; then backup_move "$old"; say retired "$old (moved to $BACKUP; $new replaces it)"
  else say REFUSE "$old differs from $new. Compare: diff -r $old $new ; or re-run with --force"; drift=1; fi
}

# pi (under $PI_DIR; PI_AGENT_DIR redirects)
ovl models.json "$PI_DIR/models.json"
ovl settings.json "$PI_DIR/settings.json"
ovl hub/archived-worktrees.txt "$PI_DIR/hub/archived-worktrees.txt"
ovl notes "$PI_DIR/notes"
core prompts/hub.md "$PI_DIR/prompts/hub.md"
core prompts/hub.md "$HOME/.claude/commands/hub.md"   # same prompt as a Claude Code /hub command
core prompts/tidy.md "$PI_DIR/prompts/tidy.md"
core extensions/notes.ts "$PI_DIR/extensions/notes.ts"
ovl extensions/herdr-agent-state.ts "$PI_DIR/extensions/herdr-agent-state.ts"   # managed by herdr; snapshot kept in the overlay

# Claude Code. CLAUDE.md holds agent-sync's managed block; agent-sync writes through the link and never replaces it.
ovl claude/settings.json "$HOME/.claude/settings.json"
ovl claude/CLAUDE.md "$HOME/.claude/CLAUDE.md"
core claude/themes/pi-dark.json "$HOME/.claude/themes/pi-dark.json"
core claude/bin/pi-statusline.py "$HOME/.claude/bin/pi-statusline.py"

# Antigravity (agy)
ovl agy/settings.json "$HOME/.gemini/antigravity-cli/settings.json"
core agy/bin/pi-statusline.py "$HOME/.gemini/antigravity-cli/bin/pi-statusline.py"

# Herdr app: config only (no sockets, telemetry, data, view/window state). The generic mods written for this setup are in
# the core (herdr-mods/); Herdr's shipped mods, personal clones, themes and layouts live in the overlay.
ovl herdr-app/settings.json "$HOME/.config/herdr-app/settings.json"
ovl herdr-app/keys.json "$HOME/.config/herdr-app/keys.json"
core_children herdr-mods "$HOME/.config/herdr-app/mods"      # my own mods (generic, in the core)
ovl_children herdr-app/mods "$HOME/.config/herdr-app/mods"   # Herdr's shipped mods and personal clones
ovl herdr-app/themes "$HOME/.config/herdr-app/themes"
ovl herdr-app/layouts "$HOME/.config/herdr-app/layouts"
for f in hmd hmd-open hmd-view hmd-default-open; do
  core "herdr/md-viewer/bin/$f" "$HOME/.local/bin/$f"
done

# Skills: one home, ~/.agents/skills. pi and agy read it directly and ~/.claude/skills links to it. agent-swap/ owns delegate
# and plan-handoff. Third-party snapshots live in the overlay. Superpowers comes from pi's git package.
core skills/tidy "$SKILLS_HOME/tidy"
core skills/tla-spec-review "$SKILLS_HOME/tla-spec-review"
core skills/project-burndown "$SKILLS_HOME/project-burndown"
if grep -Eq '^LINEAR_WORKSPACE="?[^" #]' "$CONFIG"; then core skills/linear-project-graph "$SKILLS_HOME/linear-project-graph"
else say skip "linear-project-graph skill (LINEAR_WORKSPACE is empty in config.env)"; fi
ovl agents-skills/issue-graph "$SKILLS_HOME/issue-graph"
ovl agents-skills/herdr "$SKILLS_HOME/herdr"
ovl agents-skills/find-skills "$SKILLS_HOME/find-skills"
ovl agents-skills/gh-stack "$SKILLS_HOME/gh-stack"
pi_package_skills "$PI_DIR/git/github.com/obra/superpowers/skills"
for n in gh-stack linear-project-graph tidy project-burndown tla-spec-review; do retire_pi_skill "$n"; done
shared_skills_dir

# agent-swap and pi-config's own settings
ovl agent-swap/config.local.json "$HOME/.config/agent-swap/config.local.json"
ovl linear-projects.txt "$HOME/.config/pi-config/linear-projects.txt"
ovl config.env "$HOME/.config/pi-config/config.env"

if [[ $MODE == check ]]; then
  [[ $drift == 0 ]] && echo "All links ok." || echo "Drift found (see above)."
fi
exit $drift
