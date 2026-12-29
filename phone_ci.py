"""One approved CircleCI iPhone launch. Report only numeric progress, never native logs."""
import contextlib, hashlib, io, json, math, os, re, signal, subprocess, sys, tempfile, time
from pathlib import Path

META={'version': '1.3.10', 'build': 15, 'branch': 'ci/circle-reader-phone-1310', 'engine': 'ef482ecc24e3d6fb5c1c074472b63b252ea6c9e62eea4662ca5c031025f47bf8', 'neutral': '409055c8a58182e52b410a6d83daf0db6c21a72fb2d4d9f0739aa9dba2b894eb', 'plan': 'dd68fc2be99b5ad0c684128299babb88ab14c44ab9f5af6be3a5d528a7e72c51', 'ui': '78c92a2f7171b49dee4d423a4fe6e2ea0dbb9f1db84fd355dd17c2dd48db2e16', 'fixture': '4a54bfb9cec0518903845fed4ca45435cb1a6303daea7d6ea2f8c1a5e2fbb814', 'driver': '3ff1b487381e6c6752b385f0ada73e26dd1685c308e24b8db72caacb7ba8cd5f', 'methods': {6: 'testThirdColdSettingsPagesAndExitCancellation', 8: 'testThirdFeatureGatesPersistAndQuickPromptsStayIndependent'}, 'steps': {'6': [602, 603, 604, 605, 606, 607, 608, 609, 610], '8': [802, 803, 805, 807, 809, 810, 812, 813, 814, 816, 819, 824, 825, 827, 830, 833, 835, 837, 839, 840, 842, 846]}, 'held': [602, 603, 604, 605, 606, 607, 608, 609, 610, 802, 803, 810, 813, 814, 824, 825, 835, 839, 840], 'markers': {6: [598, 599, 600, 776, 777, 781, 784, 787, 791, 794, 797, 801, 804, 807, 808, 809, 810, 811], 8: [598, 599, 600, 859, 860, 863, 868, 872, 876, 879, 884, 887, 890, 895, 900, 904, 905, 672, 675, 677, 906, 907, 910, 915, 920, 925, 929, 934, 938, 941, 946, 952, 957]}}
METHODS={int(k):v for k,v in META['methods'].items()}
STEPS={int(k):v for k,v in META['steps'].items()}
MARKERS={int(k):v for k,v in META['markers'].items()}
FLAGS=('timeout','timed out','test runner','could not launch','failed to launch','AX loaded',
    'execution time allowance','cold settings target','selected page','SM1 tab','SM1 wrong target',
    'SM1 absent action','not hittable','hit=false','enabled=false','matches=0','unreachable',
    'XCTAssert','XCTFail','precondition failed','Swift runtime failure','lost connection','SpringBoard')
BRANCH='ci/circle-reader-phone-1310'
SCHEMA='circleci.reader.phone.1310.v1'
ROOT=Path(__file__).resolve().parent
CLOCK=Path('/tmp/rp1310-start')
XCODE='Xcode 26.6\nBuild version 17F113'
DEVELOPER='/Applications/Xcode-26.6.app/Contents/Developer'
RUNNER='run_r10reader.py'
ARGUMENTS=['-only-testing:FairiesUITests/IndependentSettings10/'+METHODS[k] for k in (6,8)]
def need(ok):
    if not ok:raise ValueError('invalid phone trial')
