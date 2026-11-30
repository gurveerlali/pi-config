import json,subprocess,os,re
def sh(*a): r=subprocess.run(a,capture_output=True,text=True); return r.stdout.strip(), r.returncode
H=os.path.expanduser('{{REPO_ROOT}}')
arch=[l.strip() for l in open(os.path.expanduser('~/.pi/agent/hub/archived-worktrees.txt')) if l.strip()]
spaces=json.loads(sh('herdr-app','ls')[0])['spaces']
wts={}
for blk in sh('git','-C',H,'worktree','list','--porcelain')[0].split('\n\n'):
    d=dict(l.split(' ',1) for l in blk.splitlines() if ' ' in l); wts[d['worktree']]=d.get('branch','').replace('refs/heads/','')
res=[]
for s in spaces:
    f=s['folder']; terms=[x['terminal'] for t in s['tabs'] for x in t['terminals'] if x['terminal']]
    r=dict(id=s['id'],name=s['name'],folder=f,terms=terms)
    if f==H and s['name']=='{{REPO_NAME}}': r.update(kind='hub',target='{{REPO_NAME}}')
    elif f in arch: r.update(kind='ARC',target=s['name'])
    elif not os.path.isdir(f): r.update(kind='SKIP',why='folder gone')
    else:
        br,rc=sh('git','-C',f,'branch','--show-current')
        if (rc!=0 or not br) and f.startswith(H): r.update(kind="SKIP",why="git unreadable or detached HEAD (mid-rebase?)")
        else:
            m=re.match(r'{{BRANCH_PREFIX}}/review-(.+)-pr(\d+)$',br or '')
            if m:
                login=re.sub(r'[^a-z0-9_-]','',m.group(1).lower()); r.update(kind='REV',num=int(m.group(2)),target=f'{login}{m.group(2)}')
            else:
                prs=[]
                if br:
                    prs=json.loads(sh('gh','pr','list','--head',br,'--state','all','--json','number,state','--repo','{{MAIN_REPO}}')[0] or '[]')
                    prs=[p for p in prs if p['state'] in('OPEN','MERGED')]
                if prs: r.update(kind='PR',num=prs[0]['number'],target=str(prs[0]['number']))
                else:
                    m=re.match(r'{{BRANCH_PREFIX}}/[a-z]+-(\d+)',br or '')
                    if m: r.update(kind='ENG',num=int(m.group(1)),target=m.group(1))
                    else:
                        if s['name'].startswith('task-') or not re.fullmatch(r'\d+|[a-z0-9_-]*\d{3,}',s['name']): t=s['name']
                        else:
                            m=re.match(r'{{BRANCH_PREFIX}}/task-(.+)',br or ''); t='task-'+(m.group(1) if m else re.sub(r'^{{REPO_NAME}}-(task-)?','',os.path.basename(f.rstrip('/'))))
                        r.update(kind='TSK',target=t)
    L={t:(json.loads(sh('hc','get',t)[0] or '{}').get('labels') or {}) for t in terms}
    r['labels']={t:l.get('herdr.kind') for t,l in L.items()}
    g=next((l.get('herdr.group') for l in L.values() if l.get('herdr.group')),None)
    if g and g==s['name']: r['group']='parent'
    elif g: r['group']='member:'+g
    res.append(r)
log=[]
for r in res:
    if r.get('group')=='parent': log.append(f"group parent {r['name']} left alone"); continue
    if r['kind'] in('hub','ARC','SKIP'):
        if r['kind']=='ARC' and not any(r['labels'].values()): log.append(f"ARC {r['name']} has no tag (left alone)")
        continue
    if r['name']!=r['target']:
        sh('herdr-app','do','space.rename',json.dumps({"id":r['id'],"name":r['target']})); log.append(f"rename {r['name']} -> {r['target']}")
    for t,l in r['labels'].items():
        if l!=r['kind']: sh('hc','label',t,f"herdr.kind={r['kind']}"); log.append(f"tag {r['target']} {t}: {l} -> {r['kind']}")
rk={'hub':0,'PR':1,'ENG':2,'REV':3,'TSK':4,'ARC':5}
cur=[s['id'] for s in spaces]
tgt=[r for r in res if r['kind']!='SKIP' and not r.get('group')]
tgt.sort(key=lambda r:(rk[r['kind']], r.get('num',0) if r['kind'] in('PR','ENG','REV') else 0, r['target'] if r['kind']=='TSK' else '', cur.index(r['id']) if r['kind']=='ARC' else 0))
order=[r['id'] for r in tgt]; moves=0
for p in range(5):
    changed=False
    for i,sid in enumerate(order):
        allnow=[s['id'] for s in json.loads(sh('herdr-app','ls')[0])['spaces']]
        now=[x for x in allnow if x in order]
        if sid not in now or i>=len(now): continue
        if now.index(sid)!=i:
            sh('herdr-app','do','space.move',json.dumps({"id":sid,"index":allnow.index(now[i])+1})); changed=True; moves+=1
    now=[x for x in [s['id'] for s in json.loads(sh('herdr-app','ls')[0])['spaces']] if x in order]
    if now==order or not changed: break
# group members: sort within their group, directly under the parent
key=lambda r:(rk[r['kind']] if r['kind'] in rk else 9, r.get('num',0) if r['kind'] in('PR','ENG','REV') else 0, r['target'] if r['kind']=='TSK' else '')
parents={r['name']:r['id'] for r in res if r.get('group')=='parent'}
for gname,pid in parents.items():
    mem=[r for r in res if r.get('group')=='member:'+gname and r['kind']!='SKIP']
    mem.sort(key=key)
    for p2 in range(3):
        changed=False
        for i,r in enumerate(mem):
            allnow=[s['id'] for s in json.loads(sh('herdr-app','ls')[0])['spaces']]
            if pid not in allnow or r['id'] not in allnow: continue
            want=allnow.index(pid)+1+i
            if allnow.index(r['id'])!=want:
                sh('herdr-app','do','space.move',json.dumps({"id":r['id'],"index":want+1})); changed=True; moves+=1
        if not changed: break
    log.append(f"group {gname}: "+" ".join(r['target'] for r in mem))
names={r['id']:r['target'] for r in tgt}
final=json.loads(sh('herdr-app','ls')[0])['spaces']
now=[s['id'] for s in final if s['id'] in order]
print("\n".join(log) or "no renames/retags")
print('passes',p+1,'moves',moves,'match',now==order)
if now!=order:
    print('target:'," ".join(names[i] for i in order)); print('actual:'," ".join(s['name'] for s in final if s['id'] in order))
for r in res:
    if r['kind']=='SKIP': print('SKIP',r['name'],r['folder'],r['why'])
inspace={s['folder'] for s in final}
for w,b in wts.items():
    if w!=H and w not in inspace and w not in arch: print('NOSPACE',w,b)

for r in res:
    if r.get('group'): print('GROUP',r['name'],r['group'])
