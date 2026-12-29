"""One manually approved paired portrait job. No screenshots, raw logs or device identifiers."""
import contextlib, hashlib, io, json, os, re, signal, subprocess, sys, time
from pathlib import Path

BRANCH='ci/circle-indexed-1310'
CANDIDATE='a452bf5d0a418940d2e2a1926b0b9c8fa482d02dcf1cfc88948d700143fc0d99'
TREE='1621038db9f892fd7706014e98f9002434c3057aac216888f71995eebb69cf81'
DRIVER='dea1a84f5e720968b90fa74b341a6f9f68303bf0ed76b7091d0e3d160de9fd38'
FIXTURE='abd8e46fd7de34766bb4dbee48aa0e19a7368a700e35c9db46b7b526b474875a'
UI='c75c9d496b3802a5c09314c41a6d1ba55eb11841460ed6aad665220343349985'
CONTRACT='00f8ccb064db0fbe1c02698d8223f2de95206e7f0f8f3542a92683e231d202ad'
RUNNER='run_portrait.py'
TESTS=('testIndexedHidden','testIndexedRetry','testIndexedThreeSlots')
ORDER=(4,5,3)
LIMITS={4:10,5:9,3:22}
ROOT=Path(__file__).resolve().parent
CLOCK=Path('/tmp/indexed1310-clock')
OUT=Path('/tmp/indexed1310')
RESULT=None
XCODE='Xcode 26.6\nBuild version 17F113'
DEVELOPER='/Applications/Xcode-26.6.app/Contents/Developer'
WORKFLOW=r'[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}'
STAGES=('checkout','verify','xcode','metal','discover','create','boot','prebuild','products','test','result','cleanup','complete')
SCHEMA='circleci.indexed-pair.v1'
def need(ok):
    if not ok:raise ValueError('Portrait validation failed')
def sha(b):return hashlib.sha256(b).hexdigest()
def compact(x):return json.dumps(x,sort_keys=True,separators=(',',':'),ensure_ascii=False,allow_nan=False).encode()
def digest(x):return sha(compact(x))
def gate(family,env):
    need(env.get('CIRCLECI')=='true' and env.get('PD_EVENT')=='api')
    need(env.get('PD_BRANCH')==BRANCH==env.get('CIRCLE_BRANCH'))
    need(env.get('PD_DEVICE')=='both' and family in ('iPhone','iPad'))
    need(not any(env.get(k) for k in ('CIRCLE_TAG','CIRCLE_PULL_REQUEST','CIRCLE_PULL_REQUESTS')))
    rev=env['CIRCLE_SHA1']
    need(env['PD_REVISION']==rev and re.fullmatch('[0-9a-f]{40}',rev))
    need(re.fullmatch('[1-9][0-9]{0,17}',env['CIRCLE_BUILD_NUM']))
    need(re.fullmatch(WORKFLOW,env['CIRCLE_WORKFLOW_ID']))
    return dict(workflow=env['CIRCLE_WORKFLOW_ID'],job=int(env['CIRCLE_BUILD_NUM']),sha=rev,family=family)

def inventory(root):
    need(root.resolve()==root and root.is_dir())
    paths={}
    for f in root.rglob('*'):
        need(not f.is_symlink() and f.resolve()==f)
        if f.is_dir():continue
        need(f.is_file() and 0<f.stat().st_size<=2_000_000)
        paths[f.relative_to(root).as_posix()]=sha(f.read_bytes())
    need(len(paths)==118 and digest(paths)==TREE and paths[RUNNER]==DRIVER)
    need(paths['Tests/FairiesUITests.swift']==UI and paths['portrait-files.json']==FIXTURE)
    return paths

