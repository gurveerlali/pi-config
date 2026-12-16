"""tidy step 1b: remove worktrees whose PR merged or closed, for every repo that has a Herdr space.

  clean.py [--dry-run] [path-suffix ...]    suffixes are worktrees to ask about instead of removing
--dry-run changes nothing (it only runs read-only git/gh/hc/herdr-app commands and a fetch of the PR head).
A repo's main checkout cannot be removed by `git worktree remove`: its space is closed and the folder and branch stay.
"""
from concurrent.futures import ThreadPoolExecutor
import json, os, re, sys
from tidylib import *

args = sys.argv[1:]
DRY = "--dry-run" in args
SKIP = [a for a in args if not a.startswith("--")]
H = os.path.expanduser("~")
sh = out

spaces_ = spaces()
# Resolve repos across all spaces in parallel.
folders = [s.get("folder") for s in spaces_]
with ThreadPoolExecutor(max_workers=min(12, max(1, len(folders)))) as pool:
    resolved_repos = list(pool.map(repo_for, folders))

by_folder = {}   # realpath folder -> [(space id, name, terminals)]
repos = {}       # repo root -> Repo (only repos that have a space)
for s, r in zip(spaces_, resolved_repos):
    f = s.get("folder")
    if not f:
        continue
    if r is None:
        print("NOTGIT", s["name"], f.replace(H, "~"), "(not a git repo; left alone)")
        continue
    repos[r.root] = r
    by_folder.setdefault(real(f), []).append((s["id"], s["name"], terminals(s)))


def review_pr_num(r, w):
    if not r.is_main:
        return None
    p, b = w["path"], w["branch"]
    m = re.match(rf"{BRANCH_PREFIX}/review-[^/]+-pr(\d+)", b or "") or re.search(r"-pr(\d+)$", p)
    return int(m.group(1)) if m else None


# Pre-fetch worktrees and batch GitHub PR lookups per repo in parallel.
def _load_repo_prs(r):
    wts = r.worktrees()
    if not r.slug:
        return wts, {}, {}
    pr_nums = []
    branches = []
    for w in wts:
        p, b = w["path"], w["branch"]
        main_co = r.is_main_checkout(p)
        if main_co and r.is_main:
            continue
        if main_co and (not b or b in (r.default_branch, "main", "master")):
            continue
        n = review_pr_num(r, w)
        if n is not None:
            pr_nums.append(n)
        elif b and b not in (r.default_branch, "main", "master"):
            branches.append(b)
    by_num, by_br = batch_repo_prs(r.slug, pr_nums, branches)
    return wts, by_num, by_br


repo_list = list(repos.values())
with ThreadPoolExecutor(max_workers=min(6, max(1, len(repo_list)))) as pool:
    repo_data = dict(zip([r.root for r in repo_list], pool.map(_load_repo_prs, repo_list)))

# Collect terminals of candidate spaces whose PR is merged/closed so we can batch `hc get`.
cand_terms = set()
for r in repo_list:
    wts, by_num, by_br = repo_data[r.root]
    for w in wts:
        p, b = w["path"], w["branch"]
        main_co = r.is_main_checkout(p)
        if main_co and r.is_main:
            continue
        if main_co and (not b or b in (r.default_branch, "main", "master")):
            continue
        n = review_pr_num(r, w)
        pr = by_num.get(n) if n is not None else ((by_br.get(b) or [None])[0] if b else None)
        if not pr or pr["state"] == "OPEN":
            continue
        if any(p.endswith(x) for x in SKIP):
            continue
        for x in by_folder.get(real(p), []):
            cand_terms.update(x[2])

hc_info = batch_hc_get(cand_terms)

for r in repo_list:
    wts, by_num, by_br = repo_data[r.root]
    for w in wts:
        p, b = w["path"], w["branch"]
        main_co = r.is_main_checkout(p)
        if main_co and r.is_main:
            continue                                   # never touch the hub's own checkout
        if main_co and (not b or b in (r.default_branch, "main", "master")):
            continue                                   # a default branch has no PR of its own
        n = review_pr_num(r, w)
        pr = by_num.get(n) if n is not None else ((by_br.get(b) or [None])[0] if b else None)
        if not pr or pr["state"] == "OPEN":
            continue
        sp = by_folder.get(real(p), [])
        name = ",".join(x[1] for x in sp) or "-"
        tag = f"{r.name} #{pr['number']} {'merged' if pr['state'] == 'MERGED' else 'closed, not merged'}"
        shown = p.replace(H, "~")
        if any(p.endswith(x) for x in SKIP):
            print("ASK", name, shown, tag)
            continue
        ag = [(hc_info.get(t, {}).get("status") or {}).get("state") for x in sp for t in x[2]]
        if "working" in ag:
            print("KEEP working", name, shown, tag)
            continue
        if main_co:
            # Nothing is removed, so nothing needs stashing; only the space goes.
            dirty = " (has uncommitted changes)" if sh("git", "-C", p, "status", "--porcelain") else ""
            if not sp:
                continue
            if not DRY:
                for x in sp:
                    run("herdr-app", "do", "space.close", "--id", x[0], "--confirmed", "true")
            print("WOULD CLOSE SPACE" if DRY else "CLOSED SPACE", name, shown, tag, f"; main checkout kept, branch {b} kept{dirty}")
            continue
        notes = []
        if sh("git", "-C", p, "status", "--porcelain"):
            msg = f"tidy: {p} {b} #{pr['number']}"
            if DRY:
                notes.append(f"would stash '{msg}'")
            else:
                c, o = run("git", "-C", p, "stash", "push", "--include-untracked", "-m", msg)
                if c:
                    print("KEEP stash failed", p, o)
                    continue
                notes.append(f"stashed '{msg}'")
        head = pr["headRefOid"]
        run("git", "-C", r.root, "fetch", "-q", "origin", head)
        landed = run("git", "-C", p, "merge-base", "--is-ancestor", "HEAD", head)[0] == 0 or all(
            l.startswith("-") for l in sh("git", "-C", p, "cherry", head, "HEAD").splitlines() if l.strip())
        sha = sh("git", "-C", p, "rev-parse", "--short", "HEAD")
        if not landed:
            notes.append(f"unlanded tip {sha}")
        if DRY:
            print("WOULD REMOVE", name, shown, tag, "; ".join(notes))
            continue
        for x in sp:
            run("herdr-app", "do", "space.close", "--id", x[0], "--confirmed", "true")
        c, o = run("git", "-C", r.root, "worktree", "remove", p)
        if c:
            print("FAILED", p, o)
            continue
        if b and run("git", "-C", r.root, "branch", "-d", b)[0]:
            run("git", "-C", r.root, "branch", "-D", b)
        print("REMOVED", name, shown, tag, "; ".join(notes))
    if not DRY:
        run("git", "-C", r.root, "worktree", "prune")
