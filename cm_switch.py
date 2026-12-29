"""Offline neutral runner. One simulator-only compile, two isolated result bundles."""
from __future__ import annotations
import contextlib,hashlib,io,json,os,platform,re,signal,subprocess,sys,tempfile,time,uuid
from pathlib import Path
BASE=Path(__file__).resolve().parent
OUT=Path('/tmp/switch34')
BRANCH='ci/cm-switch-1310'
FLOW='switch-1310'
WORK=('iPad','iPhone')
STEPS='source xcode metal metal-install metal-recheck model build boot marker test summary tests native nt1 complete'.split()
MODELS={'iPhone':'iPhone 17 Pro','iPad':'iPad Pro 11-inch (M5)'}
RUNTIME='com.apple.CoreSimulator.SimRuntime.iOS-26-5'
IDS={'iPad':[4,9],'iPhone':[4,9]}
ORDER={4:[433,434,435,436]}
PLAN='2cb67802dcbcc67fbc24534358e697d6cd84d0196b5848cc048ea7a45c9354d2'
INPUTS='49aa163a6827badfae641a1eaee53d55a6a951a6fde95c80bf12a34de0435c06'
FIXTURE='9b729a28078c051b383b8fbc09aaf1f9dda3073803aef5f1803305dfe9066360'
UI='c5f2334edecb12efc3b9bdf0e4d869eadde845a9640c53707af4ed9c105df11a'
ENGINE='72893d20c4543dacda19ac406a6fce22c4c6ce27'
RUNNER='0d65e115bafea4a53a65922ff3db3a61f4b67ce13f9307ffaf6e3737d69c2e6e'
KEYS=[('ReaderKeyboardEnabled', '键盘快捷键', 'キーボードショートカット', True), ('ReaderSwapPaceKeys', '键盘互换 A 和 F', 'キーボードの A と F を入れ替える', False), ('ReaderMouseEnabled', '鼠标操作', 'マウス操作', True), ('ReaderReverseWheel', '反转阅读滚轮方向', '読書中のホイール操作を反転', False), ('ReaderGamepadEnabled', '手柄操作', 'コントローラ操作', True), ('ReaderSwapGamepadButtons', '手柄互换 A 和 B', 'コントローラの A と B を入れ替える', False)]

def require(value):
    if not value:raise ValueError('unexpected input')
def compact(x):
    return json.dumps(x,ensure_ascii=True,sort_keys=True,separators=(',',':'),allow_nan=False)
def sha(b):return hashlib.sha256(b).hexdigest()
def digest(x):return sha(compact(x).encode('ascii'))

def measure(specs,zh,ja):
    labels=[x for x in specs if x.get('Type')=='PSToggleSwitchSpecifier']
    masks=[0,0,0]
    for i,(k,cn,jp,default) in enumerate(KEYS):
        found=[x for x in labels if x.get('Key')==k]
        if len(found)==1 and found[0].get('Title')==cn and found[0].get('DefaultValue') is default:masks[0]|=1<<i
        if zh.get(cn)==cn:masks[1]|=1<<i
        if ja.get(cn)==jp:masks[2]|=1<<i
    return [3,min(len(specs),255),*masks]

def installed(sim,read,device):
    # A post-test check only. Never change any preference or inspect user data.
    path=Path(sim('get_app_container',device,'local.fairies.reader','app',timeout=10))
    require(path.is_absolute() and path.is_dir() and path.name=='Fairies.app')
    settings=path/'Settings.bundle'
    def plist(name):
        f=settings/name
        require(f.is_file() and f.resolve().is_relative_to(path.resolve()) and 0<f.stat().st_size<150000)
        return json.loads(read('/usr/bin/plutil','-convert','json','-o','-',str(f),timeout=8))
    if not (settings/'Root.plist').is_file():return [1,0,0,0,0]
    try:
        return measure(plist('Root.plist')['PreferenceSpecifiers'],
                       plist('zh-Hans.lproj/Root.strings'),plist('ja.lproj/Root.strings'))
    except Exception:return [2,0,0,0,0]

