"""CircleCI manual iOS device pair. Only synthetic note probes and numeric receipts."""
import contextlib,hashlib,io,json,os,platform,re,signal,subprocess,sys,tempfile,time
from pathlib import Path
BRANCH='ci/circle-notes-1310'
CANDIDATE='0cd8af68219f8ad2dc991c0afce7013a7afe4765a63f9f847d1dc02864f03ffa'
TREE='3464a1fde9d2e5089d41f51d181afe39ab4e266c1b79c3d63e363a250b4c3a9f'
DRIVER='fd612fe6cbde0f1fca11c1b339750697d0ca3a64dae8c61e06aec80e3e7ecac6'
FIXTURE='902ac76fdd25c1a34e1481523d13a7bfdcc22a8e21677334ab39b07b20a73318'
PLAN='a673a706cfd388abfbc118b1a7babcf9e82985d4c5ff6ef4b245d234b252120a'
RUNNER='run_notes.py'
CLOCK=Path('/tmp/notes1310-clock')
RESULT=Path('/tmp/notes1310.json')
BASE=Path(__file__).resolve().parent
XCODE='Xcode 26.6\nBuild version 17F113'
DEVELOPER='/Applications/Xcode-26.6.app/Contents/Developer'
TESTS=['testNotes1310Boundary','testNotes1310Foot','testNotes1310Guide']
FAMILIES=('iPhone','iPad')

def need(ok):
    if not ok:raise ValueError('neutral check failed')
def sha(b):return hashlib.sha256(b).hexdigest()
def compact(x):return json.dumps(x,sort_keys=True,separators=(',',':'),ensure_ascii=False).encode()
def digest(x):return sha(compact(x))

def gate(family,env):
    need(env.get('CIRCLECI')=='true' and env.get('NT_EVENT')=='api' and env.get('NT_BRANCH')==BRANCH)
    need(family in FAMILIES and env.get('CIRCLE_BRANCH')==BRANCH)
    need(not any(env.get(k) for k in ('CIRCLE_TAG','CIRCLE_PULL_REQUEST','CIRCLE_PULL_REQUESTS')))
    rev=env['CIRCLE_SHA1']
    need(env['NT_REVISION']==rev and re.fullmatch('[0-9a-f]{40}',rev))
    need(re.fullmatch('[1-9][0-9]{0,17}',env['CIRCLE_BUILD_NUM']))
    need(re.fullmatch('[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}',env['CIRCLE_WORKFLOW_ID']))
    return dict(origin='circleci',family=family,attempt=1,run=int(env['CIRCLE_BUILD_NUM']),sha=rev)

def inventory(root):
    need(root.resolve()==root and root.is_dir())
    paths={}
    for p in root.rglob('*'):
        need(not p.is_symlink() and p.resolve()==p)
        if p.is_dir():continue
        need(p.is_file() and 0<p.stat().st_size<=2_000_000)
        paths[p.relative_to(root).as_posix()]=sha(p.read_bytes())
    need(len(paths)==118 and digest(paths)==TREE and paths[RUNNER]==DRIVER)
    return paths

