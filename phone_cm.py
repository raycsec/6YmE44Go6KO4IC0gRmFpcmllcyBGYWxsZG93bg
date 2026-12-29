"""One approved Codemagic iPhone launch. Report only numeric progress, never native logs."""
import contextlib, hashlib, io, json, math, os, re, signal, subprocess, sys, tempfile, time
from pathlib import Path

META={'branch': 'ci/cm-reader-five-1310', 'build': 15, 'driver': '806a26fa9e564de463cc9e10b6004933d55514864f64c54697665e1794dbc276', 'engine': 'ef482ecc24e3d6fb5c1c074472b63b252ea6c9e62eea4662ca5c031025f47bf8', 'fixture': '5ade13f016577e3dd073a194275454358cb77ddf4eb43ae98c1ba6938c43f7f8', 'methods': {'1': 'testReader10RateAndHideReturnToPrompt', '3': 'testReader10HelpTextZoomAndFreshVisit', '4': 'testColdSettingsFirstHit', '5': 'testColdSettingsStable', '9': 'testCutinAndTextPlacementResetOnlyCurrentLayer'}, 'neutral': '498be370acef45b1ec49fdd86ed9fd90f2bf6c85473201b7ef523b2b12b21661', 'steps': {'1': [106, 110, 112, 113, 114]}, 'ui': '78c92a2f7171b49dee4d423a4fe6e2ea0dbb9f1db84fd355dd17c2dd48db2e16', 'version': '1.3.10'}
METHODS={int(k):v for k,v in META['methods'].items()}
STEPS={int(k):v for k,v in META['steps'].items()}
BRANCH='ci/cm-reader-five-1310'
SCHEMA='codemagic.reader.five.1310.v1'
ROOT=Path(__file__).resolve().parent
XCODE='Xcode 26.6\nBuild version 17F113'
RUNNER='run_r10reader.py'
def need(ok,message="invalid reader batch"):
    if not ok:raise ValueError('invalid phone trial')
def sha(data):return hashlib.sha256(data).hexdigest()
def pack(v):return json.dumps(v,sort_keys=True,separators=(',',':'),allow_nan=False)
def digest(v):return sha(pack(v).encode())
WORKFLOW='reader-five-1310'
OUTPUT=Path('/tmp/reader-five-1310.json')
CONFIG='32fb1d141bf26dd40823161484b7c531b5d8b290535509a89d9aa9776a00688b'
def checkout():
    paths={}
    for node in ROOT.iterdir():
        if node.name=='.git':continue
        need(node.resolve()==node and not node.is_symlink())
        paths[node.name]=node
    need(set(paths)=={'neutral','phone_cm.py','codemagic.yaml'})
    inventory(paths['neutral'])
    script=sha(paths['phone_cm.py'].read_bytes())
    cfg=paths['codemagic.yaml'].read_bytes()
    need(cfg.count(script.encode())==1 and sha(cfg.replace(script.encode(),b'@@DRIVER@@'))==CONFIG)
    return script,sha(cfg)
