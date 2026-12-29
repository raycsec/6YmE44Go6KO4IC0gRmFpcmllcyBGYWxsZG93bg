"""Isolated Settings regression, optional pair of disposable simulator runs."""
from __future__ import annotations
import contextlib,hashlib,io,json,math,os,platform,re,signal,subprocess,sys,tempfile,time,uuid
from pathlib import Path
BASE=Path(__file__).resolve().parent
OUT=Path('/tmp/switch1310')
CLOCK=Path('/tmp/switch1310-clock')
DEVELOPER='/Applications/Xcode-26.6.app/Contents/Developer'
BRANCH='ci/circle-switch-1310'
SCHEMA='circleci.switch1310.v1'
MODELS={'iPhone':'iPhone 17 Pro','iPad':'iPad Pro 11-inch (M5)'}
RUNTIME='com.apple.CoreSimulator.SimRuntime.iOS-26-5'
IDS={'iPad':[4,9],'iPhone':[4,9]}
ORDER={4:[433,434,435,436]}
PHASES='source xcode metal model create boot marker test summary tests native nt1 complete'.split()
PLAN='25dd5b535bc345fba24ecdcf8f3d3b73dd087f2cb2aabeb706dcc45f1f4f5ebb'
INPUTS='900e1af9552fea3e1d30e3a2124f65c0bae19b637d85374d452e4abbcc7f97c6'
FIXTURE='d85db88851149c364eb4631989e0923fe2fc48cce7c970db90999af2479e1f15'
UI='a913ca758bb3c5ccc17f5ce8fca6e1e289ec8a57f5bdd079497974cc77a4fdac'
ENGINE='72893d20c4543dacda19ac406a6fce22c4c6ce27'
RUNNER='44b08fee328385653eb39193b9be4b97cac68412bad8b0c66dd45511c9cf3145'
KEYS=[('ReaderKeyboardEnabled', '键盘快捷键', 'キーボードショートカット', True), ('ReaderSwapPaceKeys', '键盘互换 A 和 F', 'キーボードの A と F を入れ替える', False), ('ReaderMouseEnabled', '鼠标操作', 'マウス操作', True), ('ReaderReverseWheel', '反转阅读滚轮方向', '読書中のホイール操作を反転', False), ('ReaderGamepadEnabled', '手柄操作', 'コントローラ操作', True), ('ReaderSwapGamepadButtons', '手柄互换 A 和 B', 'コントローラの A と B を入れ替える', False)]
def require(value):
    if not value:raise ValueError('unexpected input')
def compact(x):
    return json.dumps(x,ensure_ascii=True,sort_keys=True,separators=(',',':'),allow_nan=False)
def sha(b):return hashlib.sha256(b).hexdigest()
def digest(x):return sha(compact(x).encode('ascii'))

def gate(env):
    require(env.get('CIRCLECI')=='true' and env.get('SW_EVENT')=='api')
    require(env.get('CIRCLE_BRANCH')==env.get('SW_BRANCH')==BRANCH)
    require(not any(env.get(k) for k in ('CIRCLE_TAG','CIRCLE_PULL_REQUEST','CIRCLE_PULL_REQUESTS')))
    require(env.get('SW_SHA')==env.get('CIRCLE_SHA1') and re.fullmatch('[a-f0-9]{40}',env['SW_SHA']))
    require(re.fullmatch('[1-9][0-9]{0,17}',env['CIRCLE_BUILD_NUM']))
    require(re.fullmatch('[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}',env['CIRCLE_WORKFLOW_ID']))
    selection=env['SW_DEVICE']
    require(selection in ('both','iPad','iPhone'))
    return dict(origin='circleci',schema=SCHEMA,job=int(env['CIRCLE_BUILD_NUM']),
                workflow=env['CIRCLE_WORKFLOW_ID'],commit=env['SW_SHA'],branch=BRANCH,selection=selection)

def families(selection):
    require(selection in ('both','iPad','iPhone'))
    return ('iPad','iPhone') if selection=='both' else (selection,)

def packet(ctx,family):
    require(family in families(ctx['selection']))
    return dict(ctx,family=family,selected=IDS[family],model=MODELS[family],runtime=RUNTIME,plan=PLAN,
                inputs=INPUTS,fixture=FIXTURE,driver=RUNNER,ui=UI,engine=ENGINE,version='1.3.10',
                config=sha((BASE/'.circleci/config.yml').read_bytes()),adapter=sha(Path(__file__).read_bytes()),
                phase='source',status='failed',settings=[0,0,0,0,0])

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
    landing=[]
    for row in raw.splitlines():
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
    return dict(events=cases,hints=hints,landing=landing,stdout=sha(raw.encode("utf8")))

def proof(env,raw,device,summary,details,family):
    executed=env["verify_result"](summary,details,device,RUNTIME)
    require(sorted(executed)==sorted(env["chosen"]()))
    if "devices" in details:
        require(len(details["devices"])==1 and env["matches_device"](details["devices"][0],device,RUNTIME))
    rows=env["nt1_parse"](raw)
    require({v[0] for v in rows}==set(IDS[family])&set(ORDER))
    return dict(native=digest([summary,details]),records=rows,lines=len(raw.splitlines()))