def projected(code):
    need(sha(code)==DRIVER)
    source=code.decode()
    def replace(a,b):
        nonlocal source
        need(source.count(a)==1)
        source=source.replace(a,b)
    replace('glob("Xcode_26*.app")','glob("Xcode-26.6.app")')
    replace("    ctx=gate(family,os.environ)","    ctx=gate(family,os.environ)\n    step('verify')")
    replace("            def committed():","            trace(read_notes_phases(library))\n            def committed():")
    # Shared derived data, independent result bundles and fresh simulator identities.
    replace('str(scratch/"DerivedData")','str(shared)')
    replace('app=scratch/"DerivedData/Build/Products/Debug-iphonesimulator/Fairies.app"',
            'app=shared/"Build/Products/Debug-iphonesimulator/Fairies.app"')
    # The product belongs to this job's DerivedData. Only the result bundle
    # is per device. Verify both arguments and the resolved product, including
    # on the incremental build, before simctl is allowed to install anything.
    replace('app.resolve().is_relative_to(scratch.resolve())','app.resolve().is_relative_to(shared.resolve())')
    replace('    output=photo_command(subprocess.run,args,',"""    need(shared==ROOT.parent/"DerivedData" and shared.resolve()==shared and
         not shared.is_symlink() and shared!=scratch.resolve() and
         args.count("-derivedDataPath")==1 and Path(args[args.index("-derivedDataPath")+1])==shared and
         args.count("-resultBundlePath")==1 and
         Path(args[args.index("-resultBundlePath")+1])==scratch/"Photo-build.xcresult",
         "invalid build roots")
    output=photo_command(subprocess.run,args,""")
    replace('    need(app.is_dir() and app.resolve()',"""    step("product")
    need(shared.is_dir() and shared.resolve()==shared and app.resolve()==app and
         (app/"Info.plist").is_file() and (app/"Info.plist").resolve()==app/"Info.plist",
         "non-local product")
    need(app.is_dir() and app.resolve()""")
    replace('    info=plistlib.loads(', '    step("plist")\n    info=plistlib.loads(')
    replace("            args[1]='test-without-building'", """            step("reuse")
            need(shared.is_dir() and shared.resolve()==shared and
                 args.count("-derivedDataPath")==1 and Path(args[args.index("-derivedDataPath")+1])==shared and
                 args.count("-resultBundlePath")==1 and
                 Path(args[args.index("-resultBundlePath")+1])==scratch/"UI.xcresult",
                 "invalid test roots")
            args[1]='test-without-building'""")
    for anchor,stage in [('    before=available_devices(sim)','discover'),("    udid=str(uuid.UUID(sim(","create"),
            ("        sim('bootstatus'",'boot'),('            photos_setup(','prebuild'),
            ('    sim("install",','install'),('    sim("privacy",','privacy'),
            ('            home=Path(sim(','container'),('            existing=notes_index(','baseline'),
            ('            output=subprocess.run(args,cwd=ROOT','test'),
            ('            measured(output,args,stamp','result'),("        return json.loads(read('xcrun','xcresulttool'",'xcresult'),
            ('                return notes_album(library,root,existing)','album'),
            ('    lines=proof(output.stdout','proof')]:
        pad=anchor[:len(anchor)-len(anchor.lstrip())]
        replace(anchor,pad+'step("'+stage+'")\n'+anchor)
    replace('    tag=\'PhotoProbe-','    picked(title,runtime)\n    tag=\'PhotoProbe-')
    return source

def bind(root,shared,step,picked):
    hashes=inventory(root)
    script=projected((root/RUNNER).read_bytes())
    ns=dict(__name__='circle_notes',__file__=str(root/RUNNER),shared=shared,step=step,picked=picked)
    exec(compile(script,RUNNER,'exec'),ns)
    ns['gate']=gate
    need(ns['verify'](root)==FIXTURE and ns['PLAN_SHA']==PLAN and ns['TESTS']==TESTS)
    return ns,hashes

def tools():
    os.environ['DEVELOPER_DIR']=DEVELOPER
    need(Path(DEVELOPER).is_dir())
    def checked(*args,timeout=60):
        return subprocess.run(args,capture_output=True,check=True,text=True,timeout=timeout).stdout.strip()
    need(checked('/usr/bin/xcodebuild','-version')==XCODE)
    args=['/usr/bin/xcrun','--no-cache','--sdk','iphonesimulator','metal','--version']
    if subprocess.run(args,capture_output=True,timeout=60).returncode:
        checked('/usr/bin/xcodebuild','-downloadComponent','metalToolchain',timeout=300)
        checked(*args)