def projected(code):
    # Keep all native checks unchanged. Bind the executor to CircleCI rather
    # than fabricating a GitHub event, and use CircleCI's Xcode app name.
    need(sha(code)==DRIVER)
    body=code.decode()
    def once(a,b):
        nonlocal body
        need(body.count(a)==1)
        body=body.replace(a,b)
    once('''and os.environ.get("GITHUB_ACTIONS")=="true"
         and os.environ.get("GITHUB_EVENT_NAME")=="push" and os.environ.get("GITHUB_REF")==BRANCH''',
         'and circle_gate(family,os.environ)==job_identity')
    once('glob("Xcode_26*.app")','glob("Xcode-26.6.app")')
    for anchor,stage in [('    installed=require_metal(component)','metal'),
                         ('    before=available_devices(sim)','discover'),
                         ('    device=str(uuid.UUID(sim("create"','create'),
                         ('        sim("bootstatus",device,"-b",timeout=600)\n        with TemporaryDirectory','boot'),
                         ('        summary=report("summary")','result'),
                         ('            sim("shutdown",device)\n        finally:','cleanup')]:
        once(anchor,' '*(len(anchor)-len(anchor.lstrip()))+'step('+repr(stage)+')\n'+anchor)
    once('need(family=="iPad" and family in MODELS','need(family in ("iPhone","iPad") and family in MODELS')
    once('    for attempt in (1,2):','    for attempt in (1,):')
    # IP1 proof is bound to attempt 1. No retry may overwrite earlier evidence.
    start=body.index('        if family=="iPhone" and attempt==1 and outcome.returncode==65:')
    end=body.index('        explain(summary,outcome.returncode)',start)
    body=body[:start]+body[end:]
    return body

def bind(root):
    inventory(root)
    source=projected((root/RUNNER).read_bytes())
    ns=dict(__name__='circle_pad',__file__=str(root/RUNNER))
    exec(compile(source,RUNNER,'exec'),ns)
    need(ns['verify'](root)==FIXTURE and ns['IP1_CONTRACT']==CONTRACT and ns['TESTS']==TESTS)
    need(len(ns['IP1_EXPECTED'])==138)
    return ns

def initial(ctx):
    return dict(ctx,provider='circleci',schema=SCHEMA,candidate=CANDIDATE,tree=TREE,
                fixture=FIXTURE,ui=UI,contract=CONTRACT,branch=BRANCH,admitted=0,
                status='incomplete',stage='checkout',events=[],markers=[],probes=[],invalid=False,
                code=None,counts=[],proof=None,mode=None,compileExit=None,product=None,failure=None)

def save(packet,final=False):
    tmp=RESULT.with_suffix('.final' if final else '.pending')
    data=compact(packet)+b'\n'
    need(len(data)<65536)
    with tmp.open('xb') as f:f.write(data)
    tmp.replace(RESULT)

def note(packet,number,line):
    # Each marker has a line position in one unfiltered xcodebuild stdout.
    # The original processor verifies the exact IP1 sequence independently.
    native=re.fullmatch(r"Test Case '-\[FairiesUITests\.IndexedPortraitTests (testIndexed[A-Za-z0-9]+)\]' (started|passed|failed|skipped)(?: \([0-9.]+ seconds?\))?\.",line)
    if native:
        if native[1] in TESTS and len(packet['events'])<6:
            packet['events'].append([number,ORDER[TESTS.index(native[1])],native[2]])
        else:packet['invalid']=True
    elif line.startswith('IP1 '):
        hit=re.fullmatch(r'IP1 ([345]) ([0-9]{1,2}) ([0-5])',line)
        if hit and len(packet['markers'])<132:
            packet['markers'].append([number,*map(int,hit.groups())])
        else:packet['invalid']=True
    elif line.startswith('ROOM gate '):
        hit=re.fullmatch(r'ROOM gate (-?[0-9]{1,5}(?:,-?[0-9]{1,5}){35})',line)
        if hit and len(packet['probes'])<3:
            packet['probes'].append([number,list(map(int,hit[1].split(',')))])
        else:packet['invalid']=True
    else:return False
    return True

