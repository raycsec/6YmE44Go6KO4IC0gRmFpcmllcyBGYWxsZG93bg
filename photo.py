"""CircleCI-only neutral Photos adapter. The checkout is untrusted until all 118 hashes match."""
import contextlib
import hashlib
import io
import json
import os
from pathlib import Path
import re
import signal
import subprocess
import sys
import time

BRANCH='ci/circle-latephoto-139'
CANDIDATE='37b8a6c1082c3a55d0c10209eec2cb4afffc16fcf361fe1ba8e357bbc7dad2f3'
TREE='033f8ae1c5a72ef0708b69e04140d91d5ed541c5c518ba7030e2f1c210a2f521'
DRIVER='1e16035d7b4f722c306359736d038d02a82d52439ffbb1639247f2231d7bd2d1'
RUNNER='run_latephoto.py'
CLOCK=Path('/tmp/lp-clock')
RESULT=Path('/tmp/latephoto-result.json')
BASE=Path(__file__).resolve().parent
XCODE='Xcode 26.6\nBuild version 17F113'
DEVELOPER='/Applications/Xcode-26.6.app/Contents/Developer'
WORKFLOW='[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}'

def need(ok):
    if not ok:raise ValueError('rejected input')

def sha(b):return hashlib.sha256(b).hexdigest()
def compact(x):return json.dumps(x,sort_keys=True,separators=(',',':'),ensure_ascii=False).encode()
def digest(x):return sha(compact(x))

def gate(family,env):
    need(env.get('CIRCLECI')=='true' and env.get('LP_EVENT')=='api' and env.get('LP_BRANCH')==BRANCH)
    need(family in ('iPhone','iPad') and env.get('LP_DEVICE')==family)
    need(not any(env.get(k) for k in ('CIRCLE_TAG','CIRCLE_PULL_REQUEST','CIRCLE_PULL_REQUESTS')))
    sha1=env['CIRCLE_SHA1']
    need(env['LP_REVISION']==sha1 and re.fullmatch('[0-9a-f]{40}',sha1))
    need(re.fullmatch('[1-9][0-9]{0,17}',env['CIRCLE_BUILD_NUM']))
    need(re.fullmatch(WORKFLOW,env['CIRCLE_WORKFLOW_ID']))
    # One native test invocation per CircleCI job. The job identity stays separate from GitHub.
    return dict(family=family,attempt=1,run=int(env['CIRCLE_BUILD_NUM']),sha=sha1)

def bind(root):
    need(root.resolve()==root and root.is_dir())
    paths={}
    for path in root.rglob('*'):
        need(not path.is_symlink())
        if path.is_dir():continue
        need(path.is_file() and path.resolve()==path and 0<path.stat().st_size<=2_000_000)
        name=path.relative_to(root).as_posix()
        paths[name]=sha(path.read_bytes())
    need(len(paths)==118 and digest(paths)==TREE and paths[RUNNER]==DRIVER)
    code=(root/RUNNER).read_bytes()
    need(sha(code)==DRIVER)
    # CircleCI installs Xcode-26.6.app rather than the GitHub image's Xcode_26*.app.
    old=b'glob("Xcode_26*.app")'
    need(code.count(old)==1)
    code=code.replace(old,b'glob("Xcode-26.6.app")')
    ns=dict(__name__='circle_photo',__file__=str(root/RUNNER))
    exec(compile(code,RUNNER,'exec'),ns)
    ns['gate']=gate
    need(ns['verify'](root)==paths['latephoto-files.json'])
    ns['_sealed_fixture']=paths['latephoto-files.json']
    return ns

def discover(ns):
    env=os.environ
    env['DEVELOPER_DIR']=DEVELOPER
    need(Path(DEVELOPER).is_dir())
    def checked(*argv,timeout=60):
        return subprocess.run(argv,capture_output=True,check=True,text=True,timeout=timeout).stdout.strip()
    need(checked('/usr/bin/xcodebuild','-version')==XCODE)
    args=['/usr/bin/xcrun','--no-cache','--sdk','iphonesimulator','metal','--version']
    if subprocess.run(args,capture_output=True,timeout=60).returncode:
        checked('/usr/bin/xcodebuild','-downloadComponent','metalToolchain',timeout=300)
        checked(*args)