def gate(env):
    need(env.get('RF_DEVICE')=='iPhone' and env.get('RF_FREE_ONLY')=='true')
    need(env['CM_TRIGGER_SOURCE'].lower()=='api' and env['CM_BRANCH']==BRANCH==META['branch'])
    need(not env.get('CM_TAG') and not env.get('CM_PULL_REQUEST_NUMBER') and
         env.get('CM_PULL_REQUEST','').lower() in ('','false'))
    need(re.fullmatch(r'[0-9a-f]{40}',env['CM_COMMIT']) and re.fullmatch(r'[0-9a-f]{24}',env['CM_BUILD_ID']))
    need(Path(env['CM_BUILD_DIR']).resolve(strict=True)==ROOT)
    script=sha((ROOT/'phone_cm.py').read_bytes())
    config=sha((ROOT/'codemagic.yaml').read_bytes())
    return dict(schema=SCHEMA,job=env['CM_BUILD_ID'],workflow=WORKFLOW,sha=env['CM_COMMIT'],
                script=script,config=config,neutral=META['neutral'],fixture=META['fixture'],engine=META['engine'],
                family='iPhone',version='1.3.10',build=15,methods=list(METHODS),admitted=0)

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
import plistlib
TARGET="FairiesUITests"
def _test_plan(scratch):
    folder=scratch/"DerivedData"/"Build"/"Products"
    plans=list(folder.glob("*.xctestrun"))
    need(len(plans)==1,"missing or ambiguous test plan")
    plan=plans[0]
    need(plan.resolve()==scratch.resolve()/"DerivedData"/"Build"/"Products"/plan.name and plan.is_file() and not plan.is_symlink() and 0<plan.stat().st_size<4_194_304,
         "test plan outside scratch")
    payload=plan.read_bytes()
    obj=plistlib.loads(payload)
    # Non-plan schemes produce v1 with one top-level target. A v2 plan
    # must contain a single enabled configuration and the very same target.
    need(type(obj) is dict, "invalid plan")
    metadata=obj.get("__xctestrun_metadata__",{})
    need(type(metadata) is dict, "invalid test metadata")
    version=metadata.get("FormatVersion")
    need(type(version) in (int,str) and str(version) in ("1","2"), "unexpected plan schema")
    if str(version)=="1":
        keys=set(obj)-{"__xctestrun_metadata__","CodeCoverageBuildableInfos","ContainerInfo"}
        need(keys=={TARGET}, "unexpected flat targets")
        target=obj[TARGET]
        need(type(target) is dict and target.get("BlueprintName",TARGET)==TARGET, "unexpected flat bundle")
    else:
        config,=obj["TestConfigurations"]
        target,=config["TestTargets"]
        need(TARGET not in obj and config.get("IsEnabled",True) is True
             and target.get("BlueprintName")==TARGET,"unexpected configured target")
    need(target.get("IsUITestBundle") is True and target.get("IsEnabled",True) is True
         and not target.get("OnlyTestIdentifiers") and not target.get("SkipTestIdentifiers"),
         "unexpected test selection")
    return plan,sha(payload)

IDS=(1,3,4,5,9)
MODEL='iPhone 17 Pro'
def group(n):return ('IndependentReader10' if n in (1,3) else 'IndependentSettings10')
def selector(n):return '-only-testing:'+TARGET+'/'+group(n)+'/'+METHODS[n]
def bind(root,ctx,callbacks):
    inventory(root)
    ns=dict(__file__=str(root/RUNNER),__name__='reader_five',gate=gate,cm_context=ctx,
            SCHEMA=SCHEMA,XCODE=XCODE,**callbacks)
    code=(root/RUNNER).read_bytes()
    need(sha(code)==META['driver'])
    exec(compile(code,RUNNER,'exec'),ns)
    need(ns['verify'](root)==META['fixture'] and ns['NT1_UI']==META['ui'])
    need(tuple(METHODS)==IDS and ns['SCOPES']=={'iPhone':list(METHODS.values())})
    need(all(ns['TESTS'][i-1]==METHODS[i] and ns['NT1_GROUPS'][i-1]==group(i) for i in IDS))
    need({n:v for n,v in ns['NT1_ORDERS'].items() if n in IDS}==STEPS and not set(ns['NT1_HELD']).intersection(STEPS[1]))
    return ns

def build_cmd(ns,device,scratch):
    ns['ORDINAL']=None
    cmd=ns['invocation'](device,scratch)
    need([x for x in cmd if x.startswith(('-only-testing','-skip-testing'))]==[selector(i) for i in IDS])
    cmd=[x for x in cmd if not x.startswith('-only-testing:')]
    cmd[1]='build-for-testing'
    cmd[cmd.index('-resultBundlePath')+1]=str(scratch/'build.xcresult')
    need(not (scratch/'build.xcresult').exists())
    return cmd+['COMPILER_INDEX_STORE_ENABLE=NO']

def test_cmd(ns,device,scratch,n,attempt,registered):
    need(type(n)is int and n in IDS and type(attempt)is int and attempt in (1,2))
    need(_test_plan(scratch)==registered)
    ns['ORDINAL']=n
    original=ns['invocation'](device,scratch,attempt)
    need([x for x in original if x.startswith(('-only-testing','-skip-testing'))]==[selector(n)])
    path=scratch/('phone-%d-%d.xcresult'%(n,attempt))
    need(not path.exists() and not path.is_symlink())
    return ['xcodebuild','test-without-building','-xctestrun',str(registered[0]),
            '-destination',original[original.index('-destination')+1],'-destination-timeout','180',
            '-parallel-testing-enabled','NO',selector(n),'-resultBundlePath',str(path)]

