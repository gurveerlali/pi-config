"""Shared helpers for tidy's scripts: run commands, map Herdr spaces to the git repos behind them.

A repo is identified by `git rev-parse --git-common-dir`, so a space in any worktree (or the main checkout) resolves
to the same repo. Its GitHub slug comes from the `origin` remote. Only repos that have a space are ever returned.
"""
from concurrent.futures import ThreadPoolExecutor
import json, os, re, subprocess, threading

MAIN_REPO = "{{MAIN_REPO}}"                    # the one repo with ticket (ENG) and review (REV) naming
MAIN_ROOT = os.path.realpath(os.path.expanduser("{{REPO_ROOT}}"))
BRANCH_PREFIX = "{{BRANCH_PREFIX}}"
# PR-space name prefix per repo, by repo directory name. Default is the directory name itself, e.g. `pi-config57`.
# The main repo's PR spaces are bare numbers. Add an entry here to shorten a long repo name.
PREFIX_OVERRIDE = {"pi-extensions": "pi-ext"}


def run(*a, cwd=None):
    r = subprocess.run(a, capture_output=True, text=True, cwd=cwd)
    return r.returncode, (r.stdout + r.stderr).strip()


def out(*a):
    r = subprocess.run(a, capture_output=True, text=True)
    return r.stdout.strip()


def real(p):
    return os.path.realpath(os.path.expanduser(p))


def spaces():
    return json.loads(out("herdr-app", "ls") or "{}").get("spaces", [])


def terminals(s):
    return [x["terminal"] for t in s["tabs"] for x in t["terminals"] if x.get("terminal")]


def slug_of(root):
    url = out("git", "-C", root, "remote", "get-url", "origin")
    m = re.search(r"github\.com[:/]([^/\s]+/[^/\s]+?)(?:\.git)?/?$", url)
    return m.group(1) if m else None


class Repo:
    def __init__(self, common):
        # Normal repos: common dir is <root>/.git. Bare or odd layouts: the common dir itself is the "root".
        self.root = os.path.dirname(common) if os.path.basename(common) == ".git" else common
        self.name = os.path.basename(self.root)
        self.slug = slug_of(self.root)
        self.is_main = self.slug == MAIN_REPO
        self.prefix = "" if self.is_main else PREFIX_OVERRIDE.get(self.name, self.name)
        d = out("git", "-C", self.root, "symbolic-ref", "--short", "refs/remotes/origin/HEAD")
        self.default_branch = d.split("/", 1)[-1] if d else "main"
        self._worktrees = None

    def worktrees(self):
        """[{path, branch}] from `git worktree list`; the first entry is the main checkout."""
        if self._worktrees is not None:
            return self._worktrees
        res = []
        for blk in out("git", "-C", self.root, "worktree", "list", "--porcelain").split("\n\n"):
            d = dict(l.split(" ", 1) for l in blk.splitlines() if " " in l)
            if "worktree" in d:
                res.append({"path": d["worktree"], "branch": d.get("branch", "").replace("refs/heads/", "") or None})
        self._worktrees = res
        return res

    def is_main_checkout(self, path):
        return real(path) == real(self.root)

    def pr_name(self, num):
        return f"{self.prefix}{num}"


_cache = {}
_cache_lock = threading.Lock()


def repo_for(folder):
    """The Repo behind a folder, or None if it is missing or not in a git repo. One Repo object per repo."""
    if not folder or not os.path.isdir(folder):
        return None
    rc, common = run("git", "-C", folder, "rev-parse", "--path-format=absolute", "--git-common-dir")
    if rc or not common:
        return None
    common = real(common)
    with _cache_lock:
        if common not in _cache:
            _cache[common] = Repo(common)
        return _cache[common]


def batch_repo_prs(slug, numbers=(), branches=()):
    """Fetch PRs by number and by headRefName in one aliased GraphQL query per repo (chunked by 40).

    Returns (by_number, by_branch) where:
      - by_number: {int: {number, state, headRefOid}}
      - by_branch: {str: [{number, state, headRefOid}, ...]} sorted newest-first
    """
    nums = sorted({int(n) for n in numbers if n})
    brs = sorted({b for b in branches if b and b not in ("main", "master")})
    if not slug or "/" not in slug or (not nums and not brs):
        return {}, {}
    owner, name = slug.split("/", 1)
    by_num, by_br = {}, {}
    # Build (alias, kind, key, graphql_field) items and chunk to stay well under GraphQL limits.
    items = [
        (f"p{n}", "num", n, f"p{n}: pullRequest(number: {n}) {{ number state headRefOid }}")
        for n in nums
    ] + [
        (
            f"b{i}",
            "br",
            b,
            f"b{i}: pullRequests(headRefName: {json.dumps(b)}, states: [OPEN, MERGED, CLOSED], last: 5) {{ nodes {{ number state headRefOid }} }}",
        )
        for i, b in enumerate(brs)
    ]

    missing_nums, missing_brs = [], []
    for i in range(0, len(items), 40):
        chunk = items[i:i + 40]
        body = " ".join(field for _, _, _, field in chunk)
        q = f'query {{ repository(owner: {json.dumps(owner)}, name: {json.dumps(name)}) {{ {body} }} }}'
        rc, raw = run("gh", "api", "graphql", "-f", f"query={q}")
        repo_data = None
        if rc == 0:
            try:
                repo_data = (json.loads(raw).get("data") or {}).get("repository")
            except Exception:
                repo_data = None
        if repo_data is not None:
            for alias, kind, key, _ in chunk:
                val = repo_data.get(alias)
                if kind == "num":
                    if val:
                        by_num[key] = val
                else:
                    nodes = (val or {}).get("nodes") or []
                    if nodes:
                        nodes.sort(key=lambda x: x["number"], reverse=True)
                        by_br[key] = nodes
        else:
            for _, kind, key, _ in chunk:
                if kind == "num":
                    missing_nums.append(key)
                else:
                    missing_brs.append(key)

    # Parallel fallback only if GraphQL failed on a chunk.
    if missing_nums:
        def _one_num(n):
            return n, json.loads(out("gh", "pr", "view", str(n), "--repo", slug, "--json", "number,state,headRefOid") or "null")
        with ThreadPoolExecutor(max_workers=min(8, len(missing_nums))) as pool:
            for n, pr in pool.map(_one_num, missing_nums):
                if pr:
                    by_num[n] = pr
    if missing_brs:
        def _one_br(b):
            l = json.loads(out("gh", "pr", "list", "--repo", slug, "--head", b, "--state", "all", "--json", "number,state,headRefOid") or "[]")
            l.sort(key=lambda x: x["number"], reverse=True)
            return b, l
        with ThreadPoolExecutor(max_workers=min(8, len(missing_brs))) as pool:
            for b, prs in pool.map(_one_br, missing_brs):
                if prs:
                    by_br[b] = prs
    return by_num, by_br


def batch_hc_get(term_ids):
    """Fetch {terminal_id: hc_get_dict} in parallel."""
    tids = sorted({t for t in term_ids if t})
    if not tids:
        return {}
    def _one(t):
        try:
            return t, json.loads(out("hc", "get", t) or "{}")
        except Exception:
            return t, {}
    with ThreadPoolExecutor(max_workers=min(12, len(tids))) as pool:
        return dict(pool.map(_one, tids))
