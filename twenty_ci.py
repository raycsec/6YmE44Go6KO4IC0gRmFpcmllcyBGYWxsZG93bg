"""Manual CircleCI adapter. Only bounded, numeric diagnostics cross the simulator boundary."""
import contextlib,hashlib,io,json,math,os,platform,re,signal,subprocess,sys,tempfile,time
from pathlib import Path
CANDIDATE='02c2603f8655d9d1ad764a296a1c78c4be7945c7cd83ff806dbe176642d9e489'
TREE='cbf1416a77c89afe16e4b5ca805e6d7fd3674a7ae37cadd23caa53efaf355ad6'
DRIVER='3e99c130fcb78e65ae845baffe8e1b7589a482e79b33ed8972104d695854b2ae'
FIXTURE='207b067af9265dd1359eb94dd8c408624d4b1dcca8421d2f28597c325791f484'
UI='0f453a28972b803695e168b7008ae240f16b5c6ff69c3ecab46f1ef07a7d18b0'
ENGINE='959046ad6acdb7ba48e4132dbb9fc3edcba684b8'
BRANCH='ci/circle-twenty-139'
METHOD='testThirdTwentyPresetsRestoreWithoutCrossTalk'
WHO="Test Case '-[FairiesUITests.IndependentSettings10 "+METHOD+"]' "
RUNNER='run_r10reader.py'
ROOT=Path(__file__).resolve().parent
RESULT=Path('/tmp/twenty139.json')
CLOCK=Path('/tmp/twenty139-clock')
DEVELOPER='/Applications/Xcode-26.6.app/Contents/Developer'
XCODE='Xcode 26.6\nBuild version 17F113'
SCHEMA='circleci.twenty.v1'
ORDER=[*range(703,724),725,726]
VISITS=([(1,i) for i in range(1,11)]+[(2,i) for i in range(10,0,-1)]
        +[(2,1),(1,10),(1,2),(2,4),(1,2),(2,4),(1,2),(2,4)])
STAGES='checkout bind device metal discover create boot test summary details native cleanup complete'.split()
def need(x):
    if not x:raise ValueError('isolated input or result changed')
def sha(b):return hashlib.sha256(b).hexdigest()
def compact(v):return json.dumps(v,sort_keys=True,separators=(',',':'),allow_nan=False).encode()
def digest(v):return sha(compact(v))
def integer(x,lo,hi):return type(x)is int and lo<=x<=hi
def hex64(x):return type(x)is str and re.fullmatch('[0-9a-f]{64}',x) is not None
def context(job,workflow,revision):
    need(integer(job,1,10**18-1) and re.fullmatch('[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}',workflow))
    need(re.fullmatch('[a-f0-9]{40}',revision))
    return dict(schema=SCHEMA,provider='circleci',branch=BRANCH,sha=revision,job=job,workflow=workflow,
                candidate=CANDIDATE,neutral=TREE,fixture=FIXTURE,ui=UI,driver=DRIVER,engine=ENGINE,
                method=METHOD,family='iPhone',admitted=0)
def gate(env):
    need(env.get('CIRCLECI')=='true' and env.get('TW_EVENT')=='api' and env.get('TW_DEVICE')=='iPhone')
    need(env.get('TW_BRANCH')==env.get('CIRCLE_BRANCH')==BRANCH)
    need(env.get('TW_REVISION')==env['CIRCLE_SHA1'])
    need(not any(env.get(k)for k in ('CIRCLE_TAG','CIRCLE_PULL_REQUEST','CIRCLE_PULL_REQUESTS')))
    need(re.fullmatch('[1-9][0-9]{0,17}',env['CIRCLE_BUILD_NUM']))
    return context(int(env['CIRCLE_BUILD_NUM']),env['CIRCLE_WORKFLOW_ID'],env['CIRCLE_SHA1'])

