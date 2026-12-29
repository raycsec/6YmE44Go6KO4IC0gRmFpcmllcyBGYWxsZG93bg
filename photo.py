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

BRANCH='ci/circle-photo4-139'
CANDIDATE='81f3461bc292daa3555f6ce1ab887765fa389ea13a78eea70e5c9d09e8ba7364'
TREE='e3412a26559934ff4894f9ca9855146c567b58863f36752c48c9c77f99baf342'
DRIVER='747303eac174bfe4dd6aa51e83a15480b53b453425dbff5ee6f4035cb4ea063f'
RUNNER='run_latephoto.py'
CLOCK=Path('/tmp/lp-clock')
RESULT=Path('/tmp/latephoto-v4')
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
    need(family in ('iPad','iPhone') and env.get('LP_DEVICE') in ('both',family))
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

# Folded into the CircleCI adapter. The report contains only enums and bounded integers.
import json
import re

CONTROLS=('late-blocked','late-start','art-entry-mark1','late-state','art-edition-export',
          'art-previous','art-next','art-index','late-books','late-work-late-b','late-pages',
          'late-release','art-edition-original-export','art-edition-retry','art-done')
KINDS=('identity','host','geometry','timeout','duplicate','not-found','not-hittable',
       'multiple','not-running','launch','crash','interrupt','stale','orientation',
       'assertion','permission','other')
PATTERNS=(
    r'(?:failed\.|error[: ]+["\x27]?|threw (?:an )?error ["\x27]?)identity\b',
    r'(?:failed\.|error[: ]+["\x27]?|threw (?:an )?error ["\x27]?)host\b',
    r'\bgeometry\b',r'\btimeout\b|timed out',r'\bduplicate\b',
    r'no matches|not found|does not exist|unable to find|failed to get matching',
    r'not hittable|failed to scroll|not visible|failed to synthesize',
    r'multiple (?:matching|matches)|ambiguous',r'not running|not in the foreground|unexpectedly quit',
    r'failed to launch|unable to launch|failed to open',r'crash|signal [0-9]|fatal error|exception',
    r'interrupt|connection (?:lost|invalidated)|test runner exited|lost connection',
    r'no longer valid|stale|invalid snapshot',r'orientation|landscape',
    r'xctassert|xctfail|assertion|late139 stage',r'permission|authorization|privacy')
BOUNDARY=re.compile(r"Test Case '-\[(?:FairiesUITests\.)?FairiesUITests (test\w+)\]' (started|passed|failed|skipped)(?: \(([0-9]{1,5}(?:\.[0-9]{1,9})?) seconds?\))?\.")
POINT=re.compile(r'LP139 ([1-9][0-9]{14}) ([1-8]) ([1-9]) ([01]) ([1-4]) (11|12|21) ([1-9])')
SWIFT=re.compile(r'\bFairiesUITests\.swift:([0-9]{1,3})\b')
PHASE=re.compile(r'\bLATE139 stage ([1-9])\b')
ACTION=re.compile(r'^\s*t\s*=\s*[0-9.]+s\s+(.+)$')
def control_id(text):
    for index,key in enumerate(CONTROLS,1):
        if re.search(r'(?<![A-Za-z0-9_-])'+key+r'(?![A-Za-z0-9_-])',text):return index
    return 0

