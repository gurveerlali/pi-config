#!/usr/bin/env bash
# Usage: ig-project.sh <name-substring|uuid> [extra issue-graph linear flags...]
# Captures a Linear project with issue-graph (read-only), writes HTML to
# ~/.issue-graph/out/<slug>/ and opens it. Optional themes: put clusters.json in that dir.
set -euo pipefail
q="${1:?usage: ig-project <name|uuid> [flags]}"; shift || true
# Project map: one "name|uuid" per line in ~/.config/pi-config/linear-projects.txt (personal; lives in the overlay).
MAP="${LINEAR_PROJECTS_FILE:-$HOME/.config/pi-config/linear-projects.txt}"
declare -a P=()
[[ -f "$MAP" ]] && while IFS= read -r line; do [[ -n "$line" && "$line" != \#* ]] && P+=("$line"); done < "$MAP"
id=""; slug=""
if [[ "$q" =~ ^[0-9a-f-]{36}$ ]]; then id="$q"; slug="$q"; else
  lq=$(echo "$q" | tr 'A-Z' 'a-z')
  for e in "${P[@]}"; do k="${e%%|*}"; [[ "$lq" == *"$k"* ]] && { id="${e##*|}"; slug="$k"; break; }; done
fi
[[ -n "$id" ]] || { echo "Unknown project '$q'. Pass a UUID or add it to $MAP" >&2; exit 2; }
slug=$(echo "$slug" | tr ' ' '-')
out="$HOME/.issue-graph/out/$slug"; mkdir -p "$out"
args=(--project "$id" --workspace {{LINEAR_WORKSPACE}} --max-nodes 1000 --max-pages 100 --github --html "$out/graph.html" --open)
[[ -f "$out/clusters.json" ]] && args+=(--clusters "$out/clusters.json")
echo "Capturing $slug -> $out/graph.html" >&2
env -u LINEAR_API_KEY -u LINEAR_ACCESS_TOKEN issue-graph linear "${args[@]}" "$@" >"$out/report.md" || [ $? -eq 1 ]  # exit 1 = partial coverage, still wrote output
echo "Done. Report: $out/report.md" >&2