def classify(ns,n,attempt,device,kind,runtime,raw,code,summary,details):
    need(type(code)is int and code in (0,65) and ns['ordinals']()=={n})
    passed=code==0
    state='passed' if passed else 'failed'
    wanted=[1,0,0,1] if passed else [0,1,0,1]
    keys=('passedTests','failedTests','skippedTests','totalTestCount')
    counts=[summary[k] for k in keys]
    need(all(type(v)is int for v in counts) and counts==wanted and summary['result']==state.title())
    target,=summary['devicesAndConfigurations']
    for part in (summary,target):
        need(all(type(part[k])is int and part[k]==v for k,v in zip(keys[:3],wanted[:3])))
        need(type(part.get('expectedFailures',0))is int and part.get('expectedFailures',0)==0)
        need(not any(part.get(k) for k in ('errors','crashes','testErrors')))
    need(ns['matches_device'](target['device'],device,runtime))
    if 'devices' in details:
        machine,=details['devices']
        need(ns['matches_device'](machine,device,runtime) and machine['osVersion']==target['device']['osVersion'])
    tests=[]
    def walk(node):
        if node.get('nodeType')=='Test Case':
            tests.append([node['name'].rsplit('/',1)[-1].split('(',1)[0],node['result']])
        for child in node.get('children',[]):walk(child)
    for node in details['testNodes']:walk(node)
    need(tests==[[METHODS[n],state.title()]])
    prefix="Test Case '-["+TARGET+"."+group(n)+" "+METHODS[n]+"]' "
    events=[]
    for index,line in enumerate(raw.splitlines(),1):
        line=line.strip()
        if not line.startswith('Test Case '):continue
        hit=re.fullmatch(re.escape(prefix)+r'(started|passed|failed)(?: \([0-9]+(?:\.[0-9]+)? seconds?\))?\.',line)
        need(hit)
        events.append([index,n,hit[1]])
    need([v[2]for v in events]==['started',state])
    proof,records=None,[]
    if passed:
        need(ns['verify_result'](summary,details,device,runtime)==[METHODS[n]])
        proof,records=ns['nt1_record'](raw,summary,details,'iPhone',attempt,device,kind,runtime)
    return dict(code=code,counts=counts,events=events,stdout=sha(raw.encode()),native=digest([summary,details]),
                status=state,proof=proof,records=records)