def evidence(ns,output,summary,details):
    methods=ns['TESTS']
    rows={}
    active=0
    tokens={}
    def method(text):
        if type(text) is not str:return 0
        found=[i for i,name in enumerate(methods,1) if re.search(r'\b'+name+r'\b',text)]
        return found[0] if len(found)==1 else 0
    def add(row,key,value):
        if value and value not in row[key] and len(row[key])<6:row[key].append(value)
    def reason(row,text):
        if type(text) is not str:return
        for hit in PHASE.finditer(text):add(row,'explicit',int(hit[1]))
        for hit in SWIFT.finditer(text):
            if int(hit[1])<=183:add(row,'line',int(hit[1]))
        add(row,'target',control_id(text))
        matched=False
        for k,pattern in zip(KINDS,PATTERNS):
            if re.search(pattern,text,re.I):
                matched=True
                add(row,'reason',k)
        if not matched and not row['reason']:add(row,'reason','other')
    for line in output.splitlines():
        text=line.strip()
        bound=BOUNDARY.fullmatch(text)
        if bound:
            idx=method(bound[1])
            if idx and bound[2]=='started' and idx not in rows:
                active=idx
                rows[idx]=dict(method=idx,last=0,tap=0,attempts=[],prefix=0,markers=True,
                               explicit=[],line=[],reason=[],target=[],milliseconds=None)
            else:
                if active and active==idx and bound[3]:
                    ms=round(1000*float(bound[3]))
                    if 0<=ms<=2400000:rows[idx]['milliseconds']=ms
                active=0
            continue
        if text.startswith('Test Case '):active=0
        if not active:continue
        row=rows[active]
        if text.startswith('LP139 '):
            hit=POINT.fullmatch(text)
            seq=row['prefix']
            if (hit and row['markers'] and active==int(hit[2]) and seq<9 and
                list(map(int,hit.groups()[2:]))==ns['ORDER'][str(active)][seq] and
                tokens.setdefault(active,hit[1])==hit[1]):
                row['prefix']+=1
            else:row['markers']=False
        activity=ACTION.match(line)
        if activity:
            event=activity[1]
            key=control_id(event)
            if key:
                row['last']=key
                if re.match(r'(?i)(?:tap|press)\b',event):
                    row['tap']=key
                    if len(row['attempts'])<12:row['attempts'].append(key)
        if re.search(r'(?i)\berror:|\bthrew error|\bfailed:|\bLATE139 stage |\b(?:uncaught|fatal) exception',text):
            reason(row,text)
    counts=[]
    if type(summary) is dict:
        values=[summary.get(k) for k in ('passedTests','failedTests','skippedTests','totalTestCount')]
        if all(type(n) is int and 0<=n<=8 for n in values) and sum(values[:3])==values[3]:counts=values
        for issue in summary.get('testFailures') or []:
            if type(issue) is not dict:continue
            idx=method(issue.get('testIdentifierString')) or method(issue.get('testName'))
            if idx in rows:
                reason(rows[idx],issue.get('failureText'))
                line=issue.get('lineNumber')
                if str(issue.get('fileName','')).split('/')[-1]=='FairiesUITests.swift' and type(line)is int and 1<=line<=183:
                    add(rows[idx],'line',line)
    def walk(node,who=0):
        if type(node) is not dict:return
        if node.get('nodeType')=='Test Case':
            who=method(node.get('nodeIdentifier')) or method(node.get('name'))
        if who in rows and node.get('nodeType') in ('Failure Message','Test Failure','Failure'):
            reason(rows[who],node.get('name'))
        for child in node.get('children') or []:walk(child,who)
    if type(details) is dict:
        for node in details.get('testNodes') or []:walk(node)
    return dict(counts=counts,methods=list(rows.values()),summary=type(summary)is dict,tests=type(details)is dict)

def attach_diagnostics(ns,diagnostic):
    measured=ns['measured']
    def collect(output,args,stamp,device,runtime,context,read):
        bundle=args[args.index('-resultBundlePath')+1]
        snapshots={}
        def capture(*cmd,**opts):
            raw=read(*cmd,**opts)
            if (len(cmd)==7 and cmd[:4]==('xcrun','xcresulttool','get','test-results')
                and cmd[4] in ('summary','tests') and cmd[5:]==('--path',bundle)):
                try:snapshots[cmd[4]]=json.loads(raw)
                except (ValueError,TypeError):pass
            return raw
        try:
            return measured(output,args,stamp,device,runtime,context,capture)
        except Exception:
            # Original command, test count, return code and exceptions stay unchanged.
            for name in ('summary','tests'):
                if name not in snapshots:
                    try:capture('xcrun','xcresulttool','get','test-results',name,'--path',bundle,timeout=20)
                    except Exception:pass
            try:
                diagnostic.update(evidence(ns,output.stdout,snapshots.get('summary'),snapshots.get('tests')))
            except Exception:
                try:diagnostic.update(evidence(ns,output.stdout,None,None))
                except Exception:pass
            raise
    ns['measured']=collect