class Commands:
    def __init__(self,packet,step):self.packet,self.step=packet,step
    def __getattr__(self,name):return getattr(subprocess,name)
    def run(self,args,**opts):
        if args[:2]!=['xcodebuild','test']:return subprocess.run(args,**opts)
        need(self.packet['code'] is None and not self.packet['events'])
        need([a for a in args if a.startswith(('-only-testing','-skip-testing'))]==
             ['-only-testing:FairiesUITests/IndexedPortraitTests/'+name for name in TESTS])
        args=prepare_test(self.packet,self.step,args,opts)
        self.step('test')
        opts.pop('timeout',None)  # The outer process owns the shorter 40-minute watchdog.
        parts=[]
        with subprocess.Popen(args,**opts) as proc:
            for n,line in enumerate(proc.stdout,1):
                parts.append(line)
                if note(self.packet,n,line.strip()):save(self.packet)
            rc=proc.wait()
        self.packet['code']=rc
        save(self.packet)
        return subprocess.CompletedProcess(args,rc,''.join(parts))

def results(lines,packet):
    counts=[s for s in lines if re.fullmatch(r'Result -?[0-9]+ \{.*\}',s)]
    if len(counts)==1:
        _,code,raw=counts[0].split(' ',2)
        info=json.loads(raw)
        counts=[info.get(k) for k in ('passedTests','failedTests','skippedTests','totalTestCount')]
        if (int(code)==packet['code'] and all(type(k)is int and 0<=k<=3 for k in counts)
                and sum(counts[:3])==counts[3]):
            packet['counts']=counts

def evidence(lines,packet,ns):
    def one(tag):
        values=[json.loads(s[len(tag):]) for s in lines if s.startswith(tag)]
        need(len(values)==1)
        return values[0]
    phase=one('Portrait phase ')
    proof=one('Portrait verified ')
    observed=one('Pad detail ')
    family=packet['family']
    common=dict(family=family,attempt=1,contract=CONTRACT)
    native=phase['output']
    need(re.fullmatch('[0-9a-f]{64}',native))
    need(compact(phase)==compact(dict(common,complete=True,reason=None,methods=3,seen=138,
                                   last=[3,22,6],formalEvents=0,output=native)))
    need(compact(observed)==compact(dict(common,timedout=False,overflow=False,events=packet['events'],
                                      probes=[],output=native)))
    positions=proof['positions']
    need(compact(proof)==compact(dict(common,positions=positions)))
    need(lines[:2]==['Fixture '+FIXTURE+' Xcode 26.6','Build version 17F113'])
    end=json.loads(lines[-1])
    need(end['model'] in ns['MODELS'][family] and re.fullmatch(
        r'com\.apple\.CoreSimulator\.SimRuntime\.iOS-26(?:-[0-9]{1,2})+',end['runtime']))
    need(end==dict(family=family,fixtureSHA256=FIXTURE,tests=list(TESTS),model=end['model'],runtime=end['runtime']))
    head=dict(positions=positions,native=native)
    verify_pass(packet,head,ns)
    return head

def verify_pass(packet,head,ns):
    need(packet['code']==0 and packet['counts']==[3,0,0,3] and packet['invalid'] is False and not packet['probes'])
    need(set(head)=={'positions','native'} and re.fullmatch('[a-f0-9]{64}',head['native']))
    positions=head['positions']
    need(len(positions)==138 and all(type(n) is int and 0<n<10**9 for n in positions))
    need(positions==sorted(set(positions)))
    events=[];markers=[]
    for token,line in zip(ns['IP1_EXPECTED'],positions):
        if token.phase in (-1,6):
            events.append([line,token.method,'started' if token.phase==-1 else 'passed'])
        else:markers.append([line,token.method,token.step,token.phase])
    need(compact(packet['events'])==compact(events) and compact(packet['markers'])==compact(markers))