def run_tests(repo,temp,receipt,end):
    family=receipt["family"]
    root=temp/"inputs"
    env=stage(repo,root,family)
    def read(*args,timeout=90):
        budget=min(timeout,end-time.monotonic())
        if budget<=0:raise subprocess.TimeoutExpired(args,0)
        return subprocess.check_output(args,cwd=root,timeout=budget,stderr=subprocess.DEVNULL,text=True).strip()
    def sim(*args,timeout=90):
        return read("xcrun","simctl",*args,timeout=timeout)
    receipt["phase"]="xcode"
    require(platform.system()=="Darwin" and platform.machine()=="arm64")
    require(read("xcodebuild","-version")=="Xcode 26.6\nBuild version 17F113")
    require(read("xcrun","--sdk","iphonesimulator","--show-sdk-version").startswith("26."))
    receipt["phase"]="metal"
    try:read("xcrun","--no-cache","--sdk","iphonesimulator","metal","--version")
    except subprocess.CalledProcessError:
        read("xcodebuild","-downloadComponent","MetalToolchain",timeout=240)
        read("xcrun","--no-cache","--sdk","iphonesimulator","metal","--version")
    receipt["phase"]="model"
    before=env["available_devices"](sim)
    kind=hardware(env,before,family)
    tag="R8Neutral-"+str(uuid.uuid4())
    receipt["phase"]="create"
    device=str(uuid.UUID(sim("create",tag,kind,RUNTIME))).upper()
    require(not any(r["udid"].upper()==device for rows in before["devices"].values() for r in rows))
    env["check_created"](sim,device,tag,kind,RUNTIME)
    try:
        receipt["phase"]="boot"
        sim("bootstatus",device,"-b",timeout=360)
        env["check_created"](sim,device,tag,kind,RUNTIME,booted=True)
        receipt["phase"]="marker"
        marker="INPUT8_DISPOSABLE_SIMULATOR"
        sim("spawn",device,"launchctl","setenv",marker,device)
        require(sim("spawn",device,"launchctl","getenv",marker)==device)
        cmd=command(env,device,temp,family)
        bundle=cmd[cmd.index("-resultBundlePath")+1]
        require(not Path(bundle).exists())
        receipt["phase"]="test"
        remaining=min(end-time.monotonic()-120,29*60)
        if remaining<=60:raise subprocess.TimeoutExpired(cmd,0)
        try:
            outcome=subprocess.run(cmd,cwd=root,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,timeout=remaining)
        except subprocess.TimeoutExpired as ex:
            with contextlib.suppress(Exception):
                receipt.update(observe(env,(ex.stdout or b"").decode("utf8","replace"),family))
            raise
        raw=outcome.stdout.decode("utf8","replace")
        receipt["exit"]=outcome.returncode
        receipt.update(observe(env,raw,family))
        if outcome.returncode!=0:return
        def report(phase):
            receipt["phase"]=phase
            return json.loads(read("xcrun","xcresulttool","get","test-results",phase,"--path",bundle))
        summary,details=report("summary"),report("tests")
        receipt["phase"]="native"
        env["verify_result"](summary,details,device,RUNTIME)
        receipt["phase"]="nt1"
        receipt.update(proof(env,raw,device,summary,details,family))
        receipt.update(phase="complete",status="passed")
    finally:
        if receipt.get("phase") in ("test","summary","tests","native","nt1","complete"):
            with contextlib.suppress(Exception):receipt["settings"]=installed(sim,read,device)
        for action in ("shutdown","delete"):
            with contextlib.suppress(Exception):
                subprocess.run(["xcrun","simctl",action,device],timeout=40,
                               stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,check=True)



def execute(ctx,family,deadline):
    data=packet(ctx,family)
    def timeout(*_):raise subprocess.TimeoutExpired('guard',0)
    original=signal.signal(signal.SIGALRM,timeout)
    try:
        allowance=deadline-time.monotonic()
        if allowance<90:raise subprocess.TimeoutExpired('guard',0)
        signal.alarm(max(1,int(allowance)))
        with tempfile.TemporaryDirectory(prefix='switch1310-') as td:
            with contextlib.redirect_stdout(io.StringIO()),contextlib.redirect_stderr(io.StringIO()):
                run_tests(BASE/'neutral',Path(td).resolve(),data,deadline-60)
    except subprocess.TimeoutExpired:
        if data.get('phase')!='complete':data['status']='timeout'
    except Exception:
        if data.get('phase')!='complete':data['status']='failed'
    finally:
        signal.alarm(0)
        signal.signal(signal.SIGALRM,original)
    return data

def main():
    require(len(sys.argv)==1 and sys.platform=='darwin')
    ctx=gate(os.environ)
    require(Path(DEVELOPER).is_dir())
    os.environ['DEVELOPER_DIR']=DEVELOPER
    require(subprocess.check_output(['/usr/bin/git','rev-parse','HEAD'],text=True,timeout=10).strip()==ctx['commit'])
    started=float(CLOCK.read_text())
    require(math.isfinite(started) and 0<=time.monotonic()-started<2300)
    OUT.mkdir(mode=0o700)
    codes=[]
    for family in families(ctx['selection']):
        limit=started+(1160 if ctx['selection']=='both' and family=='iPad' else 2330)
        data=execute(ctx,family,limit)
        body=compact(dict(receipt=data,digest=digest(data))).encode('ascii')
        require(len(body)<16000)
        with (OUT/(family+'.json')).open('xb') as stream:stream.write(body+b'\n')
        print('Settings',family,data['phase'],data['status'],flush=True)
        codes.append(int(data['status']!='passed'))
    return max(codes)

if __name__=='__main__':
    try:sys.exit(main())
    except Exception:sys.exit(2)
