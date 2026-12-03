"""Shared helpers for tidy's scripts: run commands, map Herdr spaces to the git repos behind them.

A repo is identified by `git rev-parse --git-common-dir`, so a space in any worktree (or the main checkout) resolves
to the same repo. Its GitHub slug comes from the `origin` remote. Only repos that have a space are ever returned.
"""
import json, os, re, subprocess

MAIN_REPO = "{{MAIN_REPO}}"                    # the one repo with ticket (ENG) and review (REV) naming
MAIN_ROOT = os.path.realpath(os.path.expanduser("{{REPO_ROOT}}"))
BRANCH_PREFIX = "{{BRANCH_PREFIX}}"
# PR-space name prefix per repo, by repo directory name. Default is the directory name itself (`<repo>57`). The main
# repo's PR spaces are bare numbers. To shorten a long repo name, add {"<repo dir name>": "<prefix>"} to the personal
# overlay's hub/repo-prefixes.json (linked to ~/.pi/agent/hub/repo-prefixes.json by install.sh). Optional.
try:
    PREFIX_OVERRIDE = json.load(open(os.path.expanduser("~/.pi/agent/hub/repo-prefixes.json")))
except (OSError, ValueError):
    PREFIX_OVERRIDE = {}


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

    def worktrees(self):
        """[{path, branch}] from `git worktree list`; the first entry is the main checkout."""
        res = []
        for blk in out("git", "-C", self.root, "worktree", "list", "--porcelain").split("\n\n"):
            d = dict(l.split(" ", 1) for l in blk.splitlines() if " " in l)
            if "worktree" in d:
                res.append({"path": d["worktree"], "branch": d.get("branch", "").replace("refs/heads/", "") or None})
        return res

    def is_main_checkout(self, path):
        return real(path) == real(self.root)

    def pr_name(self, num):
        return f"{self.prefix}{num}"


_cache = {}


def repo_for(folder):
    """The Repo behind a folder, or None if it is missing or not in a git repo. One Repo object per repo."""
    if not folder or not os.path.isdir(folder):
        return None
    rc, common = run("git", "-C", folder, "rev-parse", "--path-format=absolute", "--git-common-dir")
    if rc or not common:
        return None
    common = real(common)
    if common not in _cache:
        _cache[common] = Repo(common)
    return _cache[common]
