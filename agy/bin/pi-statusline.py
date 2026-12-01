#!/usr/bin/env python3
"""Antigravity (agy) status line styled like pi's footer. Same look as claude/bin/pi-statusline.py.
Line 1: ~/path (branch)
Line 2: ↑in ↓out Rcache Wcache ctx%/window  model • effort
agy pipes no cost, so the $cost field is left out."""
import json, os, re, subprocess, sys

d = json.load(sys.stdin)
HOME = os.path.expanduser("~")
DIM, VIOLET, YELLOW, RED, RESET = "\033[38;2;132;137;150m", "\033[38;2;167;152;215m", "\033[38;2;214;205;74m", "\033[38;2;238;133;113m", "\033[0m"

def k(n):
    n = n or 0
    if n >= 1_000_000: return f"{n/1_000_000:.1f}M"
    if n >= 1_000: return f"{n/1_000:.1f}k" if n < 10_000 else f"{round(n/1000)}k"
    return str(n)

cwd = (d.get("workspace") or {}).get("current_dir") or d.get("cwd") or ""
path = "~" + cwd[len(HOME):] if cwd.startswith(HOME) else cwd
try:
    branch = subprocess.run(["git", "-C", cwd, "branch", "--show-current"], capture_output=True, text=True, timeout=1).stdout.strip()
except Exception:
    branch = ""
line1 = f"{DIM}{path}{f' ({branch})' if branch else ''}{RESET}"

cw = d.get("context_window") or {}
cu = cw.get("current_usage") or {}
cost = (d.get("cost") or {}).get("total_cost_usd")
pct = cw.get("used_percentage")
size = cw.get("context_window_size")
parts = [f"↑{k(cw.get('total_input_tokens'))}", f"↓{k(cw.get('total_output_tokens'))}"]
if cu.get("cache_read_input_tokens"): parts.append(f"R{k(cu['cache_read_input_tokens'])}")
if cu.get("cache_creation_input_tokens"): parts.append(f"W{k(cu['cache_creation_input_tokens'])}")
if cost is not None: parts.append(f"${cost:.3f}")
if pct is not None:
    col = RED if pct >= 90 else YELLOW if pct >= 70 else DIM
    ctx = f"{col}{pct:.1f}%/{k(size)}{DIM}" if isinstance(pct, (int, float)) else ""
    parts.append(ctx)
left = DIM + " ".join(parts) + RESET

m = d.get("model") or {}
model = m.get("display_name") or m.get("id") or ""
effort = m.get("effort") or (d.get("effort") or {}).get("level")
model = re.sub(r"\s*\([^)]*\)\s*$", "", model)   # "Gemini 4 Carbon (Medium)" -> "Gemini 4 Carbon"
right = f"{VIOLET}{model}{RESET}" + (f"{DIM} • {effort}{RESET}" if effort else "")
print(line1)
print(f"{left}  {right}")