def note(row,line):
    # Retain only whitelisted method, action and phase numbers. Never emit raw console text.
    case=re.fullmatch(r"Test Case '-\[(?:FairiesUITests\.)?FairiesUITests (test\w+)\]' (started|passed|failed|skipped)(?: \([0-9.]+ seconds?\))?\.",line)
    if case and case[1] in TESTS:
        m=TESTS.index(case[1])+1
        row['events'].append([m,case[2]])
        if case[2]=='started':row['method']=m
        if case[2] in ('failed','skipped'):row['failed'].append([m,*row['last'].get(str(m),[0,0])])
        return True
    hit=re.fullmatch(r'NT310 [1-9][0-9]{14} ([123]) ([0-9]{1,2}) 0 0 \2 ([1239])',line)
    if hit and int(hit[2])<=14:
        row['last'][hit[1]]=[int(hit[2]),int(hit[3])]
        return True
    state=re.fullmatch(r'N3 ([123]) ([0-9]|1[0-4]) ([1-9]|1[0-6]) ([0-4])',line)
    if state and int(state[1])==row.get('method'):
        record=list(map(int,state.groups()))
        probe=row.setdefault('probe',[])
        if len(probe)<192 and record not in probe:
            probe.append(record)
            return True
        return False
    if 'error:' in line:
        row['errors']=row.get('errors',0)+1
        site=re.search(r'FairiesUITests.swift:(\d{1,6}):',line)
        if site and len(row['uiLines'])<8:row['uiLines'].append(int(site[1]))
        lower=line.lower()
        category=next((k for k,terms in enumerate((
            ('not running','not foreground','not foregrounded'),
            ('no matches','not found','does not exist','not exist'),
            ('multiple matches','multiple matching'),
            ('not hittable','not interactable'),
            ('timeout','timed out'),
            ('crashed','crash report','unexpectedly exited'),
            ('failed to get','failed to obtain','snapshot'),
            ('threw error','caught error')
        ),1) if any(t in lower for t in terms)),0)
        if row.get('method') in (1,2,3):
            codes=row.setdefault('codes',[])
            if len(codes)<8:codes.append([row['method'],category])
        if 'timeout' in lower or 'timed out' in lower:row['timedOut']=True
        if 'signing' in lower:row['signingIssue']=True
        if 'metal' in lower:row['metalIssue']=True
    return False

class Commands:
    def __init__(self,row,flush):self.row,self.flush=row,flush
    def __getattr__(self,name):return getattr(subprocess,name)
    def run(self,args,**opts):
        if args[:2] not in (['xcodebuild','test-without-building'],['xcodebuild','build-for-testing']):
            return subprocess.run(args,**opts)
        opts.pop('timeout',None)  # A single supervising process owns the shorter 40-minute limit.
        fragments=[]
        with subprocess.Popen(args,**opts) as cmd:
            for line in cmd.stdout:
                fragments.append(line)
                if note(self.row,line.strip()):self.flush()
            status=cmd.wait()
        self.row['compileExit' if args[1]=='build-for-testing' else 'testExit']=status
        self.flush()
        return subprocess.CompletedProcess(args,status,''.join(fragments))

def evidence(lines,ns,ctx,row):
    head,=[json.loads(s[12:]) for s in lines if s.startswith('NT310 PROOF ')]
    methods=[json.loads(s[13:]) for s in lines if s.startswith('NT310 METHOD ')]
    need([s for s in lines if s.startswith('Result ')]==['Result 0 '+compact(dict(passedTests=3,failedTests=0,skippedTests=0,totalTestCount=3)).decode()])
    need(all(re.fullmatch('[0-9a-f]{64}',head[k]) for k in ['album','native','stdout']))
    need(head==dict(ctx,format=1,fixture=FIXTURE,ui=ns['EXPECTED'][ns['UI']],plan=PLAN,
        logical=ns['LOGICAL'],runtime=row['runtime'],lines=head['lines'],n=3,saved=15,album=head['album'],
        records=digest(methods),native=head['native'],stdout=head['stdout']))
    need(len(methods)==3 and sorted(m[0] for m in methods)==[1,2,3])
    need(row['events']==[[m[0],kind] for m in methods for kind in ['started','passed']])
    need(all(len(m[4])==43 for m in methods))
    row.update(proof=head,methods=methods)

def save(report):
    path=RESULT.with_suffix('.pending')
    with path.open('xb') as fd:fd.write(compact(report)+b'\n')
    path.replace(RESULT)