def stage(repo,root,family):
    # Include the tracked GitHub workflow in the 118 hashes without ever running it.
    files={}
    for top in repo.iterdir():
        require(top.name not in (".git","codemagic.yaml"))
        for path in (top,*top.rglob("*")):
            require(not path.is_symlink() and path.resolve()==path)
            if path.is_dir():continue
            key=path.relative_to(repo).as_posix()
            require(path.is_file() and re.fullmatch("[A-Za-z0-9_./-]+",key)
                    and 0<path.stat().st_size<300000 and len(files)<118)
            files[key]=path.read_bytes()
    require(len(files)==118 and digest({k:sha(b) for k,b in files.items()})==INPUTS)
    for k,b in files.items():
        path=root/k
        path.parent.mkdir(parents=True,exist_ok=True)
        with path.open("xb") as handle:handle.write(b)
    script=root/"run_r8controls.py"
    require(sha(files[script.name])==RUNNER)
    env=dict(__name__="neutral_library",__file__=str(script))
    exec(compile(files[script.name],str(script),"exec"),env)
    env["ACTIVE_FAMILY"]=family
    require(env["verify"](root)==FIXTURE and env["NT1_UI"]==UI
            and sorted(env["ordinals"]())==IDS[family]
            and {i:env["NT1_ORDERS"][i] for i in IDS[family] if i in env["NT1_ORDERS"]}==
                {i:ORDER[i] for i in IDS[family] if i in ORDER})
    return env

def hardware(env,available,family):
    title,kind,version=env["select_hardware"]({"devices":{RUNTIME:available["devices"][RUNTIME]}},family)
    require(version==RUNTIME and title==MODELS[family])
    return kind

def command(env,device,scratch,family):
    cmd=env["invocation"](device,scratch,1)
    expected=["-only-testing:FairiesUITests/"+env["NT1_GROUPS"][i-1]+"/"+env["TESTS"][i-1] for i in IDS[family]]
    require(cmd[:2]==["xcodebuild","test"] and cmd[cmd.index("-sdk")+1]=="iphonesimulator"
            and cmd[cmd.index("-destination")+1]=="platform=iOS Simulator,id="+device
            and [v for v in cmd if v.startswith(("-only-testing","-skip-testing"))]==expected)
    return cmd

def observe(env,raw,family):
    heads={"Test Case '-[FairiesUITests."+env["NT1_GROUPS"][i-1]+" "+env["TESTS"][i-1]+"]' ":i for i in IDS[family]}
    cases=[]
    landing=[];contact=[]
    for row in raw.splitlines():
        if row.strip().startswith("SX34V1 "):
            m=re.fullmatch(r"SX34V1 ([49]) ([0-2]) ([0-5]) (0|[1-9][0-9]{0,3}) (0|[1-9][0-9]{0,3})",row.strip())
            require(m and cases and cases[-1]==[int(m[1]),0] and len(contact)<96)
            value=list(map(int,m.groups()))
            require(check_touch(value))
            contact.append(value)
            continue
        if row.strip().startswith("LAND8V1 "):
            mark=re.fullmatch(r"LAND8V1 ([49]) ([1-9]|1[0-2]) ([0-9]|[1-5][0-9]|6[0-3]) ([0-9]|[1-5][0-9]|6[0-3])",row.strip())
            require(mark and cases and cases[-1]==[int(mark[1]),0] and len(landing)<16)
            landing.append(list(map(int,mark.groups())))
            continue
        if not row.strip().startswith("Test Case "):continue
        row=row.strip()
        head=next((p for p in heads if row.startswith(p)),None)
        require(head and len(cases)<2*len(heads))
        s=row[len(head):]
        status=re.fullmatch(r"(started|passed|failed)(?: \([0-9.]+ seconds?\))?\.",s)
        require(status)
        cases.append([heads[head],{"started":0,"passed":1,"failed":2}[status[1]]])
    # Forward a compact numeric failure location, never an arbitrary line or label.
    buf=io.StringIO()
    with contextlib.redirect_stdout(buf):
        traces=env["c8_progress"](raw,1)
    extras={}
    for line in buf.getvalue().splitlines():
        if not line.startswith("Retry8 trace-v1 "):continue
        attempt,i,a,z,fault,values=json.loads(line.split(" ",2)[2])
        require(attempt==1 and [a,z,fault]==traces[i][3:6])
        extras[i]=[v[1:] for v in values]
    hints=[]
    for i in sorted(traces):
        t=traces[i]
        if i in IDS[family] and t[2]==2 and [i,2] in cases:
            line=t[15][0] if t[15] else 0
            hints.append([i,t[6],t[7],line,extras.get(i,[])])
    return dict(events=cases,hints=hints,landing=landing,contact=contact,stdout=sha(raw.encode("utf8")))