def product(shared):
    """Only this job's controlled simulator products may be reused."""
    need(shared.is_dir() and shared.resolve()==shared)
    p=shared/'Build/Products'
    artifacts=sorted(p.glob('*.xctestrun'))
    need(len(artifacts)>0)
    folder=p/'Debug-iphonesimulator'
    app=folder/'Fairies.app'
    plugin=folder/'FairiesUITests-Runner.app'/'PlugIns'/'FairiesUITests.xctest'
    artifacts.extend([app/'Info.plist',app/'Fairies',plugin/'Info.plist',plugin/'FairiesUITests'])
    import plistlib
    digests={}
    for f in artifacts:
        need(f.is_file() and f.resolve()==f and f.is_relative_to(shared) and f.stat().st_size>0)
        h=hashlib.sha256()
        with f.open('rb') as stream:
            for chunk in iter(lambda:stream.read(1024*1024),b''):h.update(chunk)
        digests[f.relative_to(shared).as_posix()]=h.hexdigest()
    plist=plistlib.loads((app/'Info.plist').read_bytes())
    need(plist.get('CFBundleSupportedPlatforms')==['iPhoneSimulator'] and
         plist.get('CFBundleIdentifier')=='local.fairies.reader')
    return digest(digests)

def prepare_test(packet,step,args,opts):
    # The pristine 118-item source stays immutable. A separate worktree
    # and DerivedData root live only for the duration of this one job.
    work=Path(opts['cwd'])
    job=work.parent
    shared=job/'DerivedData'
    seal=job/'prebuild.json'
    need(work==job/'project' and work.resolve()==work and shared.resolve()==shared)
    need(args[:2]==['xcodebuild','test'] and args.count('-derivedDataPath')==1 and args.count('-resultBundlePath')==1)
    result=Path(args[args.index('-resultBundlePath')+1])
    need(result.name=='UI.xcresult' and not result.exists() and result.parent.is_dir() and
         not result.resolve().is_relative_to(job) and not result.is_symlink())
    args=args.copy()
    args[args.index('-derivedDataPath')+1]=str(shared)
    pin={k:packet[k] for k in ('workflow','job','sha','tree','ui','contract')}
    if not seal.exists():
        need(not seal.is_symlink() and not shared.exists())
        # Exclusive reservation prevents a second build after a failed or timed-out first.
        with seal.open('xb') as fd:fd.write(b'{}')
        packet['mode']='build'
        step('prebuild')
        command=[k for k in args if not k.startswith('-only-testing:')]
        command[1]='build-for-testing'
        command[command.index('-resultBundlePath')+1]=str(job/'Prebuild.xcresult')
        command.append('COMPILER_INDEX_STORE_ENABLE=NO')
        reply=subprocess.run(command,cwd=work,stdin=subprocess.DEVNULL,stdout=subprocess.DEVNULL,
                             stderr=subprocess.DEVNULL)
        packet['compileExit']=reply.returncode
        step('products')
        need(reply.returncode==0)
        fingerprint=product(shared)
        tmp=seal.with_suffix('.pending')
        with tmp.open('xb') as fd:fd.write(compact(dict(pin,product=fingerprint)))
        tmp.replace(seal)
    else:
        packet['mode']='reuse'
        step('products')
        need(seal.is_file() and seal.resolve()==seal and seal.stat().st_size<4096)
        fingerprint=product(shared)
        need(seal.read_bytes()==compact(dict(pin,product=fingerprint)))
    packet['product']=fingerprint
    args[1]='test-without-building'
    return args

