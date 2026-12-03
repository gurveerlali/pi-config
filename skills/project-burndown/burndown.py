#!/usr/bin/env python3
"""Burndown section for a project hub's Linear board ticket.

Usage: burndown.py <config.json> [--today YYYY-MM-DD] [--out FILE]

Config (JSON; relative paths resolve against the config's folder):
  board        board ticket id, e.g. ENG-123            (informational)
  project      Linear project name                       (informational)
  title        what the target date is, e.g. "Demo 1"
  start        first day of the chart, YYYY-MM-DD (scope is clamped to it)
  target       last day / ideal line reaches 0, YYYY-MM-DD
  repo         GitHub owner/name used to look up PR merge dates
  hub_name     name used in "Refreshed by the <hub_name> hub"
  data         data file, default data.json
  lane_label   noun for the board's tables, default "lane tables"

Data file: {"fetched_at": ..., "tickets": [{"id","lane","pr"|null,"created","state"}]}
Done = merge date of the ticket's PR (gh); if there is no merged PR and Linear
says Done/Canceled, done = today. Prints the markdown section to stdout."""
import argparse, json, subprocess, sys, datetime as dt, os

ap = argparse.ArgumentParser()
ap.add_argument("config")
ap.add_argument("--today")
ap.add_argument("--out")
a = ap.parse_args()
cfgp = os.path.abspath(a.config)
cfg = json.load(open(cfgp))
base = os.path.dirname(cfgp)
d = json.load(open(os.path.join(base, cfg.get("data", "data.json"))))
START = dt.date.fromisoformat(cfg["start"]); END = dt.date.fromisoformat(cfg["target"])
today = dt.date.fromisoformat(a.today) if a.today else dt.date.today()
if END <= START: sys.exit("target must be after start")

merged = {}
for pr in sorted({t["pr"] for t in d["tickets"] if t["pr"]}):
    r = subprocess.run(["gh", "pr", "view", str(pr), "--repo", cfg["repo"], "--json", "mergedAt"], capture_output=True, text=True)
    if r.returncode != 0:
        sys.exit(f"gh pr view {pr} failed: {r.stderr.strip()}")
    m = json.loads(r.stdout or "{}").get("mergedAt")
    if m: merged[pr] = dt.datetime.fromisoformat(m.replace("Z", "+00:00")).astimezone().date()  # local day, like today

rows = []
for t in d["tickets"]:
    c = max(dt.date.fromisoformat(t["created"][:10]), START)
    done = merged.get(t["pr"]) if t["pr"] else None
    if done is None and t["state"] in ("Done", "Canceled"): done = today
    rows.append((t, c, done))
days = [START + dt.timedelta(n) for n in range((END - START).days + 1)]
scope = {x: sum(1 for t, c, _ in rows if c <= x) for x in days}
rem = {x: sum(1 for t, c, dn in rows if c <= x and not (dn and dn <= x)) for x in days if x <= today}
s0 = scope[START]; n = len(days) - 1
ideal = {x: s0 * (1 - i / n) for i, x in enumerate(days)}
WD = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun']
lines = ["            █ open, on pace   ░ open, behind ideal   ┆ ideal   │ scope (1 char = 1 ticket)"]
width = max(scope.values()) + 1
for x in days:
    lab = f"{WD[x.weekday()]} {x.strftime('%b')} {x.day:>2}"
    cells = [" "] * width
    ip = round(ideal[x])
    if x in rem:
        for k in range(rem[x]): cells[k] = "█" if k < ip else "░"
    if ip < width: cells[ip] = "┆" if cells[ip] == " " else cells[ip]
    sp = scope[x]
    if sp < width and cells[sp] == " ": cells[sp] = "│"
    bar = "".join(cells).rstrip()
    if x in rem:
        gap = rem[x] - ip
        tail = f"  {rem[x]:>2} left" + (f"  ({gap:+d} vs ideal)" if gap else "  (on ideal)")
    else:
        tail = f"      ideal {ip}"
    mark = "  ◀ today" if x == today else ""
    lines.append(f"{lab}  {bar.ljust(width)}{tail}{mark}")
cur = rem.get(today, list(rem.values())[-1] if rem else s0)
done_n = sum(1 for t, c, dn in rows if dn and dn <= today)
withpr = sum(1 for t, c, dn in rows if t["pr"] and not dn)
nopr = sum(1 for t, c, dn in rows if not t["pr"] and not dn)
lanes = {}
for t, c, dn in rows:
    L = lanes.setdefault(t["lane"], [0, 0]); L[0] += 1; L[1] += 1 if dn and dn <= today else 0
tgt = f"{WD[END.weekday()]} {END.month}/{END.day}"
out = ["## Burndown", "",
 f"Tickets on this board's {cfg.get('lane_label','lane tables')}, {cfg['title']} {tgt}. A ticket is done when its PR merges (folded tickets count with their host PR). Each row is a day: the bar is tickets still open (█ within the ideal pace, ░ the part behind it), ┆ marks the ideal pace (from the {s0} tickets in scope on {START.month}/{START.day} to 0 on {END.month}/{END.day}) and │ marks total scope as tickets were added. Refreshed by the {cfg['hub_name']} hub; last refresh {today.isoformat()}.",
 "", "```", *lines, "```", "",
 f"**Today ({today.month}/{today.day}):** {done_n} of {len(rows)} done, {cur} remaining ({withpr} with an open PR, {nopr} not started). Ideal today: {round(ideal.get(today,0))} remaining. By lane, done/total: " + ", ".join(f"{k} {v[1]}/{v[0]}" for k, v in sorted(lanes.items())) + "."]
text = "\n".join(out) + "\n"
if a.out: open(a.out, "w").write(text)
else: sys.stdout.write(text)