def proof(env,raw,device,summary,details,family):
    executed=env["verify_result"](summary,details,device,RUNTIME)
    require(sorted(executed)==sorted(env["chosen"]()))
    if "devices" in details:
        require(len(details["devices"])==1 and env["matches_device"](details["devices"][0],device,RUNTIME))
    rows=env["nt1_parse"](raw)
    require({v[0] for v in rows}==set(IDS[family])&set(ORDER))
    return dict(native=digest([summary,details]),records=rows,lines=len(raw.splitlines()))


def check_touch(v):
    if not isinstance(v,list) or len(v)!=5 or not all(type(n)is int for n in v):return False
    m,n,p,a,b=v
    if m not in (4,9) or n not in (0,1,2) or p not in range(6):return False
    return (24<=a<=4096 and 20<=b<=512,12<=a<=48 and b in (0,1),a==b==0,
            1<=a<=6 and b==0,0<=a<=3 and b in (0,1),0<=a<=3 and 0<=b<=6)[p]
def gate(e):
    require(e.get('CM_TRIGGER_SOURCE','').lower()=='api' and e.get('CM_BRANCH')==BRANCH)
    require(not e.get('CM_TAG') and not e.get('CM_PULL_REQUEST_NUMBER') and e.get('CM_PULL_REQUEST','').lower() in ('','false'))
    require(re.fullmatch('[a-f0-9]{24}',e['CM_BUILD_ID']) and re.fullmatch('[a-f0-9]{40}',e['CM_COMMIT']))
    require(e['CM_COMMIT'] not in (ENGINE,'704386c249034629ac1966cb1c81e56134467be4'))
    return dict(schema='cm.switch1310.v1',origin='codemagic',branch=BRANCH,workflow=FLOW,build=e['CM_BUILD_ID'],
                commit=e['CM_COMMIT'],version='1.3.10',engine=ENGINE,plan=PLAN,inputs=INPUTS,fixture=FIXTURE,
                ui=UI,runner=RUNNER,adapter=sha(Path(__file__).read_bytes()),config=sha((BASE/'codemagic.yaml').read_bytes()))
def start(ctx,f):
    require(f in WORK)
    return dict(ctx,family=f,model=MODELS[f],selected=IDS[f],runtime=RUNTIME,phase='source',
                state='failed',duration=0,compiled='',clean=False,settings=[0]*5)
def mark(row):
    body=compact(dict(receipt=row,digest=digest(row)))
    require(len(body)<32768)
    path=OUT/(row['family']+'.json')
    tmp=path.with_suffix('.new')
    with tmp.open('xb') as fh:fh.write((body+'\n').encode('ascii'))
    os.replace(tmp,path)
    print('SW34',row['family'],row['phase'],row['state'],file=sys.__stdout__,flush=True)
def end(row):
    mark(row)
    print('SW34RESULT '+row['family']+' '+compact(dict(receipt=row,digest=digest(row))),flush=True)
def summary_data(env,data,details,device,row):
    # Use the actual summary and the exact XCTest method tree, including failures.
    rc=row['exit']
    counts=[data[k] for k in ('passedTests','failedTests','skippedTests','totalTestCount')]
    require(all(type(n)is int and 0<=n<=2 for n in counts))
    a,b,c,d=counts
    require(a+b==d==2 and c==0 and data.get('expectedFailures',0)==0)
    require((rc==65 and b>0 and data['result']=='Failed') or (rc==0 and not b and data['result']=='Passed'))
    machine,=data['devicesAndConfigurations']
    require(env['matches_device'](machine['device'],device,RUNTIME))
    require([machine[k] for k in ('passedTests','failedTests','skippedTests','expectedFailures')]==[a,b,0,0])
    if 'devices' in details:
        only,=details['devices']
        require(env['matches_device'](only,device,RUNTIME))
    names={env['TESTS'][m-1]:m for m in (4,9)}
    result=[]
    def visit(node):
        if node.get('nodeType')=='Test Case':
            leaf=node['name'].rsplit('/',1)[-1].split('(',1)[0]
            result.append([names[leaf],{'Passed':1,'Failed':2}[node['result']]])
        for child in node.get('children',[]):visit(child)
    for node in details['testNodes']:visit(node)
    ev=row['events']
    require(len(ev)==4 and sorted([t[0] for t in result])==[4,9] and sorted(result)==sorted(ev[1::2]))
    require(sum(1 for _,v in result if v==1)==a and ev[::2]==[[m,0] for m,_ in ev[1::2]])
    return dict(summary=[rc,*counts],tree=sorted(result),native=digest([data,details]),device=sha(device.encode()))