def sha(data):return hashlib.sha256(data).hexdigest()
def pack(v):return json.dumps(v,sort_keys=True,separators=(',',':'),allow_nan=False)
def digest(v):return sha(pack(v).encode())
def gate(env):
    need(env.get('CIRCLECI')=='true' and env.get('RP_DEVICE')=='iPhone' and env.get('RP_EVENT')=='api')
    need(env.get('CIRCLE_BRANCH')==env.get('RP_BRANCH')==BRANCH==META['branch'])
    need(not any(env.get(k) for k in ('CIRCLE_TAG','CIRCLE_PULL_REQUEST','CIRCLE_PULL_REQUESTS')))
    need(re.fullmatch(r'[0-9a-f]{40}',env['CIRCLE_SHA1']) and env['RP_REVISION']==env['CIRCLE_SHA1'])
    need(re.fullmatch(r'[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}',env['CIRCLE_WORKFLOW_ID']))
    need(re.fullmatch(r'[1-9]\d{0,17}',env['CIRCLE_BUILD_NUM']))
    return dict(schema=SCHEMA,job=int(env['CIRCLE_BUILD_NUM']),workflow=env['CIRCLE_WORKFLOW_ID'],
                sha=env['CIRCLE_SHA1'],neutral=META['neutral'],fixture=META['fixture'],engine=META['engine'],
                family='iPhone',version='1.3.10',build=15,methods=[6,8],admitted=0)
def inventory(root):
    need(root.is_dir() and root.resolve()==root and not root.is_symlink())
    found={}
    for path in root.rglob('*'):
        need(path.resolve()==path and not path.is_symlink())
        if path.is_dir():continue
        need(path.is_file() and 0<path.stat().st_size<=2_000_000)
        found[path.relative_to(root).as_posix()]=sha(path.read_bytes())
    need(len(found)==118 and digest(found)==META['neutral'] and found[RUNNER]==META['driver'])
    return found
def bind(root,ctx,callbacks):
    inventory(root)
    ns=dict(__file__=str(root/RUNNER),__name__='reader_phone',gate=gate,circle_context=ctx,
            SCHEMA=SCHEMA,DEVELOPER=DEVELOPER,XCODE=XCODE,**callbacks)
    code=(root/RUNNER).read_bytes()
    need(sha(code)==META['driver'])
    exec(compile(code,RUNNER,'exec'),ns)
    need(ns['verify'](root)==META['fixture'] and ns['NT1_UI']==META['ui'] and ns['SM1_PLAN']==META['plan'])
    need(ns['SCOPES']=={'iPhone':[METHODS[6],METHODS[8]]} and ns['SM1_ORDER']==STEPS)
    need(ns['SM1_HELD']==META['held'] and ns['SM1_JOINED']==STEPS)
    need(all(ns['TESTS'][i-1]==METHODS[i] and ns['NT1_GROUPS'][i-1]=='IndependentSettings10' for i in (6,8)))
    return ns

def blank(n=0):
    return dict(attempt=n,active=0,events=[],points=[],steps=[],issues=[],code=None,counts=None,invalid=False)
def flag(d,text):
    if len(d['issues'])>=10:return
    names=[i for i,m in METHODS.items() if re.search(r'\b'+m+r'\b',text)]
    flags=[i+1 for i,s in enumerate(FLAGS) if s.lower() in text.lower()]
    line=re.search(r'(?:FairiesUITests\.swift:|\bline=)([1-9]\d{0,3})\b',text)
    if not(line or flags or names):return
    # Process-wide failures are never attached to the previous test.
    who=names[0] if len(names)==1 and not set(flags).intersection((3,4,5,6,22,23)) else 0
    issue=[who,int(line[1]) if line else 0,flags]
    if issue not in d['issues']:d['issues'].append(issue)
def note(d,line):
    if line.startswith('Test Case '):
        m=re.fullmatch(r"Test Case '-\[FairiesUITests\.IndependentSettings10 (test\w+)\]' (started|passed|failed)(?: \((\d{1,5}(?:\.\d{1,6})?) seconds?\))?\.",line)
        ids=[k for k,s in METHODS.items() if m and m[1]==s]
        if len(ids)!=1 or len(d['events'])>=4:d['invalid']=True;return True
        k=ids[0]
        if m[2]=='started' and d['active']==0 and k not in [a[0] for a in d['events']]:d['active']=k
        elif m[2] in ('passed','failed') and d['active']==k:d['active']=0
        else:d['invalid']=True
        d['events'].append([k,m[2],round(float(m[3])*1000) if m[3] else 0])
    elif line.startswith('RP10 '):
        m=re.fullmatch(r'RP10 ([68]) (\d{3})',line)
        if not m or int(m[1])!=d['active'] or len(d['points'])>=64:d['invalid']=True
        else:d['points'].append([int(m[1]),int(m[2])])
    elif line.startswith('SM1 '):
        m=re.fullmatch(r'SM1 [1-9]\d{15} ([68]) (0|\d{3}) (before|action|result|held|begin|end)',line)
        if not m or int(m[1])!=d['active'] or len(d['steps'])>=100:d['invalid']=True
        else:d['steps'].append([int(m[1]),int(m[2]),('begin','before','action','result','held','end').index(m[3])])
    elif any(s in line for s in ('error:', 'XCTAssert','XCTFail','timed out','Precondition failed','runner exited')):
        flag(d,line[:4096])
    else:return False
    return True