def worker(path,ctx):
    report=dict(ctx,metal=[],stage='bind',status='incomplete',model='',runtime='',rows=[],buildCode=None,plan='',clean=False)
    def flush():
        tmp=path.with_suffix('.next')
        tmp.write_text(pack(report),encoding='utf8')
        tmp.replace(path)
    def phase(s):report.update(stage=s);flush()
    def model(title,runtime):
        need(title==MODEL and re.fullmatch(r'com\.apple\.CoreSimulator\.SimRuntime\.iOS-26(?:-\d{1,2}){1,2}',runtime))
        report.update(model=title,runtime=runtime);flush()
    def metal_trace(codes):
        report.update(metal=codes)
        flush()
    def run_five(ns,family,device,tag,kind,runtime,scratch,read,sim):
        need(family=='iPhone' and ns['ordinals']()==set(IDS))
        def checked():ns['check_created'](sim,device,tag,kind,runtime,booted=True)
        phase('build')
        checked()
        build=subprocess.run(build_cmd(ns,device,scratch),cwd=ns['ROOT'],stdout=subprocess.PIPE,stderr=subprocess.STDOUT,timeout=800)
        report['buildCode']=build.returncode
        flush()
        build.check_returncode()
        plan=_test_plan(scratch)
        report['plan']=plan[1]
        for n in IDS:
            row=dict(ordinal=n,attempt=0,status='incomplete',initialAX=False)
            report['rows'].append(row)
            for attempt in (1,2):
                checked()
                cmd=test_cmd(ns,device,scratch,n,attempt,plan)
                row.update(attempt=attempt)
                phase('test')
                need(gate(os.environ)==ctx)
                begin=time.monotonic()
                out=subprocess.run(cmd,cwd=ns['ROOT'],stdout=subprocess.PIPE,stderr=subprocess.STDOUT,
                                   text=True,errors='replace',timeout=700)
                row.update(ms=int(1000*(time.monotonic()-begin)))
                phase('result')
                try:
                    def results(part):
                        return json.loads(read('xcrun','xcresulttool','get','test-results',part,'--path',cmd[-1]))
                    summary=results('summary')
                    details=results('tests')
                    if (attempt==1 and out.returncode==65 and
                       ns['startup_failure'](summary,details,out.stdout,device,runtime)):
                        row.update(initialAX=True)
                        flush()
                        checked()
                        sim('shutdown',device)
                        sim('bootstatus',device,'-b',timeout=600)
                        continue
                    checked()
                    result=classify(ns,n,attempt,device,kind,runtime,out.stdout,out.returncode,summary,details)
                    need(_test_plan(scratch)==plan and gate(os.environ)==ctx)
                    row.update(result)
                except (ValueError,TypeError,KeyError,IndexError,subprocess.SubprocessError,AssertionError):
                    row.update(invalid=True)
                flush()
                break
        need(_test_plan(scratch)==plan)
        phase('cleanup')
        return [METHODS[r['ordinal']] for r in report['rows'] if r['status']=='passed']
    flush()
    with tempfile.TemporaryDirectory(prefix='reader-five-') as folder:
        root=Path(folder).resolve()/'project'
        source=ROOT/'neutral'
        paths=inventory(source)
        for key in paths:
            target=root/key
            target.parent.mkdir(exist_ok=True,parents=True)
            target.write_bytes((source/key).read_bytes())
        ns=bind(root,ctx,dict(phase=phase,model=model,run_five=run_five,metal_trace=metal_trace))
        with contextlib.redirect_stdout(io.StringIO()),contextlib.redirect_stderr(io.StringIO()):
            ns['run']('iPhone')
        need(gate(os.environ)==ctx)
        need(all((root/k).resolve()==root/k and sha((root/k).read_bytes())==v for k,v in paths.items()))
    report.update(clean=True,stage='complete')
    if len(report['rows'])==5 and all(r['status']=='passed' for r in report['rows']):report['status']='passed'
    flush()

def main():
    need(sys.platform=='darwin')
    start=time.monotonic()
    ctx=gate(os.environ)
    need(checkout()==(ctx['script'],ctx['config']) and not OUTPUT.exists() and not OUTPUT.is_symlink())
    if len(sys.argv)==3 and sys.argv[1]=='worker':
        worker(Path(sys.argv[2]),ctx)
        return 0
    need(len(sys.argv)==1 and subprocess.check_output(['/usr/bin/git','rev-parse','HEAD'],cwd=ROOT,text=True,
         stderr=subprocess.DEVNULL).strip()==ctx['sha'])
    with tempfile.TemporaryDirectory(prefix='reader-result-') as td:
        path=Path(td)/'safe.json'
        child=subprocess.Popen([sys.executable,'-I','-B',str(ROOT/'phone_cm.py'),'worker',str(path)],start_new_session=True,
                               stdin=subprocess.DEVNULL,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
        timed=False
        try:child.wait(timeout=max(0,1920-(time.monotonic()-start)))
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
            output.pop('complete',None)
            output['status']='timeout' if timed else 'incomplete'
        output.update(elapsedSeconds=int(time.monotonic()-start))
        # No file upload: scoped diagnostics and native proof are printed once.
        need(checkout()==(ctx['script'],ctx['config']) and gate(os.environ)==ctx)
        envelope=pack(dict(receipt=output,digest=digest(output)))
        with OUTPUT.open('xb') as target:target.write(envelope.encode()+b'\n')
        print('RF10M2 '+envelope,flush=True)
        return 0 if success else 1
if __name__=='__main__':
    try:sys.exit(main())
    except Exception as exc:raise SystemExit('Reader gate: '+type(exc).__name__)