def build_cmd(env,udid,scratch):
    args=command(env,udid,scratch,'iPad')
    args=[x for x in args if not x.startswith('-only-testing:')]
    args[1]='build-for-testing'
    args[args.index('-resultBundlePath')+1]=str(scratch/'build.xcresult')
    args[args.index('-jobs')+1]='2'
    return args+['COMPILER_INDEX_STORE_ENABLE=NO']
def registered(scratch):
    root=scratch/'DerivedData/Build/Products'
    p,=root.glob('*.xctestrun')
    require(p.is_file() and 0<p.stat().st_size<4*1024*1024 and p.resolve()==p)
    return p,sha(p.read_bytes())
def test_cmd(env,family,udid,scratch,plan):
    require(registered(scratch)==plan)
    base=command(env,udid,scratch,family)
    order=[v for v in base if v.startswith('-only-testing:')]
    path=scratch/(family+'.xcresult')
    require(not path.exists())
    return ['xcodebuild','test-without-building','-xctestrun',str(plan[0]),'-destination',
            'platform=iOS Simulator,id='+udid,'-destination-timeout','150','-parallel-testing-enabled','NO',
            *order,'-resultBundlePath',str(path)]
def budget(limit,maximum):
    left=min(maximum,limit-time.monotonic())
    if left<1:raise subprocess.TimeoutExpired('time',1)
    return left
def simread(project,deadline):
    def read(*args,timeout=60):
        return subprocess.run(args,check=True,cwd=project,timeout=budget(deadline,timeout),
            stdin=subprocess.DEVNULL,stdout=subprocess.PIPE,stderr=subprocess.DEVNULL,text=True).stdout.strip()
    def sim(*args,timeout=60):return read('xcrun','simctl',*args,timeout=timeout)
    return read,sim
def create(env,family,sim):
    before=env['available_devices'](sim)
    kind=hardware(env,before,family)
    tag='SW34-'+str(uuid.uuid4())
    key=str(uuid.UUID(sim('create',tag,kind,RUNTIME))).upper()
    require(not any(r['udid'].upper()==key for rows in before['devices'].values() for r in rows))
    env['check_created'](sim,key,tag,kind,RUNTIME)
    return key,tag,kind
def require_metal(env,project,deadline,row):
    def component(*cmd,timeout):
        setup=cmd[0]=='xcodebuild'
        row['phase']='metal-install' if setup else 'metal-recheck' if row['phase']=='metal-install' else 'metal'
        mark(row)
        result=subprocess.run(cmd,cwd=project,stdin=subprocess.DEVNULL,stdout=subprocess.PIPE,
                              stderr=subprocess.STDOUT,timeout=budget(deadline,min(timeout,245)))
        return result.returncode,result.stdout.decode('utf8','replace')
    return env['require_metal'](component)
def prepare(project,scratch,env,deadline,row):
    read,sim=simread(project,deadline)
    require(platform.system()=='Darwin' and platform.machine()=='arm64')
    row['phase']='xcode'
    require(read('xcodebuild','-version')=='Xcode 26.6\nBuild version 17F113')
    require(read('xcrun','--sdk','iphonesimulator','--show-sdk-version').startswith('26.'))
    row['phase']='metal'
    require_metal(env,project,deadline,row)
    row['phase']='model'
    machine=create(env,'iPad',sim)
    try:
        row['phase']='build'
        mark(row)
        result=subprocess.run(build_cmd(env,machine[0],scratch),cwd=project,timeout=budget(deadline,550),
            stdin=subprocess.DEVNULL,stdout=subprocess.PIPE,stderr=subprocess.STDOUT)
        if result.returncode:
            row['buildLines']=[int(n) for n in re.findall(rb'\.swift:([0-9]{1,5}):[0-9]+: error:',result.stdout)[:12]]
            raise ValueError('simulator build')
        return registered(scratch),machine
    except BaseException:
        with contextlib.suppress(Exception):sim('delete',machine[0],timeout=15)
        raise
