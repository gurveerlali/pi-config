import json,subprocess,re,os,sys
SKIP=sys.argv[1:]
def run(c): r=subprocess.run(c,shell=True,capture_output=True,text=True); return r.returncode,(r.stdout+r.stderr).strip()
def sh(c): return run(c)[1]
H=os.path.expanduser("~")
wts=[];cur=None
for l in sh("git -C {{REPO_ROOT}} worktree list --porcelain").splitlines():
    if l.startswith("worktree "): cur={"path":l[9:],"branch":None}; wts.append(cur)
    elif l.startswith("branch "): cur["branch"]=l[7:].replace("refs/heads/","")
ls=json.loads(sh("herdr-app ls"))
sp={os.path.realpath(s["folder"]):(s["id"],s["name"],[x["terminal"] for t in s["tabs"] for x in t["terminals"] if x.get("terminal")]) for s in ls["spaces"] if s.get("folder")}
for w in wts:
    p=w["path"]; b=w["branch"]
    if os.path.realpath(p)==os.path.realpath(os.path.expanduser("{{REPO_ROOT}}")): continue
    m=re.match(r"{{BRANCH_PREFIX}}/review-[^/]+-pr(\d+)",b or "") or re.search(r"-pr(\d+)$",p)
    if m: pr=json.loads(sh(f"gh pr view {m.group(1)} --json number,state,headRefOid") or "null")
    elif b:
        l=json.loads(sh(f"gh pr list --head '{b}' --state all --json number,state,headRefOid") or "[]"); pr=max(l,key=lambda x:x["number"]) if l else None
    else: pr=None
    if not pr or pr["state"]=="OPEN": continue
    s=sp.get(os.path.realpath(p)); name=s[1] if s else "-"
    tag=f"#{pr['number']} {'merged' if pr['state']=='MERGED' else 'closed, not merged'}"
    if any(p.endswith(x) for x in SKIP): print("ASK",name,p.replace(H,"~"),tag); continue
    ag=[(json.loads(sh(f"hc get {t}") or "{}").get("status") or {}).get("state") for t in (s[2] if s else [])]
    if "working" in ag: print("KEEP working",name,p.replace(H,"~"),tag); continue
    notes=[]
    if sh(f"git -C '{p}' status --porcelain"):
        c,o=run(f"git -C '{p}' stash push --include-untracked -m 'tidy: {p} {b} #{pr['number']}'")
        if c: print("KEEP stash failed",p,o); continue
        notes.append(f"stashed 'tidy: {p} {b} #{pr['number']}'")
    head=pr["headRefOid"]; run(f"git -C {{REPO_ROOT}} fetch -q origin {head}")
    landed=run(f"git -C '{p}' merge-base --is-ancestor HEAD {head}")[0]==0 or all(l.startswith("-") for l in sh(f"git -C '{p}' cherry {head} HEAD").splitlines() if l.strip())
    sha=sh(f"git -C '{p}' rev-parse --short HEAD")
    if s: run(f"herdr-app do space.close --id {s[0]} --confirmed true")
    c,o=run(f"git -C {{REPO_ROOT}} worktree remove '{p}'")
    if c: print("FAILED",p,o); continue
    if b and run(f"git -C {{REPO_ROOT}} branch -d '{b}'")[0]: run(f"git -C {{REPO_ROOT}} branch -D '{b}'")
    if not landed: notes.append(f"unlanded tip {sha}")
    print("REMOVED",name,p.replace(H,"~"),tag,"; ".join(notes))
run("git -C {{REPO_ROOT}} worktree prune")