def worker(ctx,job):
    packet=json.loads(RESULT.read_bytes())
    need(packet==initial(ctx) and job.resolve()==job and job.is_dir())
    def step(value):
        need(value in STAGES)
        if value=='cleanup' and packet['stage']!='result':return
        packet['stage']=value
        save(packet)
    stream=io.StringIO()
    try:
        step('verify')
        root=ROOT/'neutral'
        ns=bind(root)
        checks=inventory(root)
        work=job/'project'
        def verify_work(path):
            need(path==work and work.resolve()==work)
            for key, value in checks.items():
                f=work/key
                need(f.resolve()==f and sha(f.read_bytes())==value)
            return FIXTURE
        ns.update(ROOT=work,verify=verify_work,circle_gate=gate,job_identity=ctx,step=step,
                  subprocess=Commands(packet,step))
        step('xcode')
        os.environ['DEVELOPER_DIR']=DEVELOPER
        need(Path(DEVELOPER).is_dir() and sys.version_info >= (3,9))
        need(subprocess.check_output(['/usr/bin/xcodebuild','-version'],text=True,timeout=60).strip()==XCODE)
        with contextlib.redirect_stdout(stream),contextlib.redirect_stderr(io.StringIO()):
            ns['run'](ctx['family'])
        verify_work(work)
        lines=stream.getvalue().splitlines()
        results(lines,packet)
        packet['proof']=evidence(lines,packet,ns)
        packet.update(status='passed',stage='complete')
    except Exception as err:
        packet['failure']=type(err).__name__
        results(stream.getvalue().splitlines(),packet)
    save(packet)
    return 0 if packet['status']=='passed' else 1

def remaining(start,now):
    need(0<=now-start<=86400)
    return max(0,2350-(now-start))

def run_one(ctx,job,start,limit):
    global RESULT
    RESULT=OUT/(ctx['family']+'.json')
    need(not RESULT.exists() and not RESULT.is_symlink())
    save(initial(ctx))
    began=time.monotonic()
    budget=min(limit,remaining(start,began))
    timed=not budget
    code=-1
    if budget:
        proc=subprocess.Popen([sys.executable,'-I','-B',str(ROOT/'portrait_ci.py'),'worker',ctx['family'],str(job)],
                              stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,start_new_session=True)
        try:code=proc.wait(timeout=budget)
        except subprocess.TimeoutExpired:
            timed=True
            try:os.killpg(proc.pid,signal.SIGTERM)
            except ProcessLookupError:pass
            try:proc.wait(timeout=6)
            except subprocess.TimeoutExpired:
                try:os.killpg(proc.pid,signal.SIGKILL)
                except ProcessLookupError:pass
                proc.wait(timeout=6)
    report=json.loads(RESULT.read_bytes())
    if timed or code!=0:report.update(status='timeout' if timed else 'incomplete',proof=None)
    report['elapsedSeconds']=int(time.monotonic()-began)
    save(report,final=True)
    print('Portrait',ctx['family'],report['status'],report['stage'],report['elapsedSeconds'],'s',flush=True)
    return report

def main():
    global RESULT
    import tempfile
    need(sys.platform=='darwin' and (len(sys.argv)==1 or (len(sys.argv)==4 and sys.argv[1]=='worker')))
    if len(sys.argv)==4:
        ctx=gate(sys.argv[2],os.environ)
        RESULT=OUT/(ctx['family']+'.json')
        return worker(ctx,Path(sys.argv[3]))
    start=float(CLOCK.read_text('ascii'))
    families=('iPhone','iPad')
    contexts=[gate(f,os.environ) for f in families]
    need(subprocess.check_output(['/usr/bin/git','rev-parse','HEAD'],text=True,timeout=10).strip()==contexts[0]['sha'])
    OUT.mkdir(exist_ok=False)
    source=ROOT/'neutral'
    checks=inventory(source)
    with tempfile.TemporaryDirectory(prefix='portrait-pair-') as tmp:
        job=Path(tmp).resolve()
        for key in checks:
            target=job/'project'/key
            target.parent.mkdir(parents=True,exist_ok=True)
            with target.open('xb') as out:out.write((source/key).read_bytes())
        first=run_one(contexts[0],job,start,1350)
        second=run_one(contexts[1],job,start,2350)
        need(inventory(source)==checks)
    return 0 if (first['status']==second['status']=='passed' and first['mode']=='build' and
                 second['mode']=='reuse' and first['product']==second['product']) else 1

if __name__=='__main__':
    try:sys.exit(main())
    except Exception:raise SystemExit('Neutral portrait gate stopped') from None