def run(env,project,scratch,plan,machine,row,deadline):
    family=row['family']
    row['phase']='model'
    read,sim=simread(project,deadline)
    env['ACTIVE_FAMILY']=family
    if machine is None:machine=create(env,family,sim)
    device,tag,kind=machine
    try:
        row['phase']='boot'
        mark(row)
        sim('bootstatus',device,'-b',timeout=260)
        env['check_created'](sim,device,tag,kind,RUNTIME,booted=True)
        row['phase']='marker'
        marker='INPUT8_DISPOSABLE_SIMULATOR'
        sim('spawn',device,'launchctl','setenv',marker,device)
        require(sim('spawn',device,'launchctl','getenv',marker)==device)
        cmd=test_cmd(env,family,device,scratch,plan)
        row['phase']='test'
        mark(row)
        try:
            outcome=subprocess.run(cmd,cwd=project,stdin=subprocess.DEVNULL,stdout=subprocess.PIPE,
                                   stderr=subprocess.STDOUT,timeout=budget(deadline-48,1000))
        except subprocess.TimeoutExpired as exc:
            with contextlib.suppress(Exception):row.update(observe(env,(exc.stdout or b'').decode('utf8','replace'),family))
            raise
        row['exit']=outcome.returncode
        raw=outcome.stdout.decode('utf8','replace')
        row.update(observe(env,raw,family))
        row['phase']='summary'
        def report(name):
            return json.loads(read('xcrun','xcresulttool','get','test-results',name,'--path',str(scratch/(family+'.xcresult'))))
        summary=report('summary')
        row['phase']='tests'
        details=report('tests')
        row['phase']='native'
        native=summary_data(env,summary,details,device,row)
        if row['exit']==0:
            row['phase']='nt1'
            native.update(proof(env,raw,device,summary,details,family))
        require(registered(scratch)==plan)
        row.update(native,phase='complete',state='passed' if row['exit']==0 else 'failed')
    finally:
        if 'exit' in row:
            with contextlib.suppress(Exception):row['settings']=installed(sim,read,device)
        for name in ('shutdown','delete'):
            with contextlib.suppress(Exception):
                done=subprocess.run(['xcrun','simctl',name,device],timeout=12,
                                stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
                if name=='delete' and done.returncode==0:row['clean']=True
def main():
    starttime=time.monotonic()
    stop=starttime+1870
    ctx=gate(os.environ)
    require(Path(os.environ['CM_BUILD_DIR']).resolve()==BASE and len(sys.argv)==1)
    require(subprocess.check_output(['/usr/bin/git','rev-parse','HEAD'],cwd=BASE,text=True,timeout=10).strip()==ctx['commit'])
    OUT.mkdir(mode=0o700)
    rows=[start(ctx,f) for f in WORK]
    for row in rows:mark(row)
    with tempfile.TemporaryDirectory(prefix='switch-pair-') as tmp:
        scratch=Path(tmp).resolve()
        project=scratch/'Project'
        def hit(*args):raise subprocess.TimeoutExpired('limit',1)
        signal.signal(signal.SIGALRM,hit)
        signal.alarm(1920)
        try:
            with contextlib.redirect_stdout(io.StringIO()),contextlib.redirect_stderr(io.StringIO()):
                env=stage(BASE/'neutral',project,'iPad')
                plan,machine=prepare(project,scratch,env,starttime+645,rows[0])
        except Exception:
            for row in rows:end(row)
            return 1
        for index,row in enumerate(rows):
            begin=time.monotonic()
            row['compiled']=plan[1]
            deadline=begin+(stop-begin)/2-12 if index==0 else stop
            try:
                with contextlib.redirect_stdout(io.StringIO()),contextlib.redirect_stderr(io.StringIO()):
                    run(env,project,scratch,plan,machine if index==0 else None,row,deadline)
            except subprocess.TimeoutExpired:row['state']='timeout'
            except Exception:row['state']='failed'
            row['duration']=int(time.monotonic()-begin)
            end(row)
        signal.alarm(0)
    return int(not all(row['state']=='passed' and row['clean'] for row in rows))
if __name__=='__main__':raise SystemExit(main())