def inventory(root):
    need(root.is_dir() and root.resolve()==root and not root.is_symlink())
    files={}
    for p in root.rglob('*'):
        need(not p.is_symlink() and p.resolve()==p)
        if p.is_dir():continue
        need(p.is_file() and 0<p.stat().st_size<=2_000_000)
        files[p.relative_to(root).as_posix()]=sha(p.read_bytes())
    need(len(files)==118 and digest(files)==TREE and files[RUNNER]==DRIVER)
    return files

def projected(raw):
    need(sha(raw)==DRIVER)
    code=raw.decode()
    def replace(a,b):
        nonlocal code
        need(code.count(a)==1)
        code=code.replace(a,b)
    replace('''    need(family in MODELS and platform.system()=="Darwin" and os.environ.get("GITHUB_ACTIONS")=="true"
         and os.environ.get("GITHUB_EVENT_NAME")=="push" and os.environ.get("GITHUB_REF")==BRANCH,
         "only the isolated macOS simulator branch may execute")''','''    need(family in MODELS and family=="iPhone" and platform.system()=="Darwin" and
         gate(os.environ)==circle_context,"manual CircleCI approval and exact branch required")''')
    replace('glob("Xcode_26*.app")','glob("Xcode-26.6.app")')
    replace('    print("Fixture",stamp,read("xcodebuild","-version"),flush=True)','''    need(os.environ["DEVELOPER_DIR"]==DEVELOPER and read("xcodebuild","-version")==XCODE,"wrong Xcode")
    print("Fixture",stamp,XCODE,flush=True)''')
    replace('''    run=os.environ.get("GITHUB_RUN_ID","");retry=os.environ.get("GITHUB_RUN_ATTEMPT","")
    commit=os.environ.get("GITHUB_SHA","")''','''    need(gate(os.environ)==circle_context,"job identity changed")
    run=str(circle_context["job"]);retry="1"
    commit=circle_context["sha"]''')
    replace('key=nt1_hash([NT1_SUITE,run,','key=nt1_hash([SCHEMA,circle_context["workflow"],NT1_SUITE,run,')
    for token,stage in [('    xcodes=[','device'),('    installed=require_metal','metal'),
        ('    before=available_devices(sim)','discover'),('    device=str(uuid.UUID(sim("create"','create'),
        ('        sim("bootstatus",device,"-b",timeout=600)\n        with TemporaryDirectory','boot'),
        ('        summary=report("summary")','summary'),('        details=report("tests")','details'),
        ('        nt1_record(outcome.stdout','native')]:
        space=token[:len(token)-len(token.lstrip())]
        replace(token,space+'phase("'+stage+'")\n'+token)
    replace('    print("Using",title,runtime,flush=True)','    model(title,runtime)\n    print("Using",title,runtime,flush=True)')
    replace('        guard_summary(summary,attempt)','        observe_summary(summary)\n        guard_summary(summary,attempt)')
    replace('        try:\n            outcome=subprocess.run(command,','        try:\n            starting(attempt)\n            outcome=subprocess.run(command,')
    need('GITHUB_' not in code)
    return code

def bind(root,ctx,callbacks):
    inventory(root)
    ns=dict(__name__='manual_twenty',__file__=str(root/RUNNER),gate=gate,SCHEMA=SCHEMA,
            DEVELOPER=DEVELOPER,XCODE=XCODE,circle_context=ctx,**callbacks)
    exec(compile(projected((root/RUNNER).read_bytes()),RUNNER,'exec'),ns)
    need(ns['verify'](root)==FIXTURE and ns['SCOPES']=={'iPhone':[METHOD]})
    need(ns['NT1_UI']==UI and ns['NT1_ORDERS'][7]==ORDER and list(ns['NT1_HELD'])==ORDER)
    need(ns['NT1_SUITE']=='r10reader' and ns['TESTS'][6]==METHOD)
    return ns