# App-side mount boundaries and XCTest-side state. Only bounded integer tuples.
def attach_probe(ns,diagnostic):
    original=ns['measured']
    def check(output,args,stamp,device,runtime,context,read):
        try:
            return original(output,args,stamp,device,runtime,context,read)
        except Exception:
            native=[]
            for line in output.stdout.splitlines():
                hit=re.fullmatch(r'LP3 ([1-8]) ([1-589]) ([0-4])',line.strip())
                if hit and len(native)<72:native.append(list(map(int,hit.groups())))
            local=[]
            library=ns.get('TRACE_LIBRARY')
            if library is not None:
                for mid in range(1,9):
                    f=library/('Late139.phase.'+str(mid))
                    try:
                        if (not f.is_symlink() and f.resolve()==f and f.is_file() and
                            device in {part.upper() for part in f.parts} and f.stat().st_size<=4):
                            value=re.fullmatch(str(mid)+r' ([1-9]|1[0-9]|20)',f.read_text('ascii'))
                            if value:local.append([mid,int(value[1])])
                    except (OSError,UnicodeError):pass
            diagnostic['appPhase']=local
            diagnostic['uiMilestones']=native
            raise
    ns['measured']=check


# The exact v3 driver prints two identified cleanup reads after its JSON trailer.
# Strip only these, and only after the native driver has returned successfully.
def before_cleanup(lines,family,stamp,tests):
    footer=json.dumps(dict(family=family,fixtureSHA256=stamp,tests=tests),separators=(',',':'))
    need(lines.count(footer)==1)
    end=lines.index(footer)+1
    pos=end
    def matches(attempt,limit,outcome):
        return pos<len(lines) and re.fullmatch(
            'Simulator inventory created attempt '+str(attempt)+' limitSeconds '+str(limit)+
            r' elapsedMS (?:0|[1-9][0-9]{0,8}) outcome '+outcome,lines[pos]) is not None
    for _ in range(2):
        if matches(1,125,'timeout'):
            pos+=1
            need(matches(2,240,'received'))
        else:
            need(matches(1,125,'received'))
        pos+=1
    need(pos==len(lines))
    return lines[:end]

FAULT_STAGES=('bind','xcode','native','snapshot','footer','packet','worker','supervisor')
FAULT_CODES=('rejected','timeout','command','io','format','exception','empty','oversize','malformed')
NATIVE_PATHS=('available_devices','select_hardware','check_created','_read_created_devices',
              'photos_setup','photo_command','invocation','measured','verify_result','native_rows',
              'proof','verify','run')
def failure(stage,code,exit_status=None,source=None):
    need(stage in FAULT_STAGES and code in FAULT_CODES)
    need(source is None or source in NATIVE_PATHS)
    if not (type(exit_status)is int and -255<=exit_status<=255):exit_status=None
    return dict(status='preflight-or-native-error',fault=dict(stage=stage,code=code,exit=exit_status,source=source))

def exception_packet(stage,error):
    at=None
    tb=error.__traceback__
    while tb:
        frame=tb.tb_frame.f_code
        if frame.co_filename==RUNNER and frame.co_name in NATIVE_PATHS:at=frame.co_name
        tb=tb.tb_next
    code=next((tag for cls,tag in ((subprocess.TimeoutExpired,'timeout'),
          (subprocess.CalledProcessError,'command'),(OSError,'io'),(json.JSONDecodeError,'format'),
          (ValueError,'rejected')) if isinstance(error,cls)),'exception')
    return failure(stage,code,getattr(error,'returncode',None),at)