def accepted(d):
    need(not d['invalid'] and d['active']==0 and d['code']==0 and d['counts']==[2,0,0,2])
    need(d['attempt'] in (1,2) and len(d['events'])==4)
    order=[x[0] for x in d['events'][::2]]
    need(sorted(order)==[6,8] and [(k,state)for k,state,ms in d['events']]==[(k,s) for k in order for s in ('started','passed')])
    need(d['points']==[[k,n] for k in order for n in MARKERS[k]])
    expected=[]
    for k in order:
        expected.append([k,0,0])
        for n in STEPS[k]:expected.extend([[k,n,h] for h in (1,2,3)])
        expected.append([k,0,5])
    need(len(expected)==len(d['steps'])==97)
    for actual,wanted in zip(d['steps'],expected):
        need(actual==wanted or (wanted[2]==1 and wanted[1] in META['held'] and actual==[wanted[0],wanted[1],4]))

class Commands:
    def __init__(self,log,flush):self.log,self.flush=log,flush
    def __getattr__(self,k):return getattr(subprocess,k)
    def run(self,args,**kw):
        if list(args[:2])!=['xcodebuild','test']:return subprocess.run(args,**kw)
        d=self.log['diagnostic']
        need(d['attempt'] in (1,2) and not d['events'] and kw.pop('timeout')==7200)
        need([s for s in args if s.startswith(('-only-testing','-skip-testing'))]==ARGUMENTS)
        raw=[]
        with subprocess.Popen(args,**kw) as proc:
            for line in proc.stdout:
                raw.append(line)
                if note(d,line.strip()):self.flush()
            d['code']=proc.wait()
        self.flush()
        return subprocess.CompletedProcess(args,d['code'],''.join(raw))

def record(lines,d,ctx,runtime):
    accepted(d)
    parent,=[json.loads(s[10:])for s in lines if s.startswith('NT1 PROOF ')]
    header,=[json.loads(s[10:])for s in lines if s.startswith('SM1 PROOF ')]
    actions=[json.loads(s[11:]) for s in lines if s.startswith('SM1 METHOD ')]
    none=[s for s in lines if s.startswith(('NT1 METHOD ','Test issue '))]
    need(not none and len(actions)==2 and sorted(a[0]for a in actions)==[6,8])
    key=digest([SCHEMA,ctx['workflow'],'r10reader',str(ctx['job']),1,ctx['sha'],'iPhone',runtime,META['fixture'],META['ui']])
    need(parent['n']==0 and parent['records']==digest([]) and parent['key']==key and parent['attempt']==d['attempt'])
    need(header==dict(version=1,n=2,plan=META['plan'],ui=META['ui'],parent=digest(parent),records=digest(actions)))
    need(json.loads(lines[-1])==dict(family='iPhone',model='iPhone 17 Pro',runtime=runtime,
        fixtureSHA256=META['fixture'],tests=json.loads(lines[-1])['tests']))
    need(sorted(json.loads(lines[-1])['tests'])==sorted(METHODS.values()))
    return dict(nt=parent,sm=header,actions=actions)