def blank(attempt=0):
    return dict(attempt=attempt,event='none',ms=None,visits=0,visitOK=True,markers=0,last=[],markOK=True,
                preset=[],issues=[],counts=[],code=None)
def issue(d,point):
    # Never store the message, labels, selected filename, path, actor, or app identifier.
    if len(d['issues'])>=5:return
    record=[point[i]for i in (0,1,2,4,5,7)]
    if record not in d['issues']:d['issues'].append(record)

def note(d,s,point):
    if s.startswith(WHO):
        v=s[len(WHO):]
        if v=='started.' and d['event']=='none':d['event']='started'
        elif (m:=re.fullmatch(r'(passed|failed) \(([0-9]{1,4}(?:\.[0-9]+)?) seconds?\)\.',v)) and d['event']=='started':
            d['event']=m[1];d['ms']=round(float(m[2])*1000)
        else:d['event']='invalid'
    elif s.startswith('RECHECK twenty '):
        i=d['visits']
        m=re.fullmatch(r'RECHECK twenty ([12]) ([1-9]|10) ([1-7])',s)
        if not m or i>=196 or d['event']!='started' or tuple(map(int,m.groups()))!=(*VISITS[i//7],i%7+1):d['visitOK']=False
        elif d['visitOK']:d['visits']+=1
    elif s.startswith('RECHECK preset '):
        m=re.fullmatch(r'RECHECK preset ([12]) ([1-9]|10) ([0-9]{1,2}) ([0-9]{1,5}) ([0-3])',s)
        if m and not d['preset'] and 0<=int(m[3])<=min(14,int(m[4])) and 0<int(m[4]):d['preset']=list(map(int,m.groups()))
    elif s.startswith('NT1 '):
        m=re.fullmatch(r'NT1 [1-9]\d{15} ([1-9]\d{0,2}) (before|held|action|result|begin|end)',s)
        if not m or d['event']!='started':d['markOK']=False
        elif m[2] in ('begin','end'):
            if int(m[1])!=7:d['markOK']=False
        elif d['markOK']:
            index=d['markers']
            phase={'before':1,'action':2,'result':3,'held':4}[m[2]]
            if index>=69 or ORDER[index//3]!=int(m[1]) or not (phase==index%3+1 or (phase==4 and index%3==0)):d['markOK']=False
            else:d.update(markers=index+1,last=[int(m[1]),phase])
    elif 'error:' in s or 'XCTFail' in s or 'XCTAssert' in s:
        issue(d,point(s[:8192],7))
    else:return False
    return True

def summarize(d,summary,point):
    counts=[summary.get(k)for k in ('passedTests','failedTests','skippedTests','totalTestCount')]
    if all(integer(x,0,1) for x in counts) and sum(counts[:3])==counts[3]:d['counts']=counts
    for item in (summary.get('testFailures')or[])[:10]:
        if type(item)is dict and METHOD in str(item.get('testName','')):
            issue(d,point(str(item.get('failureText',''))[:8192],7))

def verifyproof(ctx,runtime,head,methods):
    need(re.fullmatch(r'com\.apple\.CoreSimulator\.SimRuntime\.iOS-26(?:-[0-9]{1,2}){1,2}',runtime))
    need(type(head)is dict and type(methods)is list and len(methods)==1)
    key=digest([SCHEMA,ctx['workflow'],'r10reader',str(ctx['job']),1,ctx['sha'],'iPhone',runtime,FIXTURE,UI])
    need(integer(head['lines'],1,10**9) and integer(head['attempt'],1,2))
    need(all(hex64(head[k])for k in ('stdout','native')) and head['stdout']!=head['native'])
    need(compact(head)==compact(dict(v=1,n=1,lines=head['lines'],attempt=head['attempt'],key=key,
        stdout=head['stdout'],native=head['native'],records=digest(methods))))
    need(type(methods[0])is list and len(methods[0])==7)
    m,a,b,seq,x,y,nonce=methods[0]
    need(all(integer(z,1,head['lines'])for z in (m,a,b,x,y)) and m==7 and a<b<x<y and hex64(nonce))
    need(type(seq)is list and len(seq)==69)
    for i,(offset,number,phase)in enumerate(seq):
        need(type(offset)is int and b<offset<x and number==ORDER[i//3] and type(number)is int and type(phase)is int)
        need(phase==i%3+1 or (phase==4 and i%3==0))
        b=offset
def evidence(lines,ctx,runtime,d):
    need(lines[0]=='Fixture '+FIXTURE+' Xcode 26.6' and lines[1]=='Build version 17F113')
    need([v for v in lines if v.startswith('Using ')]==['Using iPhone 17 Pro '+runtime])
    need([v for v in lines if v.startswith('RECHECK method ')]==['RECHECK method '+METHOD+' '+k for k in ('started','passed')])
    results=[v for v in lines if v.startswith('Result ')]
    need(len(results)==2 and results[0].startswith('Result 0 ') and results[1].startswith('Result target '))
    need(compact(json.loads(results[0][9:]))==compact(dict(result='Passed',passedTests=1,failedTests=0,skippedTests=0,totalTestCount=1)))
    prefix,version=results[1].rsplit(' iOS Simulator ',1)
    need(re.fullmatch(re.escape(runtime.split('.iOS-')[1].replace('-','.'))+r'(?:\.\d+)*',version))
    need(compact(json.loads(prefix[14:]))==compact(dict(passedTests=1,failedTests=0,skippedTests=0,expectedFailures=0)))
    need(json.loads(lines[-1])==dict(family='iPhone',model='iPhone 17 Pro',runtime=runtime,fixtureSHA256=FIXTURE,tests=[METHOD]))
    need(not any(v.startswith(('Test issue ','Traceback (','##[error]'))for v in lines))
    head,=[json.loads(v[10:]) for v in lines if v.startswith('NT1 PROOF ')]
    methods=[json.loads(v[11:])for v in lines if v.startswith('NT1 METHOD ')]
    verifyproof(ctx,runtime,head,methods)
    need(head['attempt']==d['attempt'])
    need([v for v in lines if v.startswith('NT1 STATUS ')]==['NT1 STATUS '+str(head['attempt'])+' 7 726 3 1'])
    need(d['event']=='passed' and d['markOK'] and d['markers']==69 and d['last']==[726,3] and d['code']==0)
    need(d['counts']==[1,0,0,1])
    return dict(proof=head,methods=methods)

def save(report,ext='.next'):
    tmp=RESULT.with_suffix(ext)
    with tmp.open('xb') as fd:fd.write(compact(report)+b'\n')
    tmp.replace(RESULT)

class Commands:
    def __init__(self,report,point,flush):self.report,self.point,self.flush=report,point,flush
    def __getattr__(self,k):return getattr(subprocess,k)
    def run(self,args,**kwargs):
        if list(args[:2])!=['xcodebuild','test']:return subprocess.run(args,**kwargs)
        need([t for t in args if t.startswith(('-only-testing','-skip-testing'))]==
            ['-only-testing:FairiesUITests/IndependentSettings10/'+METHOD])
        d=self.report['diagnostic']
        need(d['attempt'] in (1,2) and d['event']=='none')
        need(kwargs.pop('timeout')==7200)
        parts=[]
        # The parent owns the single, shorter deadline, including component setup.
        with subprocess.Popen(args,**kwargs)as command:
            for line in command.stdout:
                parts.append(line)
                if note(d,line.strip(),self.point):self.flush()
            d['code']=command.wait()
        self.flush()
        return subprocess.CompletedProcess(args,d['code'],''.join(parts))

def execute(report,ctx):
    def flush():save(report)
    def phase(s):
        need(s in STAGES)
        report['stage']=s;flush()
    def model(name,runtime):
        need(name=='iPhone 17 Pro' and re.fullmatch(r'com\.apple\.CoreSimulator\.SimRuntime\.iOS-26(?:-[0-9]{1,2}){1,2}',runtime))
        report['runtime']=runtime
    def starting(attempt):
        prev=report['diagnostic']
        need(attempt==prev['attempt']+1 and attempt in (1,2))
        if attempt==2:need(prev['event']=='none' and not prev['markers'] and not prev['visits'] and prev['code']==65)
        report['diagnostic']=blank(attempt);phase('test')
    def observed(summary):
        summarize(report['diagnostic'],summary,ns['guard_point'])
        flush()
    phase('bind')
    with tempfile.TemporaryDirectory(prefix='twenty-')as folder:
        source=ROOT/'neutral'
        paths=inventory(source)
        work=Path(folder).resolve()/'project'
        for key in paths:
            dst=work/key
            dst.parent.mkdir(exist_ok=True,parents=True);dst.write_bytes((source/key).read_bytes())
        ns=bind(work,ctx,dict(phase=phase,model=model,starting=starting,observe_summary=observed))
        ns['subprocess']=Commands(report,ns['guard_point'],flush)
        buf=io.StringIO()
        with contextlib.redirect_stdout(buf),contextlib.redirect_stderr(io.StringIO()):
            ns['run']('iPhone')
        phase('cleanup')
        need(all(not(work/k).is_symlink() and (work/k).resolve()==work/k and sha((work/k).read_bytes())==v for k,v in paths.items()))
        record=evidence(buf.getvalue().splitlines(),ctx,report['runtime'],report['diagnostic'])
    report.update(status='passed',stage='complete',**record)

def initial(ctx):
    return dict(ctx,status='incomplete',stage='checkout',elapsedSeconds=0,runtime='',diagnostic=blank())

def supervise(command,start):
    child=subprocess.Popen(command,start_new_session=True,stdin=subprocess.DEVNULL,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
    try:
        child.wait(timeout=max(0,2330-(time.monotonic()-start)))
        return 'passed' if child.returncode==0 else 'incomplete'
    except subprocess.TimeoutExpired:
        for sig in (signal.SIGTERM,signal.SIGKILL):
            try:os.killpg(child.pid,sig)
            except ProcessLookupError:pass
            try:child.wait(timeout=6);break
            except subprocess.TimeoutExpired:pass
        return 'timeout'

def main():
    need(sys.platform=='darwin' and sys.argv[1:] in ([],['worker']))
    ctx=gate(os.environ)
    start=float(CLOCK.read_text(encoding='ascii'))
    need(math.isfinite(start) and 0<=time.monotonic()-start<2330)
    if sys.argv[1:]:
        report=json.loads(RESULT.read_bytes())
        need(report==initial(ctx))
        try:execute(report,ctx)
        except Exception:
            save(report,'.rejected')
            return 1
        save(report)
        return 0
    need(not RESULT.exists() and not RESULT.is_symlink())
    save(initial(ctx))
    need(subprocess.check_output(['/usr/bin/git','rev-parse','HEAD'],text=True,stderr=subprocess.DEVNULL).strip()==ctx['sha'])
    status=supervise([sys.executable,'-I','-B',str(ROOT/'twenty_ci.py'),'worker'],start)
    final=json.loads(RESULT.read_bytes())
    need(all(final[k]==v for k,v in ctx.items()))
    if status!='passed' or final['status']!='passed':
        final['status']='timeout' if status=='timeout' else 'incomplete'
        final.pop('methods',None);final.pop('proof',None)
        if final['stage']=='complete':final['stage']='cleanup'
    final['elapsedSeconds']=int(time.monotonic()-start)
    save(final,'.final')
    print('Twenty',final['status'],final['stage'],final['elapsedSeconds'],'s')
    return 0 if final['status']=='passed' else 1
if __name__=='__main__':
    try:sys.exit(main())
    except Exception as err:raise SystemExit('Circle stage: '+type(err).__name__)