def worker(ctx):
    stage='bind'
    try:
        root=BASE/'neutral'
        ns=bind(root)
        diagnostic={}
        attach_diagnostics(ns,diagnostic)
        attach_probe(ns,diagnostic)
        stage='xcode'
        discover(ns)
        captured=io.StringIO()
        native_error=None
        stage='native'
        try:
            with contextlib.redirect_stdout(captured),contextlib.redirect_stderr(io.StringIO()):
                ns['run'](ctx['family'])
        except Exception as error:
            native_error=exception_packet(stage,error)
        lines=captured.getvalue().splitlines()
        if native_error is None:
            stage='snapshot'
            tracked={**ns['EXPECTED'],RUNNER:DRIVER,ns['MANIFEST']:ns['_sealed_fixture']}
            need(len(tracked)==118 and digest(tracked)==TREE)
            need(all((root/n).resolve()==root/n and sha((root/n).read_bytes())==v for n,v in tracked.items()))
            stage='footer'
            lines=before_cleanup(lines,ctx['family'],ns['_sealed_fixture'],ns['TESTS'])
        stage='packet'
        payload=public_packet(lines,ns,ctx,native_error is None)
        if native_error is None:
            outcome=dict(payload,status='passed')
        elif not diagnostic and not payload['events'] and not payload['issues']:
            outcome=native_error
        else:
            outcome=dict(payload,status='incomplete',diagnostic=diagnostic)
    except Exception as error:
        outcome=exception_packet(stage,error)
    print(compact(outcome).decode(),flush=True)
    return 0 if outcome['status']=='passed' else 1

def worker_result(data,exit_status):
    if not data:return failure('worker','empty',exit_status)
    if len(data)>=65536:return failure('worker','oversize',exit_status)
    try:
        packet=json.loads(data)
        need(compact(packet)+b'\n'==data)
        need((packet['status']=='passed')==(exit_status==0))
        expected={'passed':{'status','events','issues','head','records'},
                  'incomplete':{'status','events','issues','diagnostic'},
                  'preflight-or-native-error':{'status','fault'}}
        need(set(packet)==expected[packet['status']])
        if 'fault' in packet:
            f=packet['fault']
            need(packet==failure(f['stage'],f['code'],f['exit'],f['source']))
        return packet
    except Exception:
        return failure('supervisor','malformed',exit_status)


def remaining(start,now):
    need(0<=now-start<=86400)
    return max(0,2350-(now-start))

def supervise(ctx):
    started=float(CLOCK.read_text('ascii'))
    budget=min(1170 if ctx['family']=='iPad' and os.environ.get('LP_DEVICE')=='both' else 2350,remaining(started,time.monotonic()))
    outcome={'status':'timeout'}
    if budget>0:
        # No raw stdout or stderr from the child reaches the CircleCI console.
        proc=subprocess.Popen([sys.executable,'-B','-I',str(BASE/'photo.py'),'worker',ctx['family']],
                              stdout=subprocess.PIPE,stderr=subprocess.DEVNULL,start_new_session=True)
        try:
            result,_=proc.communicate(timeout=budget)
            outcome=worker_result(result,proc.returncode)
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
    report=dict(schema='circleci.latephoto.v4',candidate=CANDIDATE,tree=TREE,provider='circleci',
                workflow=os.environ['CIRCLE_WORKFLOW_ID'],job=ctx['run'],family=ctx['family'],sha=ctx['sha'],
                elapsedSeconds=elapsed,admitted=0,**outcome)
    with (RESULT/(ctx['family']+'.json')).open('xb') as stream:stream.write(compact(report)+b'\n')
    print('Neutral Photos',ctx['family'],outcome['status'],elapsed,'s')
    return 0 if outcome['status']=='passed' else 1

def main():
    need(sys.platform=='darwin')
    if len(sys.argv)==3:
        need(sys.argv[1]=='worker')
        return worker(gate(sys.argv[2],os.environ))
    need(len(sys.argv)==1)
    selected=os.environ.get('LP_DEVICE')
    need(selected in ('both','iPad','iPhone'))
    families=('iPad','iPhone') if selected=='both' else (selected,)
    jobs=[gate(family,os.environ) for family in families]
    found=subprocess.run(['/usr/bin/git','rev-parse','HEAD'],capture_output=True,check=True,text=True,timeout=10)
    need(all(found.stdout.strip()==ctx['sha'] for ctx in jobs))
    RESULT.mkdir(mode=0o700)
    for ctx in jobs:
        if supervise(ctx):return 1
    return 0

if __name__=='__main__':
    try:sys.exit(main())
    except Exception:raise SystemExit('Neutral photo gate stopped') from None
