"""tidy steps 2-5: classify, rename, tag and reorder the open Herdr spaces of every repo that has a space.

  retag_order.py [--dry-run]     --dry-run only reads; it prints the renames, tags and order it would apply
"""
import json, os, re, sys
from tidylib import *

DRY = "--dry-run" in sys.argv[1:]
H = MAIN_ROOT
arch = {real(l.strip()) for l in open(os.path.expanduser('~/.pi/agent/hub/archived-worktrees.txt')) if l.strip()}
spaces_ = spaces()
res = []
for s in spaces_:
    f = s['folder']; terms = terminals(s)
    r = dict(id=s['id'], name=s['name'], folder=f, terms=terms)
    repo = repo_for(f) if f and os.path.isdir(f) else None
    if f and real(f) == H and s['name'] == '{{REPO_NAME}}': r.update(kind='hub', target='{{REPO_NAME}}')
    elif f and real(f) in arch: r.update(kind='ARC', target=s['name'])
    elif not f or not os.path.isdir(f): r.update(kind='SKIP', why='folder gone')
    elif repo is None: r.update(kind='SKIP', why='not a git repo')
    else:
        r['repo'] = repo
        br, rc = out('git', '-C', f, 'branch', '--show-current'), run('git', '-C', f, 'rev-parse', '--git-dir')[0]
        if rc != 0 or not br: r.update(kind='SKIP', why='git unreadable or detached HEAD (mid-rebase?)')
        else:
            m = re.match(rf'{BRANCH_PREFIX}/review-(.+)-pr(\d+)$', br) if repo.is_main else None
            if m:
                login = re.sub(r'[^a-z0-9_-]', '', m.group(1).lower()); r.update(kind='REV', num=int(m.group(2)), target=f'{login}{m.group(2)}')
            else:
                prs = []
                if repo.slug:
                    prs = json.loads(out('gh', 'pr', 'list', '--head', br, '--state', 'all', '--json', 'number,state', '--repo', repo.slug) or '[]')
                    prs = [p for p in prs if p['state'] in ('OPEN', 'MERGED')]
                if prs: r.update(kind='PR', num=prs[0]['number'], target=repo.pr_name(prs[0]['number']))
                else:
                    m = re.match(rf'{BRANCH_PREFIX}/[a-z]+-(\d+)', br) if repo.is_main else None
                    if m: r.update(kind='ENG', num=int(m.group(1)), target=m.group(1))
                    else:
                        leftover = r'\d+|[a-z0-9_-]*\d{3,}' + (rf'|{re.escape(repo.prefix)}\d+' if repo.prefix else '')
                        if s['name'].startswith('task-') or not re.fullmatch(leftover, s['name']): t = s['name']
                        else:
                            m = re.match(rf'{BRANCH_PREFIX}/task-(.+)', br); t = 'task-' + (m.group(1) if m else re.sub(rf'^{re.escape(repo.name)}-(task-)?', '', os.path.basename(f.rstrip('/'))))
                        r.update(kind='TSK', target=t)
    L = {t: (json.loads(out('hc', 'get', t) or '{}').get('labels') or {}) for t in terms}
    r['labels'] = {t: l.get('herdr.kind') for t, l in L.items()}
    g = next((l.get('herdr.group') for l in L.values() if l.get('herdr.group')), None)
    if g and g == s['name']: r['group'] = 'parent'
    elif g: r['group'] = 'member:' + g
    res.append(r)
W = 'would ' if DRY else ''
log = []
for r in res:
    if r.get('group') == 'parent': log.append(f"group parent {r['name']} left alone"); continue
    if r['kind'] in ('hub', 'ARC', 'SKIP'):
        if r['kind'] == 'ARC' and not any(r['labels'].values()): log.append(f"ARC {r['name']} has no tag (left alone)")
        continue
    if r['name'] != r['target']:
        if not DRY: run('herdr-app', 'do', 'space.rename', json.dumps({"id": r['id'], "name": r['target']}))
        log.append(f"{W}rename {r['name']} -> {r['target']}")
    for t, l in r['labels'].items():
        if l != r['kind']:
            if not DRY: run('hc', 'label', t, f"herdr.kind={r['kind']}")
            log.append(f"{W}tag {r['target']} {t}: {l} -> {r['kind']}")
rk = {'hub': 0, 'PR': 1, 'ENG': 2, 'REV': 3, 'TSK': 4, 'ARC': 5}
cur = [s['id'] for s in spaces_]
# PR/ENG/REV ascending by number; PR spaces of other repos come after the main repo's, grouped by name prefix.
def key(r):
    k = r['kind']; repo = r.get('repo')
    return (rk.get(k, 9), (repo.prefix if repo and k == 'PR' else ''), r.get('num', 0) if k in ('PR', 'ENG', 'REV') else 0, r['target'] if k == 'TSK' else '')
tgt = [r for r in res if r['kind'] != 'SKIP' and not r.get('group')]
tgt.sort(key=lambda r: key(r) + (cur.index(r['id']) if r['kind'] == 'ARC' else 0,))
order = [r['id'] for r in tgt]; moves = 0; p = -1
if DRY:
    now = [x for x in cur if x in order]
else:
    for p in range(5):
        changed = False
        for i, sid in enumerate(order):
            allnow = [s['id'] for s in spaces()]
            now = [x for x in allnow if x in order]
            if sid not in now or i >= len(now): continue
            if now.index(sid) != i:
                run('herdr-app', 'do', 'space.move', json.dumps({"id": sid, "index": allnow.index(now[i]) + 1})); changed = True; moves += 1
        now = [x for x in [s['id'] for s in spaces()] if x in order]
        if now == order or not changed: break
# group members: sort within their group, directly under the parent
parents = {r['name']: r['id'] for r in res if r.get('group') == 'parent'}
for gname, pid in parents.items():
    mem = [r for r in res if r.get('group') == 'member:' + gname and r['kind'] != 'SKIP']
    mem.sort(key=key)
    if not DRY:
        for p2 in range(3):
            changed = False
            for i, r in enumerate(mem):
                allnow = [s['id'] for s in spaces()]
                if pid not in allnow or r['id'] not in allnow: continue
                want = allnow.index(pid) + 1 + i
                if allnow.index(r['id']) != want:
                    run('herdr-app', 'do', 'space.move', json.dumps({"id": r['id'], "index": want + 1})); changed = True; moves += 1
            if not changed: break
    log.append(f"group {gname}: " + " ".join(r['target'] for r in mem))
names = {r['id']: r['target'] for r in tgt}
final = spaces_ if DRY else spaces()
if not DRY: now = [s['id'] for s in final if s['id'] in order]
print("\n".join(log) or "no renames/retags")
print('dry run (current order vs target)' if DRY else f'passes {p+1} moves {moves}', 'match', now == order)
if now != order:
    print('target:', " ".join(names[i] for i in order)); print('actual:', " ".join(s['name'] for s in final if s['id'] in order))
for r in res:
    if r['kind'] == 'SKIP': print('SKIP', r['name'], r['folder'], r['why'])
inspace = {real(s['folder']) for s in final if s.get('folder')}
seen = set()
for r in res:
    repo = r.get('repo')
    if not repo or repo.root in seen: continue
    seen.add(repo.root)
    for w in repo.worktrees():
        if not repo.is_main_checkout(w['path']) and real(w['path']) not in inspace and real(w['path']) not in arch:
            print('NOSPACE', w['path'], w['branch'])
for r in res:
    if r.get('group'): print('GROUP', r['name'], r['group'])