def worker(path,ctx):
    report=dict(ctx,stage='bind',status='incomplete',runtime='',diagnostic=blank())
    def flush():
        tmp=path.with_suffix('.next')
        tmp.write_text(pack(report),encoding='utf8')
        tmp.replace(path)
    def phase(s):report.update(stage=s);flush()
    def model(title,runtime):
        need(title=='iPhone 17 Pro' and re.fullmatch(r'com\.apple\.CoreSimulator\.SimRuntime\.iOS-26(?:-\d{1,2}){1,2}',runtime))
        report.update(runtime=runtime);flush()
    def starting(n):
        last=report['diagnostic']
        need(n in (1,2) and n==last['attempt']+1)
        if n==2:
            need(not last['events'] and not last['points'] and not last['steps'] and last['code']==65)
            report.update(initialAX=last['issues'])
        report.update(diagnostic=blank(n));phase('test')
    def summary(obj):
        d=report['diagnostic']
        values=[obj.get(k) for k in ('passedTests','failedTests','skippedTests','totalTestCount')]
        if all(type(x)is int and 0<=x<=100 for x in values):d.update(counts=values)
        for issue in (obj.get('testFailures')or [])[:8]:
            if isinstance(issue,dict):flag(d,(str(issue.get('testName',''))+' '+str(issue.get('failureText','')))[:4096])
        flush()
    flush()
    with tempfile.TemporaryDirectory(prefix='reader-settings-') as folder:
        root=Path(folder).resolve()/'project'
        source=ROOT/'neutral'
        paths=inventory(source)
        for key in paths:
            target=root/key
            target.parent.mkdir(exist_ok=True,parents=True)
            target.write_bytes((source/key).read_bytes())
        ns=bind(root,ctx,dict(phase=phase,model=model,starting=starting,observe_summary=summary))
        ns['subprocess']=Commands(report,flush)
        buffer=io.StringIO()
        with contextlib.redirect_stdout(buffer),contextlib.redirect_stderr(io.StringIO()):
            ns['run']('iPhone')
        phase('cleanup')
        need(all(not (root/k).is_symlink() and (root/k).resolve()==root/k and sha((root/k).read_bytes())==v for k,v in paths.items()))
        proof=record(buffer.getvalue().splitlines(),report['diagnostic'],ctx,report['runtime'])
    report.update(status='passed',stage='complete',proof=proof);flush()

def main():
    need(sys.platform=='darwin')
    ctx=gate(os.environ)
    start=float(CLOCK.read_text(encoding='ascii'))
    need(math.isfinite(start) and 0<=time.monotonic()-start<2330)
    if len(sys.argv)==3 and sys.argv[1]=='worker':
        worker(Path(sys.argv[2]),ctx)
        return 0
    need(len(sys.argv)==1 and subprocess.check_output(['/usr/bin/git','rev-parse','HEAD'],cwd=ROOT,text=True,
         stderr=subprocess.DEVNULL).strip()==ctx['sha'])
    with tempfile.TemporaryDirectory(prefix='reader-result-') as td:
        path=Path(td)/'safe.json'
        child=subprocess.Popen([sys.executable,'-I','-B',str(ROOT/'phone_ci.py'),'worker',str(path)],start_new_session=True,
                               stdin=subprocess.DEVNULL,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
        timed=False
        try:child.wait(timeout=max(0,2330-(time.monotonic()-start)))
        except subprocess.TimeoutExpired:
            timed=True
            for sig in (signal.SIGTERM,signal.SIGKILL):
                try:os.killpg(child.pid,sig)
                except ProcessLookupError:pass
                try:child.wait(timeout=6);break
                except subprocess.TimeoutExpired:pass
        output=json.loads(path.read_bytes()) if path.is_file() else dict(ctx,stage='bootstrap',status='incomplete')
        need(all(output[k]==v for k,v in ctx.items()))
        success=not timed and child.returncode==0 and output.get('status')=='passed'
        if not success:
            output.pop('proof',None)
            output['status']='timeout' if timed else 'incomplete'
        output.update(elapsedSeconds=int(time.monotonic()-start))
        # No file upload: scoped diagnostics and native proof are printed once.
        print('RP1310 '+pack(output),flush=True)
        return 0 if success else 1
if __name__=='__main__':
    try:sys.exit(main())
    except Exception as exc:raise SystemExit('Reader gate: '+type(exc).__name__)