def public_packet(lines,ns,ctx,success):
    # Reject unrecognized values instead of publishing raw xcodebuild/Photos output.
    events=[]
    issues=[]
    records=[]
    counts=[]
    heads=[]
    tests=ns['TESTS']
    stamp=ns['_sealed_fixture']
    for line in lines:
        if line.startswith('RECHECK method '):
            token=re.fullmatch('RECHECK method (test[A-Za-z0-9]+) (started|passed|failed|skipped)',line)
            need(token and token[1] in tests and len(events)<16)
            events.append([tests.index(token[1])+1,token[2]])
        if line.startswith('LP139 ISSUE '):
            hit=re.fullmatch('LP139 ISSUE ([1-8]) ([1-9])',line)
            need(hit and len(issues)<72)
            issues.append([int(hit[1]),int(hit[2])])
        if success and line.startswith('LP139 METHOD '):records.append(json.loads(line[13:]))
        if success and line.startswith('LP139 PROOF '):heads.append(json.loads(line[12:]))
        if success and line.startswith('Result '):counts.append(line)
    data=dict(events=events,issues=issues)
    if not success:return data
    need(len(heads)==1 and len(records)==8 and not issues)
    head=heads[0]
    need(counts==['Result 0 '+compact(dict(passedTests=8,failedTests=0,skippedTests=0,totalTestCount=8)).decode()])
    need(lines[0]=='Fixture '+stamp+' Xcode 26.6' and
         json.loads(lines[-1])==dict(family=ctx['family'],fixtureSHA256=stamp,tests=tests))
    need(type(head['lines']) is int and 0<head['lines']<10**9 and
         re.fullmatch(r'com\.apple\.CoreSimulator\.SimRuntime\.iOS-26(?:-[0-9]{1,2}){1,2}',head['runtime']) and
         all(re.fullmatch('[0-9a-f]{64}',head[x]) for x in ('native','stdout')) and head['native']!=head['stdout'])
    expected=dict(ctx,format=1,fixture=stamp,ui=ns['EXPECTED'][ns['UI']],plan=ns['PLAN_SHA'],
                  logical=ns['LOGICAL'],runtime=head['runtime'],lines=head['lines'],n=8,
                  records=digest(records),native=head['native'],stdout=head['stdout'])
    need(compact(expected)==compact(head))
    cursor=0
    ids=set()
    nonces=set()
    order=[]
    for ident,nonce,begin,end,steps,seconds in records:
        need(type(ident)is int and 1<=ident<=8 and ident not in ids)
        need(re.fullmatch('[1-9][0-9]{14}',nonce) and nonce not in nonces)
        need(type(steps)is list and len(steps)==9 and all(type(n)is int for n in (begin,end,*steps)))
        need(cursor<begin<min(steps)<=max(steps)<end<=head['lines'] and sorted(set(steps))==steps)
        need(re.fullmatch(r'[0-9]{1,6}(?:\.[0-9]{1,9})?',seconds))
        ids.add(ident)
        nonces.add(nonce)
        order.extend([[ident,'started'],[ident,'passed']])
        cursor=end
    need(events==order)
    return dict(data,head=head,records=records)

def worker(ctx):
    root=BASE/'neutral'
    ns=bind(root)
    discover(ns)
    captured=io.StringIO()
    ok=False
    try:
        with contextlib.redirect_stdout(captured),contextlib.redirect_stderr(io.StringIO()):
            ns['run'](ctx['family'])
        ok=True
    except Exception:
        pass
    if ok:
        tracked={**ns['EXPECTED'],RUNNER:DRIVER,ns['MANIFEST']:ns['_sealed_fixture']}
        need(len(tracked)==118 and digest(tracked)==TREE)
        need(all((root/n).resolve()==root/n and sha((root/n).read_bytes())==v for n,v in tracked.items()))
    payload=public_packet(captured.getvalue().splitlines(),ns,ctx,ok)
    print(compact(dict(payload,status='passed' if ok else 'incomplete')).decode(),flush=True)
    return 0 if ok else 1

def remaining(start,now):
    need(0<=now-start<=86400)
    return max(0,2350-(now-start))

def supervise(ctx):
    started=float(CLOCK.read_text('ascii'))
    budget=remaining(started,time.monotonic())
    outcome={'status':'timeout'}
    if budget>0:
        # No raw stdout or stderr from the child reaches the CircleCI console.
        proc=subprocess.Popen([sys.executable,'-B','-I',str(BASE/'photo.py'),'worker'],
                              stdout=subprocess.PIPE,stderr=subprocess.DEVNULL,start_new_session=True)
        try:
            result,_=proc.communicate(timeout=budget)
            if 0<len(result)<65536:
                outcome=json.loads(result)
                need((outcome['status']=='passed')==(proc.returncode==0))
                need(set(outcome)==({'status','events','issues','head','records'} if proc.returncode==0
                                    else {'status','events','issues'}))
            else:outcome={'status':'preflight-or-native-error'}
        except subprocess.TimeoutExpired:
            try:os.killpg(proc.pid,signal.SIGTERM)
            except ProcessLookupError:pass
            try:proc.wait(timeout=8)
            except subprocess.TimeoutExpired:
                try:os.killpg(proc.pid,signal.SIGKILL)
                except ProcessLookupError:pass
                proc.wait(timeout=5)
    need(outcome['status'] in ('passed','incomplete','timeout','preflight-or-native-error'))
    elapsed=int(time.monotonic()-started)
    report=dict(schema='circleci.latephoto.v1',candidate=CANDIDATE,tree=TREE,provider='circleci',
                workflow=os.environ['CIRCLE_WORKFLOW_ID'],job=ctx['run'],family=ctx['family'],sha=ctx['sha'],
                elapsedSeconds=elapsed,admitted=0,**outcome)
    with RESULT.open('xb') as stream:stream.write(compact(report)+b'\n')
    print('Neutral Photos',ctx['family'],outcome['status'],elapsed,'s')
    return 0 if outcome['status']=='passed' else 1

def main():
    need(sys.platform=='darwin' and len(sys.argv)<=2)
    ctx=gate(os.environ['LP_DEVICE'],os.environ)
    if len(sys.argv)==2:
        need(sys.argv[1]=='worker')
        return worker(ctx)
    found=subprocess.run(['/usr/bin/git','rev-parse','HEAD'],capture_output=True,check=True,text=True,timeout=10)
    need(found.stdout.strip()==ctx['sha'])
    return supervise(ctx)

if __name__=='__main__':
    try:sys.exit(main())
    except Exception:raise SystemExit('Neutral photo gate stopped') from None