def pair(report):
    def flush():save(report)
    report['stage']='python';report['python']=list(sys.version_info[:3]);flush()
    need(sys.version_info>=(3,9))
    report['stage']='tools';flush()
    tools()
    with tempfile.TemporaryDirectory(prefix='circle-notes-') as folder:
        shared=Path(folder).resolve()/'DerivedData'
        original=BASE/'neutral'
        paths=inventory(original)
        # Xcode may add workspace files. Verify a clean source before each
        # invocation, retaining one working path to reuse the first compilation.
        work=Path(folder).resolve()/'project'
        for key in paths:
            dst=work/key
            dst.parent.mkdir(exist_ok=True,parents=True)
            dst.write_bytes((original/key).read_bytes())
        for family in FAMILIES:
            row=dict(family=family,status='incomplete',stage='bind',events=[],failed=[],last={},uiLines=[])
            row['buildMode']='incremental' if shared.is_dir() else 'fresh'
            report['stage']=family
            report['families'].append(row)
            flush()
            def step(name):
                row['stage']=name
                flush()
                print('NOTES',family,name,flush=True,file=sys.__stdout__)
            def picked(title,runtime):row.update(model=title,runtime=runtime)
            def verify_work(_):
                need(all((work/key).resolve()==work/key and sha((work/key).read_bytes())==value for key,value in paths.items()))
                return FIXTURE
            try:
                ns,observed=bind(original,shared,step,picked)
                need(observed==paths)
                def trace(values):
                    row["checkpoints"]=values
                    flush()
                ns["trace"]=trace
                ns.update(ROOT=work,verify=verify_work,subprocess=Commands(row,flush))
                log=io.StringIO()
                with contextlib.redirect_stdout(log),contextlib.redirect_stderr(io.StringIO()):
                    ns['run'](family)
                verify_work(work)
                evidence(log.getvalue().splitlines(),ns,gate(family,os.environ),row)
                row.update(stage='complete',status='passed')
            except Exception as error:
                row['failure']=type(error).__name__
                if isinstance(error,subprocess.CalledProcessError):row['statusCode']=error.returncode
            flush()
    return all(r['status']=='passed' for r in report['families']) and len(report['families'])==2

def main():
    need(sys.platform=='darwin' and sys.argv[1:] in ([],['worker']))
    ctx=gate('iPhone',os.environ)
    start=float(CLOCK.read_text('ascii'))
    need(0<=time.monotonic()-start<2350)
    if sys.argv[1:]==['worker']:
        report=json.loads(RESULT.read_bytes())
        need(report['job']==ctx['run'] and report['sha']==ctx['sha'] and not report['families'])
        try:
            if pair(report):report.update(stage='complete',status='passed')
        except Exception as err:report['failure']=type(err).__name__
        save(report)
        return 0 if report['status']=='passed' else 1
    need(not RESULT.exists() and not RESULT.is_symlink())
    report=dict(schema='circleci.notes.v4',candidate=CANDIDATE,tree=TREE,provider='circleci',
        workflow=os.environ['CIRCLE_WORKFLOW_ID'],job=ctx['run'],sha=ctx['sha'],families=[],
        admitted=0,status='incomplete',stage='checkout')
    save(report)
    need(subprocess.check_output(['/usr/bin/git','rev-parse','HEAD'],stderr=subprocess.PIPE,text=True).strip()==ctx['sha'])
    proc=subprocess.Popen([sys.executable,'-I','-B',str(BASE/'notes_ci.py'),'worker'],
                          start_new_session=True,stderr=subprocess.DEVNULL,stdout=subprocess.DEVNULL)
    timed=False
    try:proc.wait(timeout=max(1,2350-(time.monotonic()-start)))
    except subprocess.TimeoutExpired:
        timed=True
        try:os.killpg(proc.pid,signal.SIGTERM)
        except ProcessLookupError:pass
        try:proc.wait(timeout=6)
        except subprocess.TimeoutExpired:
            try:os.killpg(proc.pid,signal.SIGKILL)
            except ProcessLookupError:pass
            proc.wait(timeout=6)
    final=json.loads(RESULT.read_bytes())
    if timed:final['status']='timeout'
    elif proc.returncode!=0:final['status']='incomplete'
    final['elapsedSeconds']=int(time.monotonic()-start)
    with RESULT.with_suffix('.final').open('xb') as output:output.write(compact(final)+b'\n')
    RESULT.with_suffix('.final').replace(RESULT)
    print('Neutral notes',final['status'],final['stage'],final['elapsedSeconds'],'s')
    return 0 if final['status']=='passed' else 1

if __name__=='__main__':
    try:sys.exit(main())
    except Exception as exc:raise SystemExit('Circle stage: '+type(exc).__name__)
