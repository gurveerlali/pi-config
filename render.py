#!/usr/bin/env python3
"""render.py: fill {{KEY}} placeholders from the overlay's config.env.

  render.py --config config.env file SRC DST [--append EXTRA ...]   render one file (EXTRA files are appended first)
  render.py --config config.env tree SRC DST                         render a directory tree (text files only)
  render.py --config config.env needs SRC                            exit 0 if SRC (file or tree) contains a placeholder

Built-in keys: HOME, REPO_NAME (basename of REPO_ROOT), REPO_DIR (REPO_ROOT without the leading "~/").
A placeholder with no matching key is an error, never silently left in the output (an empty value renders as empty).
"""
import os, re, sys, shutil, argparse

PH = re.compile(r"\{\{([A-Z][A-Z0-9_]*)\}\}")
TEXT_EXT = {".md", ".py", ".ts", ".js", ".mjs", ".sh", ".json", ".txt", ".zsh", ".toml", ".yml", ".yaml", ""}

def load(path):
    cfg = {}
    for line in open(path):
        line = line.strip()
        if not line or line.startswith("#"): continue
        m = re.match(r'^([A-Z][A-Z0-9_]*)=(?:"([^"]*)"|\'([^\']*)\'|([^\s#]*))', line)
        if m: cfg[m.group(1)] = next(g for g in m.groups()[1:] if g is not None)
    cfg["HOME"] = os.path.expanduser("~")
    root = cfg.get("REPO_ROOT", "")
    if root:
        cfg["REPO_NAME"] = os.path.basename(root.rstrip("/"))
        cfg["REPO_DIR"] = root[2:] if root.startswith("~/") else root
    return cfg

def is_text(p):
    if os.path.splitext(p)[1].lower() not in TEXT_EXT: return False
    try: open(p, encoding="utf-8").read(); return True
    except (UnicodeDecodeError, OSError): return False

def fill(text, cfg, where):
    def rep(m):
        k = m.group(1)
        if k not in cfg: sys.exit(f"render.py: {{{{{k}}}}} in {where} is not set in config.env")
        return cfg[k]
    return PH.sub(rep, text)

def render_file(src, dst, cfg, extra=()):
    text = open(src, encoding="utf-8").read()
    for e in extra: text += open(e, encoding="utf-8").read()
    os.makedirs(os.path.dirname(dst) or ".", exist_ok=True)
    open(dst, "w", encoding="utf-8").write(fill(text, cfg, src))
    shutil.copymode(src, dst)

def render_tree(src, dst, cfg):
    for root, dirs, files in os.walk(src):
        dirs[:] = [d for d in dirs if d not in (".git", "__pycache__")]
        rel = os.path.relpath(root, src)
        os.makedirs(os.path.join(dst, rel), exist_ok=True)
        for f in files:
            s, d = os.path.join(root, f), os.path.join(dst, rel, f)
            if is_text(s): render_file(s, d, cfg)
            else: shutil.copy2(s, d)

def needs(src):
    paths = [src] if os.path.isfile(src) else [os.path.join(r, f) for r, ds, fs in os.walk(src) for f in fs]
    return any(is_text(p) and PH.search(open(p, encoding="utf-8").read()) for p in paths)

ap = argparse.ArgumentParser()
ap.add_argument("--config")
ap.add_argument("mode", choices=["file", "tree", "needs"])
ap.add_argument("src"); ap.add_argument("dst", nargs="?")
ap.add_argument("--append", nargs="*", default=[])
a = ap.parse_args()
if a.mode == "needs": sys.exit(0 if needs(a.src) else 1)
if not a.config or not os.path.exists(a.config): sys.exit("render.py: --config config.env is required")
cfg = load(a.config)
(render_file(a.src, a.dst, cfg, a.append) if a.mode == "file" else render_tree(a.src, a.dst, cfg))
