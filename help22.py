"""Disposable simulator controls. Raw output stays inside each invocation's process."""
from __future__ import annotations
import contextlib,hashlib,io,json,os,platform,plistlib,re,signal,subprocess,sys,tempfile,time,uuid
from pathlib import Path
from collections import Counter
ROOT=Path(__file__).resolve().parent
CONFIG='2f09b8b105a3aa28bba35d5e7691013d1c47ea7e7950c3f77032dddb7c4f3848'
PREFIX='e2d3ffb271c6623bb4cc9be89e9a5f0b7c11e3541efad83c77e4922c45e5d0fd'
BRANCH='ci/engine-help22-pair-arm-1322'
FLOW='.github/workflows/help22-pair-arm-1322.yml'
JOB='help22'
TITLE='Help overlay and rewind ARM 1.3.22'
VERSION='1.3.22'
ENGINE='0591898239d7a43a345bc9c7e4675aec5f9044fd'
NEUTRAL='fb49ccc3a89e9e69ac0ba1695c6d11951056f38d6702cbd2b2d194b9de6bac0f'
TARGETS={'iPhone': [3], 'iPad': [3]}
CASES=[('iPhone', 3), ('iPad', 3)]
SLOTS=(1500, 1500)
GLOBAL_BUDGET=4800
FINGER=r'[a-f0-9]{64}'
ORDER={3:[307,308,309,312,313,314,321,324],4:[433,434,435,436]}
ACTIVE=None

def need(test,why='scope'):
    if not test:raise ValueError(why)
require=need
def pack(obj):return json.dumps(obj,sort_keys=True,separators=(',',':'),allow_nan=False).encode('ascii')
def digest(data):return hashlib.sha256(data).hexdigest()
def ordinals():return {ACTIVE}
def chosen():return [TESTS[ACTIVE-1]]
def integer(v,a=0,b=10_000_000):return type(v)is int and a<=v<=b
def pinned(s):return type(s)is str and re.fullmatch(FINGER,s) is not None and len(set(s))>1

MODELS={"iPhone": ("iPhone 17 Pro",),
        "iPad": ("iPad Pro 11-inch (M5)","iPad Pro 11-inch (M4)",
                 "iPad Pro 13-inch (M5)","iPad Pro 13-inch (M4)")}

TESTS=('testInactiveFontPickerThenTextIntervalSurvivesRestart', 'testManualFrameStepWrapAndHintAfterReactivation', 'testHelpOverlayPlacementAfterSuspensionThenRewind', 'testSystemDeviceSwitchesReloadAndSearchKeepsSubmit', 'testMemoryFrameReturnsWithoutSlotWrite', 'testInsertLayeredEscapeKeepsTab', 'testStorageCancelInMemory', 'testManagementReadSettingsInMemory', 'testNativeInputMappingsRoundTripAndAppReset')

TARGET="FairiesUITests"

NT1_ORDERS={1: [109], 2: [202, 205, 208, 212, 213, 217, 218], 3: [307, 308, 309, 312, 313, 314, 321, 324], 4: [433, 434, 435, 436]}

NT1_HELD=()

NT1_GROUPS=('IndependentInput8', 'IndependentInput8', 'IndependentInput8', 'IndependentInput8', 'FairiesUITests', 'FairiesUITests', 'NeutralManagementRoutesTests', 'NeutralManagementRoutesTests', 'IndependentMapping8')

NT1_PHASES={"before":1,"action":2,"result":3,"held":4}

NT1_RAW=re.compile(r"NT1 ([1-9][0-9]{15}) ([1-9][0-9]{0,3}) (begin|before|action|result|held|end)")

def select_hardware(payload,family):
    """Reuse an existing definition, never boot or modify a pre-existing simulator."""
    need(family in MODELS,"unexpected simulator family")
    choices=[]
    for runtime,rows in payload["devices"].items():
        if not re.fullmatch(r"com\.apple\.CoreSimulator\.SimRuntime\.iOS-26(?:-\d+)+",runtime):
            continue
        version=tuple(int(x) for x in re.findall(r"\d+",runtime))
        for device in rows:
            title=device["name"]
            kind=device.get("deviceTypeIdentifier","")
            if (device.get("isAvailable") is True and title in MODELS[family] and
                    re.fullmatch(r"com\.apple\.CoreSimulator\.SimDeviceType\."+family+r"[A-Za-z0-9.-]+",kind)):
                choices.append((version,-MODELS[family].index(title),title,kind,runtime))
    need(choices,"missing iOS 26 simulator for "+family)
    return max(choices)[2:]

def invocation(udid,scratch,attempt=1):
    canonical=str(uuid.UUID(udid)).upper()
    need(canonical==udid,"invalid simulator identifier")
    need(attempt in (1,2),"unexpected simulator attempt")
    result=scratch/("UI.xcresult" if attempt==1 else "UI-retry.xcresult")
    return ["xcodebuild","test","-project","Fairies.xcodeproj","-scheme","FairiesChecks",
            "-configuration","Debug","-sdk","iphonesimulator","-destination","platform=iOS Simulator,id="+udid,
            "-destination-timeout","180","-parallel-testing-enabled","NO",
            "-disableAutomaticPackageResolution","-skipPackageUpdates",
            *["-only-testing:"+TARGET+"/"+NT1_GROUPS[i-1]+"/"+TESTS[i-1] for i in sorted(ordinals())],
            "-derivedDataPath",str(scratch/"DerivedData"),"-resultBundlePath",str(result),
            "-jobs","3","COPY_PHASE_STRIP=NO","STRIP_INSTALLED_PRODUCT=NO"]

def matches_device(machine,device,runtime):
    expected=runtime.split(".iOS-",1)[1].replace("-",".")
    return (machine["platform"]=="iOS Simulator" and machine["deviceId"].upper()==device
            and (machine["osVersion"]==expected or machine["osVersion"].startswith(expected+".")))

def verify_result(summary,details,device,runtime):
    need(summary.get("result")=="Passed" and summary.get("totalTestCount")==len(chosen()) and
         summary.get("passedTests")==len(chosen()) and summary.get("failedTests")==0 and
         summary.get("skippedTests")==0 and summary.get("expectedFailures",0)==0 and
         not summary.get("testFailures"),"tests did not pass exactly once each")
    reports=summary["devicesAndConfigurations"]
    need(len(reports)==1 and reports[0]["passedTests"]==len(chosen()) and reports[0]["failedTests"]==0
         and reports[0]["skippedTests"]==0 and reports[0]["expectedFailures"]==0,"incomplete target")
    machine=reports[0]["device"]
    # The XCResult display name is the generated simulator's tag. Compare
    # the actual device ID, not the user-visible name or a model substring.
    need(matches_device(machine,device,runtime),"result belongs to a different runtime or simulator")
    executed=[]
    def walk(node):
        if node.get("nodeType")=="Test Case":
            label=node.get("name","").rsplit("/",1)[-1].split("(",1)[0]
            need(node.get("result")=="Passed","test not passed")
            executed.append(label)
        for child in node.get("children",[]):
            walk(child)
    for node in details["testNodes"]:
        walk(node)
    need(Counter(executed)==Counter(chosen()),"unexpected, duplicate or missing test")
    return executed

def available_devices(sim):
    # The host's first CoreSimulator query may prime multiple runtimes.
    # Retry only this discovery read. Creation is never repeated.
    args=("list","devices","available","-j")
    try:
        data=sim(*args,timeout=180)
    except subprocess.TimeoutExpired:
        print("Device discovery timed out. Retrying one read.",flush=True)
        data=sim(*args,timeout=400)
    return json.loads(data)

def _read_created_devices(sim,booted):
    # CoreSimulator can be slow to answer the first list after bootstatus.
    # Only this read is repeatable. Creation, shutdown and XCTest are not.
    import time
    phase="booted" if booted else "created"
    for attempt,limit in enumerate((125,240),1):
        started=time.monotonic_ns()
        outcome="error"
        try:
            raw=sim("list","devices","-j",timeout=limit)
            outcome="received"
            return raw
        except subprocess.TimeoutExpired:
            outcome="timeout"
            if attempt==2:
                raise
        finally:
            elapsed=(time.monotonic_ns()-started)//1_000_000
            print("Simulator inventory",phase,"attempt",attempt,"limitSeconds",limit,
                  "elapsedMS",elapsed,"outcome",outcome,flush=True)
    raise AssertionError("unreachable simulator inventory")

def check_created(sim,device,tag,device_type,runtime,booted=False):
    rows=json.loads(_read_created_devices(sim,booted))["devices"]
    matches=[(version,row) for version,items in rows.items() for row in items
             if row["udid"].upper()==device]
    need(len(matches)==1 and matches[0][0]==runtime,"unexpected simulator identity")
    row=matches[0][1]
    need(row["name"]==tag and row["deviceTypeIdentifier"]==device_type and row.get("isAvailable") is True
         and (not booted or row.get("state")=="Booted"),"could not identify newly created simulator")
    return row.get("state")

def nt1_json(item):
    return json.dumps(item,sort_keys=True,separators=(",",":"),ensure_ascii=True,allow_nan=False)

def nt1_hash(item):
    return digest(nt1_json(item).encode("ascii"))

def nt1_parse(raw):
    # Xcode serial output for a single invocation. Never join two invocations.
    need(len(NT1_GROUPS)==len(TESTS),"NT1 method membership")
    native={f"Test Case '-[{TARGET}.{group} {test}]' ":i for i,(group,test)in
            enumerate(zip(NT1_GROUPS,TESTS),1)}
    need(len(native)==len(TESTS),"NT1 duplicate method")
    active=0;begun=set();seen=set();sessions=set();events=[];done=set();out=[]
    for index,row in enumerate(raw.splitlines(),1):
        line=row.strip()
        if line.startswith("Test Case "):
            match=re.fullmatch(r"(Test Case '-\[[A-Za-z0-9_.]+ [A-Za-z0-9_]+\]' )(started\.|passed \([0-9]+(?:\.[0-9]+)? seconds?\)\.)",line)
            need(match and match[1]in native,"NT1 unknown XCTest invocation")
            method=native[match[1]]
            if match[2]=="started.":
                need(not active and method not in seen,"NT1 repeated or nested case")
                seen.add(method);active=method;start=index;events=[]
            else:
                need(active==method,"NT1 wrong case")
                if active in NT1_ORDERS:
                    need(active in done,"NT1 missing terminal")
                    out.append([method,start,begin,events,finish,index,nt1_hash(session)])
                active=0
            continue
        if not line.startswith("NT1 "):continue
        match=NT1_RAW.fullmatch(line)
        need(match and active in NT1_ORDERS and active not in done,"NT1 misplaced marker")
        number=int(match[2]);stage=match[3]
        if stage=="begin":
            need(number==active and active not in begun and match[1]not in sessions,"NT1 reused method challenge")
            session=match[1];sessions.add(session);begun.add(active);begin=index
            continue
        need(active in begun and session==match[1],"NT1 mixed method challenge")
        order=NT1_ORDERS[active]
        if stage=="end":
            need(number==active and len(events)==3*len(order),"NT1 incomplete method")
            finish=index;done.add(active)
            continue
        k=len(events)
        need(k<3*len(order) and number==order[k//3],"NT1 wrong action")
        code=NT1_PHASES[stage]
        need(code==k%3+1 or (k%3==0 and code==4 and number in NT1_HELD),"NT1 wrong phase")
        events.append([index,number,code])
    need(not active and seen==ordinals() and done==(set(NT1_ORDERS) & ordinals()) and
         len(out)==len(done),"NT1 missing method")
    return out

def valid_retry(m,phase,x,y):
    if not all(type(v) is int for v in (m,phase,x,y)):return False
    if m==3:
        return phase in (1,2) and 1<=x<=y<=32 or phase==3 and x==y==0
    if m not in (4,9):return False
    if phase in (14,15,16):return 0<=x<=64 and 0<=y<=64
    if phase==1:return 0<=x<=16 and y==0
    if phase==2:return x==16 and y==0
    if phase==3:return 0<=x<=16 and 2<=y<=64
    if phase==4:return x==16 and y==0
    if phase==5:return x==16 and y in (0,1)
    if phase in (6,7):return 0<=x<16 and y in (0,1)
    return 8<=phase<=(8 if m==4 else 13) and 0<=x<=2 and y==0

def require_metal(execute):
    """Xcode 26 components may be absent on a fresh hosted machine."""
    probe=("xcrun","--no-cache","--sdk","iphonesimulator","metal","--version")
    code,detail=execute(*probe,timeout=90)
    if code==0:
        return False
    missing=("missing metal toolchain","unable to find utility \"metal\"",
             "unable to find utility 'metal'","downloadcomponent metaltoolchain")
    need(any(s in detail.lower() for s in missing),"Metal compiler could not run")
    # Only Xcode's own named component, on the disposable Actions host.
    installed,_=execute("xcodebuild","-downloadComponent","metalToolchain",timeout=600)
    again,_=execute(*probe,timeout=90)
    need(again==0,"Metal compiler still missing after Xcode component setup (exit %d)"%installed)
    return True

KEYS=[('ReaderKeyboardEnabled', '键盘快捷键', 'キーボードショートカット', True), ('ReaderSwapPaceKeys', '键盘互换 A 和 F', 'キーボードの A と F を入れ替える', False), ('ReaderMouseEnabled', '鼠标操作', 'マウス操作', True), ('ReaderReverseWheel', '反转阅读滚轮方向', '読書中のホイール操作を反転', False), ('ReaderGamepadEnabled', '手柄操作', 'コントローラ操作', True), ('ReaderSwapGamepadButtons', '手柄互换 A 和 B', 'コントローラの A と B を入れ替える', False)]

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

def check_touch(v):
    if not isinstance(v,list) or len(v)!=5 or not all(type(n)is int for n in v):return False
    m,n,p,a,b=v
    if m not in (4,9) or n not in (0,1,2) or p not in range(6):return False
    return (24<=a<=4096 and 20<=b<=512,12<=a<=48 and b in (0,1),a==b==0,
            1<=a<=6 and b==0,0<=a<=3 and b in (0,1),0<=a<=3 and 0<=b<=6)[p]

def strict_table(value):
    if type(value) is int:
        return 0 <= value <= 10_000_000
    return type(value) is list and all(strict_table(x) for x in value)

def observation(raw):
    keys = {'HT8V1':('turn',4), 'CONTROL8ST':('state',4), 'CONTROL8G':('box',10)}
    values = {key:[] for key, _ in keys.values()}
    for no,row in enumerate(raw.splitlines(),1):
        x=row.strip().split()
        if not x or x[0] not in keys:continue
        field,width=keys[x[0]]
        require(len(x)==1+width or (field=='box' and len(x)==3))
        require(all(re.fullmatch(r'-?[0-9]{1,8}',v) for v in x[1:]))
        require(len(values[field]) < {'turn':128,'state':8,'box':4}[field])
        values[field].append([no,*map(int,x[1:])])
    return values

def validate_markers(data):
    require(data['events']==[[3,0],[3,1]] and data['hints']==[] and
            data['nativeCounts']==[0,1,0,0,1] and data['exit']==0)
    require(strict_table(data['events']) and strict_table(data['nativeCounts']) and
            strict_table(data['exit']) and strict_table(data['lines']))
    require(re.fullmatch('[0-9a-f]{64}',data['native']) and re.fullmatch('[0-9a-f]{64}',data['stdout']))
    row,=data['records']
    method,start,begin,actions,end,finish,ticket=row
    require(strict_table(row[:6]) and method==3 and start<begin<end<finish<=data['lines'] and start>=1)
    require(re.fullmatch('[0-9a-f]{64}',ticket))
    require([[i,code] for _,i,code in actions]==[[i,c] for i in ORDER[3] for c in (1,2,3)])
    def ordered(series):
        return all(x<y for x,y in zip(series,series[1:]))
    require(ordered([begin]+[a[0] for a in actions]+[end]))
    turns,states,boxes=data['turn'],data['state'],data['box']
    require(strict_table(turns) and 2<=len(turns)<=128 and len(turns)%2==0)
    require(ordered([begin]+[t[0] for t in turns]+[actions[0][0]]))
    for k in range(0,len(turns),2):
        _,flag,a,n,r=turns[k]
        _,kind,b,m,s=turns[k+1]
        require(flag==0 and 1<=a<=n<=32 and n==m and 1<=b<=m and r in (0,1) and s in (0,1))
        if k: require(turns[k-1][2:4]==[a,n])
        if k==len(turns)-2:
            require(kind==2 and a==b==n and r==s)
        else:
            require(kind==1 and (b==a+1 or (b==a and (r,s)==(0,1))))
    require(strict_table(states) and len(states)==8 and len(boxes)==4)
    for k in range(2):
        cycle=states[4*k:4*k+4]
        require([r[1:3] for r in cycle]==[[k+1,t] for t in (1,2,3,4)])
        require(cycle[0][3:]==[4,1] and cycle[3][3:]==[4,1])
        require(cycle[1][3] in (2,3) and cycle[1][4] in (0,1))
        # A mere Home press is not an observed suspension.
        require(cycle[2][3:]==[2,1])
    turnpoints=[]
    for i,box in enumerate(boxes,1):
        at,step,valid,x,y,w,h,bx,by,bw,bh=box
        require(all(type(v) is int and abs(v)<=50_000_000 for v in box))
        require(step==i and valid==2 and w>0 and h>0 and bw>0 and bh>0)
        require(bx>=x-1 and by>=y-1 and bx+bw<=x+w+1 and by+bh<=y+h+1)
        turnpoints.append((bx+bw/2-x-w/2,by+bh/2-y,y+h-by-bh/2))
    # Values are rounded to 1/1000 point. XCTest also validates the unrounded frames.
    top,down,restored,up=turnpoints
    require(down[1]-top[1]>29996 and restored[1]-top[1]>29996)
    require(all(abs(down[i]-restored[i])<=3004 for i in (0,2)) and abs(up[1]-top[1])<=3004)
    loc={(a,b):at for at,a,b in actions}
    require(loc[308,2]<boxes[0][0]<loc[308,3])
    require(ordered([loc[309,3],boxes[1][0]]+[s[0] for s in states[:4]]+[boxes[2][0],loc[312,1]]))
    require(loc[312,2]<boxes[3][0]<loc[312,3])
    require(ordered([loc[321,3]]+[s[0] for s in states[4:]]+[loc[324,1]]))
    allrows=[a[0] for a in actions+turns+states+boxes]
    require(len(allrows)==len(set(allrows)))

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
    return plan,digest(payload)

def budget(seconds,reserve=0):
    left=min(seconds,end-time.monotonic()-reserve)
    if left<1:raise subprocess.TimeoutExpired('budget',1)
    return left

def read(*args,timeout=90):
    return subprocess.run(args,cwd=scratch,timeout=budget(timeout),stdin=subprocess.DEVNULL,stdout=subprocess.PIPE,
                          stderr=subprocess.STDOUT,check=True,text=True,errors='replace').stdout.strip()

def sim(*args,timeout=120):return read('xcrun','simctl',*args,timeout=timeout)

def component(*args,timeout):
    try:return 0,read(*args,timeout=timeout)
    except subprocess.CalledProcessError as e:return e.returncode,e.stdout

def execute_test(args,project,limit):
    # The process group belongs to this selector only. A timeout cannot advance a dangling test.
    with subprocess.Popen(args,cwd=project,stdin=subprocess.DEVNULL,stdout=subprocess.PIPE,
                          stderr=subprocess.STDOUT,start_new_session=True) as proc:
        try:out,_=proc.communicate(timeout=limit)
        except subprocess.TimeoutExpired as exc:
            try:os.killpg(proc.pid,signal.SIGKILL)
            except ProcessLookupError:pass
            output,_=proc.communicate(timeout=5)
            raise subprocess.TimeoutExpired('selector',limit,output=output or exc.output)
        return proc.returncode,out


def guard(e):
    ref='refs/heads/'+BRANCH
    need(e['GITHUB_EVENT_NAME']=='push' and e['GITHUB_REF']==ref and e['GITHUB_REF_TYPE']=='branch'
         and e['GITHUB_ACTIONS']=='true' and e['GITHUB_RUN_ATTEMPT']=='1' and e['GITHUB_JOB']==JOB
         and e['RUNNER_ARCH']=='ARM64' and e['RUNNER_OS']=='macOS' and e['GITHUB_WORKFLOW']==TITLE
         and e['GITHUB_WORKFLOW_REF']==e['GITHUB_REPOSITORY']+'/'+FLOW+'@'+ref
         and e['GITHUB_WORKFLOW_SHA']==e['GITHUB_SHA'] and re.fullmatch('[0-9a-f]{40}',e['GITHUB_SHA'])
         and re.fullmatch('[1-9][0-9]{4,19}',e['GITHUB_RUN_ID'])
         and Path(e['GITHUB_WORKSPACE']).resolve(strict=True)==ROOT,'workflow')
    event=json.loads(Path(e['GITHUB_EVENT_PATH']).read_bytes())
    need(event['created'] is True and event['before']=='0'*40 and event['after']==e['GITHUB_SHA']
         and event['ref']==ref and event['deleted'] is False and event['forced'] is False
         and event['repository']['full_name']==e['GITHUB_REPOSITORY'],'not a first creation')

def inventory(root):
    files={}
    for item in root.iterdir():
        if item.name=='.git':continue
        for child in (item,*item.rglob('*')):
            need(child.resolve()==child and not child.is_symlink(),'linked checkout')
            if child.is_dir():continue
            k=child.relative_to(root).as_posix()
            need(re.fullmatch('[a-zA-Z0-9_./-]+',k) and child.is_file() and 0<child.stat().st_size<2_000_000 and len(files)<118)
            files[k]=child.read_bytes()
    need(len(files)==118)
    config=files.pop(FLOW);script=files.pop('help22.py')
    token=digest(script).encode()
    need(config.count(token)==1 and digest(config.replace(token,b'@@DRIVER@@'))==CONFIG,'workflow changed')
    need(digest(pack({k:digest(v)for k,v in files.items()}))==PREFIX,'manifest')
    meta=json.loads(files.pop('help22.json'))
    project={k[8:]:v for k,v in files.items() if k.startswith('neutral/')}
    need(len(project)==115 and meta['files']=={k:digest(v) for k,v in project.items()}
         and meta['engine']==ENGINE and meta['release']==NEUTRAL and meta['targets']==TARGETS
         and meta['version']==VERSION and meta['build']==27 and pack(meta['cases'])==pack(CASES)
         and meta['names']==list(TESTS) and meta['branch']==BRANCH and meta['flow']==FLOW)
    return project,digest(config),digest(script)

def identity(sha,run,cfg,driver):
    return dict(schema=1,origin='github',branch=BRANCH,workflow=FLOW,commit=sha,run=run,attempt=1,
                version=VERSION,build=27,app=ENGINE,release=NEUTRAL,driver=driver,config=cfg,
                inputs=PREFIX,targets=TARGETS,mode='both',admitted=0)

def launch_signals(plan):
    # Record the actual generated plan only. Do not rewrite it or inject launcher flags.
    path,expected=plan
    blob=path.read_bytes()
    need(digest(blob)==expected,'test plan changed')
    obj=plistlib.loads(blob)
    version=int(obj['__xctestrun_metadata__']['FormatVersion'])
    target=obj[TARGET] if version==1 else obj['TestConfigurations'][0]['TestTargets'][0]
    def tri(k):
        if k not in target:return -1
        return int(target[k]) if type(target[k]) is bool else 2
    def env(k):
        values=target.get(k,{})
        if type(values)is not dict:return -1
        return sum((1<<i) for i,k in enumerate(('DYLD_INSERT_LIBRARIES','XCTestConfigurationFilePath',
                   'XCTestSessionIdentifier','NSUnbufferedIO')) if k in values)
    # Missing keys are reported as absent, never interpreted as a debugger detaching.
    return [version,tri('IsUITestBundle'),tri('IsAppHostedTestBundle'),tri('WaitForDebugger'),
            tri('AttachDebugger'),tri('UITargetAppMainThreadCheckerEnabled'),
            env('UITargetAppEnvironmentVariables'),env('EnvironmentVariables')]

def check_signals(row):
    run=row['launch']
    if run:
        need(type(run)is list and len(run)==8 and all(type(q)is int for q in run) and
             run[0] in (1,2) and run[1]==1 and all(-1<=q<=2 for q in run[2:6]) and
             all(-1<=q<=15 for q in run[6:]),'plan signals')
    else:need(run==[],'empty plan signals')
    series=row['life']
    need(type(series)is list and len(series)<=20,'life sample count')
    last=0
    for rec in series:
        need(type(rec)is list and len(rec)==8 and all(integer(v,0,3600000)for v in rec),'life fields')
        pos,slot,kind,ms,a,b,c,d=rec
        need(last<pos<=row['lines'] and slot in (1,2) and 0<=kind<=7,'life position')
        if kind==0:need(all(0<=n<=255 for n in (a,b,c,d)),'state definitions')
        elif 1<=kind<=4:need(a<=255 and b<=4 and c<=1 and d==0,'state sample')
        elif kind==5:need((a,b,c,d)==(75000,0,0,0),'deadline')
        elif kind==6:need(a<=75000 and b<=255 and c<=4 and 1<=d<=3,'passive')
        else:need(a<=75000 and c<=1 and d<=1 and (d==1 and a>=1 or not any((a,b,c,d))),'wait')
        last=pos

def observed_sleep(row):
    # This proof only tightens an already successful original marker/position proof.
    need(row['launch'] and row['id']==3 and row['family'] in TARGETS,'missing actual plan')
    records=row['life']
    need(records==sorted(records,key=lambda x:x[1]),'reused slot')
    positions=[x[0]for x in records]+[v[0]for k in ('state','turn','box','markers','steps') for v in row[k]]
    need(len(set(positions))==len(positions),'overlapping events')
    actions=row['markers']
    for slot in (1,2):
        samples=[x for x in records if x[1]==slot]
        stages=[x[2]for x in samples]
        need(stages[:4]==[0,1,5,2] and stages[-2:]==[3,4] and len(samples)>=6,'begin and end')
        need(samples[0][4:]==[4,3,2,1],'raw mapping incompatible')
        need(all(x[3]<=y[3]for x,y in zip(samples,samples[1:])),'backward time')
        earlier=row['state'][4*(slot-1):4*slot]
        for i,index in enumerate((1,3,-2,-1)):
            t,raw= samples[index],earlier[i]
            need(t[4:]==[raw[3],raw[3],raw[4],0] and raw[0]<t[0],'named/raw mismatch')
            before=samples[(index+len(samples))%len(samples)-1]
            need(before[0]<raw[0],'state order')
        need(samples[-2][4:]==[2,2,1,0] and samples[-1][4:]==[4,4,1,0],'no suspended or resumed state')
        if slot==1:need(row['box'][1][0]<samples[0][0] and samples[-1][0]<row['box'][2][0])
        else:
            where={(site,phase):pos for pos,site,phase in actions}
            need(where[321,3]<samples[0][0] and samples[-1][0]<where[324,1])
        middle=samples[4:-2]
        if earlier[1][4]:
            need(not middle and earlier[1][3]==2,'already suspended')
            continue
        need(1<=len(middle)<=4,'missing observations')
        sparse=middle[:-1]if middle[-1][2]==7 else middle
        need(1<=len(sparse)<=3,'quiet samples')
        prior=75000
        for index,point in enumerate(sparse,1):
            need(point[2]==6 and point[7]==index and point[4]<=prior and point[5]==point[6]<=4,'observation order')
            if point is not middle[-1]:need(point[6]!=2,'extra sample after suspension')
            prior=point[4]
        if middle[-1][2]==7:
            t=middle[-1]
            need(len(sparse)==3 and t[6:]==[1,1] and 0<t[4]<=prior+1 and t[5]<=t[3]-sparse[-1][3]+2,'missing wait confirmation')
        else:need(sparse[-1][6]==2,'missing passive confirmation')


import stat
def decode(blob):
    need(type(blob)is bytes and 0<len(blob)<=8192)
    rows=json.loads(blob)
    need(type(rows)is list and 3<=len(rows)<=96)
    now=-1
    for row in rows:
        need(type(row)is list and len(row)==3 and all(type(x)is int for x in row))
        t,k,v=row
        need(now<=t<=3600000 and t>=0 and 1<=k<=10)
        need(0<=v<=(2047 if k==8 else 1 if k in (1,2,3,4,6) else 0))
        now=t
    need(rows[0][1]==rows[-1][1]==4 and any(k==1 for _,k,_ in rows))
    return rows
# Independent diagnostics. The graded path never consumes an observation from the reference.
CONTROL='testUIKitOnlyBackground17'

def span(start):
    return max(0,int((time.monotonic()-start)*1000))

def pressure(row,clock=time.monotonic,pause=time.sleep,load=None,cores=os.cpu_count):
    # Host scheduler indicators only. No process enumeration, AX query, device access or service probe.
    stable=0
    start=clock()
    for _ in range(12):
        if end-clock()<2100:break
        before=clock()
        pause(2.0)
        jitter=max(0,min(60000,round((clock()-before-2.0)*1000)))
        try:
            n=max(1,min(256,int(cores() or 1)))
            ratio=min(9999,max(0,round((load or os.getloadavg)()[0]*100/n)))
        except (AttributeError,TypeError,ValueError,OverflowError,OSError):
            n,ratio=0,-1
        row['load'].append([n,ratio,jitter])
        stable=stable+1 if ratio<=125 and jitter<=100 else 0
        if stable>=2:break
    row['clock'][3]=max(0,int((clock()-start)*1000))

def comparison(row):
    if row['phase']!=9 or row['exit']!=0 or row['events']!=[[3,0],[3,1]]:return False
    states=row['state']
    if len(states)!=8:return False
    for k in (1,2):
        seq=states[4*k-4:4*k]
        if [s[1:3] for s in seq]!=[[k,i] for i in (1,2,3,4)]:return False
        if seq[0][3:]!=[4,1] or seq[-1][3:]!=[4,1]:return False
        if seq[1][3:] not in ([3,0],[2,1]) or seq[2][3:] not in ([3,0],[2,1]):return False
    return any(s[2:]==[3,3,0] for s in states)

def check_schedule(row):
    ticks,load=row['clock'],row['load']
    need(type(ticks)is list and len(ticks)==7 and all(integer(x,0,GLOBAL_BUDGET*1000) for x in ticks))
    need(type(load)is list and len(load)<=12 and all(type(v)is list and len(v)==3 and
         all(type(k)is int for k in v) and ((v[0:2]==[0,-1]) or (1<=v[0]<=256 and 0<=v[1]<=9999))
         and 0<=v[2]<=60000 for v in load),'host samples')
    need(integer(row['compare'],0,2))
    if row['compare']==1:
        need(comparison(row) and row['reference']['code']>0,'unexpected diagnostic selector')
    else:
        need(row['reference']==empty_reference() and (row['compare']==2)==comparison(row),'missing control policy')

def follow_if_needed(row,args,unit,project,plan,game_pid):
    if not comparison(row):return
    row['compare']=2
    if end-time.monotonic()<1090+(1850 if row['family']=='iPhone' else 0):return
    need(_test_plan(scratch)==plan,'unexpected test plan drift')
    result,pid=reference_run(args,unit,project,plan)
    row['compare']=1
    row['reference']=result
    row['differentApp']=int(game_pid!=pid) if game_pid and pid else -1

def empty_probe():
    return dict(code=0,dest=0,prefix=[],marks=[])

def empty_reference():
    return dict(code=0,elapsed=0,native='',stdout='',life=[],state=[],lines=0,probe=empty_probe())

def validate_probe(p,role):
    need(type(p)is dict and p.keys()==empty_probe().keys() and integer(p['code'],0,12) and integer(p['dest'],0,2))
    need(type(p['prefix'])is list and type(p['marks'])is list and len(p['prefix'])+len(p['marks'])<=96)
    if p['code']!=1:
        need(not p['prefix'] and not p['marks'])
        return
    need(p['dest'] in (1,2))
    decode(pack(p['marks']))
    previous=0
    for v in p['prefix']:
        need(type(v)is list and len(v)==3 and integer(v[0],previous,p['marks'][0][0]) and
             integer(v[1],1,10) and v[1]!=4 and integer(v[2],0,2047 if v[1]==8 else 1 if v[1] in (1,2,3,6) else 0))
        previous=v[0]
    if role==0:need(all(t[1] in (1,3,4) for t in p['prefix']+p['marks']),'game hooks in reference')

def collect_probe(unit,role):
    p=empty_probe()
    device,_,_,_,_=unit
    try:
        p['code']=2
        if time.monotonic()+105>=end:return p,None
        p['code']=3
        base=Path(sim('get_app_container',device,'local.fairies.reader','data',timeout=8))
        need(base.is_absolute() and not base.is_symlink())
        root=base.resolve(strict=True)
        need(root.is_dir() and root.parts[-6:-1]==(device,'data','Containers','Data','Application')
             and str(uuid.UUID(root.name)).upper()==root.name.upper())
        p['code']=4
        matches=[]
        has_dir=False
        for i,key in enumerate(('Library','Documents'),1):
            parent=root/key
            loc=parent/'HelpProbe17'
            if not parent.is_dir() or not loc.is_dir():continue
            p['code']=7
            need(not parent.is_symlink() and not loc.is_symlink() and loc.resolve()==loc)
            has_dir=True
            for q in loc.iterdir():
                prefix=('base-' if role==0 else 'game-')
                if not q.name.startswith(prefix):continue
                name=q.name[len(prefix):-5]
                need(q.name.endswith('.json') and len(name)==36 and str(uuid.UUID(name)).upper()==name)
                s=q.lstat()
                need(stat.S_ISREG(s.st_mode) and s.st_nlink==1 and 0<s.st_size<=8192 and q.resolve()==q)
                matches.append((i,q))
        if not has_dir:p['code']=4;return p,None
        if len(matches)!=1:p['code']=5 if not matches else 6;return p,None
        p['dest'],q=matches[0]
        p['code']=8
        raw=q.read_bytes()
        head,*rows=json.loads(raw)
        need(len(raw)<=8192 and type(head)is list and len(head)==4 and len(rows)<=96 and
             all(type(x)is int for x in head) and head[:2]==[17,role] and integer(head[2],1) and head[3] in (0,1))
        if head[3]:p['code']=12;return p,None
        if not rows:p['code']=9;return p,None
        if not any(r[1]==4 for r in rows):p['code']=10;return p,None
        index=next(i for i,r in enumerate(rows)if r[1]==4)
        if not any(r[1]==1 for r in rows[index:]) or rows[-1][1]!=4:p['code']=11;return p,None
        full=dict(code=1,dest=p['dest'],prefix=rows[:index],marks=rows[index:])
        validate_probe(full,role)
        return full,head[2]
    except Exception:
        return p,None

def check_reference(ref):
    need(type(ref)is dict and ref.keys()==empty_reference().keys() and integer(ref['code'],0,6))
    need(integer(ref['elapsed'],0,GLOBAL_BUDGET*1000) and integer(ref['lines']))
    validate_probe(ref['probe'],0)
    if ref['code']!=1:
        need(pack([ref[k] for k in ('life','state','lines','stdout','native')])==pack([[],[],0,'','']))
        return
    need(pinned(ref['native']) and pinned(ref['stdout']) and ref['native']!=ref['stdout'] and ref['lines']>0)
    need(type(ref['state'])is list and len(ref['state'])==8 and all(
         type(v)is list and len(v)==5 and all(integer(j)for j in v) for v in ref['state']))
    check_signals(dict(launch=[],life=ref['life'],lines=ref['lines']))
    check_quiet(dict(quietCode=0,quiet=[],life=ref['life']))
    positions=[r[0]for r in ref['life']]+[r[0]for r in ref['state']]
    need(len(set(positions))==len(positions) and all(1<=n<=ref['lines']for n in positions))
    last=0
    for slot in (1,2):
        seq=[x for x in ref['life']if x[1]==slot]
        raw=ref['state'][4*(slot-1):4*slot]
        kinds=[x[2]for x in seq]
        need(kinds[:4]==[0,1,5,2] and kinds[-2:]==[3,4] and len(seq)>=6 and seq[0][0]>last)
        need(seq[0][4:]==[4,3,2,1]and all(a[3]<=b[3] for a,b in zip(seq,seq[1:])))
        last=seq[-1][0]
        for phase,i in enumerate((1,3,len(seq)-2,len(seq)-1),1):
            t=seq[i]; r=raw[phase-1]
            need(r[1:3]==[slot,phase] and seq[i-1][0]<r[0]<t[0] and t[4:]==[r[3],r[3],r[4],0])
        need(raw[0][3:]==raw[-1][3:]==[4,1] and raw[1][3:] in ([2,1],[3,0]))
        mid=seq[4:-2]
        need((not mid and raw[1][3]==2) or (1<=len(mid)<=3 and raw[1][3]==3))
        for idx,r in enumerate(mid,1):
            need(r[2]==6 and r[7]==idx and r[5]==r[6] and r[3]-seq[2][3]>=66000+3000*idx-3)
            if idx!=len(mid):need(r[6]!=2)
        observed=not mid or mid[-1][6]==2
        need(raw[2][4]==int(observed) and raw[2][3]<=4)
        if not observed:need(seq[-2][3]-seq[2][3]>=74997)

def reference_log(log):
    # Never feed this stream to the NT1 parser.
    prefix="Test Case '-["+TARGET+'.'+NT1_GROUPS[2]+' '+CONTROL+"]' "
    events=[]
    life=[]
    lines=log.splitlines()
    for pos,line in enumerate(lines,1):
        z=line.strip()
        need(not z.startswith(('NT1 ','HT8V1 ','CONTROL8G ')) and 'error:' not in z)
        if z.startswith('Test Case '):
            need(z.startswith(prefix))
            hit=re.fullmatch(r'(started|passed)(?: \([0-9]+(?:\.[0-9]+)? seconds?\))?\.',z[len(prefix):])
            need(hit)
            events.append(hit[1])
        if z.startswith(('CONTROL8LIFE','CONTROL8ST')):need(events==['started'])
        if z.startswith('CONTROL8LIFE'):
            hit=re.fullmatch('CONTROL8LIFE'+r' ([0-9]{1,7})'*7,z)
            need(hit and len(life)<18)
            life.append([pos,*map(int,hit.groups())])
    need(events==['started','passed'])
    return dict(life=life,state=observation(log)['state'],stdout=digest(log.encode()),lines=len(lines))

def reference_result(summary,details,device,runtime):
    need(summary['result']=='Passed' and integer(summary['totalTestCount'],1,1))
    machine,=summary['devicesAndConfigurations']
    need(matches_device(machine['device'],device,runtime) and integer(machine['expectedFailures'],0,0))
    for obj in (summary,machine):
        need(pack([obj[k] for k in ('passedTests','failedTests','skippedTests')])==pack([1,0,0]))
        need(integer(obj.get('expectedFailures',0),0,0))
    if 'devices'in details:
        device_info,=details['devices']
        need(matches_device(device_info,device,runtime) and device_info['osVersion']==machine['device']['osVersion'])
    found=[]
    def visit(n):
        need(n.get('nodeType')!='Failure Message' and n.get('result') not in ('Failed','Skipped','Expected Failure'))
        if n.get('nodeType')=='Test Case':
            need(n['result']=='Passed')
            found.append(n['name'].rsplit('/',1)[-1].removesuffix('()'))
        for child in n.get('children',[]):visit(child)
    for node in details['testNodes']:visit(node)
    need(found==[CONTROL])
    return digest(pack([summary,details]))

def reference_run(args,unit,project,plan):
    t=time.monotonic()
    result=empty_reference()
    reference=scratch/(unit[0]+'-Reference17.xcresult')
    pid=None
    try:
        need(not reference.exists() and not reference.is_symlink())
        need(args[-3]=='-only-testing:'+TARGET+'/'+NT1_GROUPS[2]+'/'+TESTS[2] and args[-2]=='-resultBundlePath')
        launch=args[:-3]+['-only-testing:'+TARGET+'/'+NT1_GROUPS[2]+'/'+CONTROL,'-resultBundlePath',str(reference)]
        result['code']=2
        rc,data=execute_test(launch,project,budget(600,370))
        result['code']=3
        need(rc==0 and _test_plan(scratch)==plan)
        result['code']=4
        parsed=reference_log(data.decode('utf8','replace'))
        result['code']=5
        def fetch(k):
            return json.loads(read('xcrun','xcresulttool','get','test-results',k,'--path',str(reference),timeout=45))
        verified=reference_result(fetch('summary'),fetch('tests'),unit[0],unit[3])
        trial=dict(result,**parsed,native=verified,code=1)
        check_reference(trial)
        result=trial
    except subprocess.TimeoutExpired:
        # A timed-out invocation may leave a stale UI runner. A slow report
        # query after a completed invocation has no effect on the game call.
        if result['code']!=5:result['code']=2
    except Exception:
        if result['code']==0:result['code']=6
    result['probe'],pid=collect_probe(unit,0)
    result['elapsed']=max(1,int((time.monotonic()-t)*1000))
    return result,pid

def native_probe(row,unit,prior_pid):
    p,pid=collect_probe(unit,1)
    row['gameProbe']=p
    row['differentApp']=int(pid!=prior_pid) if pid and prior_pid else -1
    row['quietCode']=1 if p['code']==1 else 2 if p['code']==3 else 0 if p['code']==2 else 3
    row['quiet']=p['marks']
    return pid

def verify_diagnostics(row):
    ref=row['reference']
    game=row['gameProbe']
    check_reference(ref)
    validate_probe(game,1)
    check_schedule(row)
    if ref['code']==1:
        need(ref['stdout']!=row['stdout'] and ref['native']!=row['native'])
    need(integer(row['differentApp'],-1,1))
    need((row['differentApp']!=-1)==(ref['probe']['code']==game['code']==1))
    need((row['quietCode']==1)==(game['code']==1) and row['quiet']==game['marks'])

def check_quiet(row):
    need(integer(row['quietCode'],0,3) and type(row['quiet']) is list,'sidecar')
    if row['quietCode']==1:decode(pack(row['quiet']))
    else:need(not row['quiet'],'unexpected sidecar')
    # There is no wait call in this run. The old named-state and raw-state
    # confirmations must still succeed independently for both cycles.
    for obs in row['life']:
        need(obs[2]!=7,'foreign waiter')
        if obs[2]==6:need(1<=obs[7]<=3 and obs[4]<=(3-obs[7])*3000+1,'premature query')

def empty(f,m):
    return dict(family=f,id=m,model='',runtime='',device='',phase=0,reason=0,clean=False,exit=-1,
                elapsed=0,events=[],markers=[],records=[],steps=[],hints=[],landing=[],contact=[],
                turn=[],state=[],box=[],errors=[],lines=0,stdout='',native='',nativeCounts=[],settings=[],life=[],launch=[],quiet=[],quietCode=0,
                reference=empty_reference(),gameProbe=empty_probe(),differentApp=-1,clock=[0]*7,load=[],compare=0)

def observe(row,log):
    m=row['id'];label="Test Case '-[FairiesUITests."+NT1_GROUPS[m-1]+" "+TESTS[m-1]+"]' "
    row.update(stdout=digest(log.encode()),lines=len(log.splitlines()))
    row.update(observation(log))
    for i,text in enumerate(log.splitlines(),1):
        line=text.strip()
        if line.startswith('Test Case '):
            need(line.startswith(label) and len(row['events'])<2,'foreign call')
            hit=re.fullmatch(r"(started|passed|failed)(?: \([0-9]+(?:\.[0-9]+)? seconds?\))?\.",line[len(label):])
            need(hit,'method status')
            row['events'].append([m,('started','passed','failed').index(hit[1])])
        if line.startswith(('NT1 ','SX34V1 ','LAND8V1 ','RX8V1 ','CONTROL8V1 ','HT8V1 ','CONTROL8G ','CONTROL8ST ')):
            need(row['events']==[[m,0]],'out of case')
        if line.startswith('CONTROL8LIFE'):
            need(row['events']==[[m,0]] and m==3 and len(row['life'])<20,'outside lifecycle')
            hit=re.fullmatch('CONTROL8LIFE'+r' ([0-9]{1,7})'*7,line)
            need(hit,'life format')
            row['life'].append([i,*map(int,hit.groups())])
        if line.startswith('NT1 '):
            n=NT1_RAW.fullmatch(line)
            need(n and len(row['markers'])<64)
            phase=0 if n[3]=='begin' else 5 if n[3]=='end' else NT1_PHASES[n[3]]
            row['markers'].append([i,int(n[2]),phase])
        if line.startswith('SX34V1 '):
            n=re.fullmatch(r'SX34V1 ([49]) ([0-2]) ([0-5]) (0|[1-9][0-9]{0,3}) (0|[1-9][0-9]{0,3})',line)
            need(n and int(n[1])==m and len(row['contact'])<96)
            values=list(map(int,n.groups()))
            need(check_touch(values));row['contact'].append(values)
        if line.startswith('LAND8V1 '):
            n=re.fullmatch(r'LAND8V1 ([49]) ([1-9]|1[0-2]) ([0-9]|[1-5][0-9]|6[0-3]) ([0-9]|[1-5][0-9]|6[0-3])',line)
            need(n and int(n[1])==m and len(row['landing'])<16)
            row['landing'].append(list(map(int,n.groups())))
        if line.startswith('RX8V1 '):
            n=re.fullmatch(r'RX8V1 ([349]) ([1-9]|1[0-6]) (0|[1-9][0-9]?) (0|[1-9][0-9]?)',line)
            need(n and int(n[1])==m and valid_retry(*map(int,n.groups())),'probe')
            row['hints'].append([i,*map(int,n.groups()[1:])])
            del row['hints'][:-64]
        if line.startswith('CONTROL8V1 '):
            n=re.fullmatch(r'CONTROL8V1 ([1-9][0-9]{0,3})(?: ([0-2]))?',line)
            need(n)
            row['steps'].append([i,int(n[1]),int(n[2]) if n[2] else -1]);del row['steps'][:-48]
        if 'error:' in line and len(row['errors'])<12:
            n=re.search(r'FairiesUITests\.swift:(\d{1,5}):',line)
            row['errors'].append([i,int(n[1]) if n else 0])

def native_result(row,summary,details,device,log):
    m=row['id'];bad=int(row['exit']==65);runtime=row['runtime']
    need(row['exit'] in (0,65))
    state='Failed' if bad else 'Passed'
    need(summary['result']==state and integer(summary['totalTestCount'],1,1),'not one case')
    report,=summary['devicesAndConfigurations']
    # Some summaries expose expectedFailures only in the single mandatory device record.
    need(pack(report['expectedFailures'])==b'0' and pack(summary.get('expectedFailures',report['expectedFailures']))==b'0')
    for target in (summary,report):
        need(pack([target[k] for k in ('passedTests','failedTests','skippedTests')])==pack([1-bad,bad,0]),'totals')
    need(matches_device(report['device'],device,runtime),'foreign result')
    if 'devices' in details:
        actual,=details['devices']
        need(matches_device(actual,device,runtime) and actual['osVersion']==report['device']['osVersion'])
    found=[]
    def visit(node):
        if node.get('nodeType')=='Test Case':
            found.append((node['name'].rsplit('/',1)[-1].removesuffix('()'),node['result']))
        if not bad:need(node.get('nodeType')!='Failure Message' and node.get('result') not in ('Failed','Skipped','Expected Failure'))
        for child in node.get('children',[]):visit(child)
    for node in details['testNodes']:visit(node)
    need(found==[(TESTS[m-1],state)],'selector')
    if not bad:
        need(verify_result(summary,details,device,runtime)==chosen())
        for target in (summary,report,details):need(not any(target.get(k) for k in ('testFailures','errors','failures','crashes','testErrors')))
        row['records']=nt1_parse(log)
    row.update(native=digest(pack([summary,details])),nativeCounts=[row['exit'],1-bad,bad,0,1])

def numeric(row,f,m):
    check_signals(row)
    check_quiet(row)
    verify_diagnostics(row)
    need(type(row)is dict and set(row)==set(empty(f,m)) and row['family']==f and integer(row['id']) and row['id']==m)
    need(type(row['clean'])is bool and integer(row['reason'],0,7) and integer(row['phase'],0,9)
         and integer(row['elapsed'],0,GLOBAL_BUDGET*1000) and integer(row['exit'],-99,255)
         and integer(row['lines']) and (row['stdout']=='' or pinned(row['stdout'])))
    need(row['model'] in ('',*MODELS[f]) and (row['runtime']=='' or re.fullmatch(r'com\.apple\.CoreSimulator\.SimRuntime\.iOS-26(?:-\d+)+',row['runtime']))
         and (row['device']=='' or pinned(row['device'])))
    for key,width,cap in (('events',2,2),('errors',2,12),('markers',3,64),('turn',5,128),('state',5,8),('box',11,4),
                          ('contact',5,96),('steps',3,48),('hints',4,64),('landing',4,16)):
        rows=row[key]
        need(type(rows)is list and len(rows)<=cap and all(type(x)is list and (len(x)==width or key=='box' and len(x)==3)
           and all(integer(z,-50_000_000,50_000_000) for z in x) for x in rows),'probe '+key)
    need(type(row['settings'])is list and len(row['settings']) in (0,5) and all(integer(z,0,255) for z in row['settings']))
    need(type(row['nativeCounts'])is list and len(row['nativeCounts']) in (0,5) and all(integer(z,-99,255)for z in row['nativeCounts']))
    need(type(row['records'])is list and len(row['records'])<=1 and (row['native']=='' or pinned(row['native'])))
    for pos,p,x,y in row['hints']:need(valid_retry(m,p,x,y))
    for mark in row['contact']:need(mark[0]==m and check_touch(mark))
    for i,route,before,after in row['landing']:
        need(i==m and 1<=route<=12 and 0<=before<=63 and 0<=after<=63 and (route>3 or after in (1,2)))
    for steps in (row['steps'],row['markers'],row['errors'],row['hints']):
        indexes=[x[0]for x in steps]
        need(indexes==sorted(set(indexes)) and all(1<=n<=row['lines'] for n in indexes))

def prove(row,f,m):
    numeric(row,f,m)
    bad=int(row['exit']==65)
    need(row['phase']==9 and row['reason']==0 and row['clean'] and row['model'] and row['runtime'] and row['device'] and
         row['exit'] in (0,65) and row['nativeCounts']==[row['exit'],1-bad,bad,0,1] and
         row['events']==[[m,0],[m,bad+1]] and row['lines']>=2 and row['elapsed']>0 and
         pinned(row['native']) and pinned(row['stdout']) and row['native']!=row['stdout'],'unresolved')
    if m!=3:need(row['turn']==row['state']==row['box']==[])
    else:need(not row['landing'] and not row['contact'])
    if bad:
        need(not row['records']);return {}
    need(not row['errors'],'success with diagnostics')
    if m==3:
        validate_markers(dict(row,hints=[]))
        observed_sleep(row)
    else:
        need(row['settings']==[3,35,63,63,63] and row['landing'] and all(t[1]<=3 for t in row['landing']),'installed controls')
        points=row['contact'];need(len(points)==24,'all six changes and restores')
        for j,k in enumerate((0,1,2,2,1,0)):
            first,location,tap,after=points[j*4:j*4+4]
            need([z[:3] for z in (first,location,tap,after)]==[[m,k,p]for p in (0,1,2,4)])
            need(location[4]==int((j<3)==(m==4)) and after[4]==1-location[4],'switch values')
            need(location[3]==36 if first[3]>96 else (abs(location[3]-first[3]/2)<=1 or (first[3]==96 and location[3]==36)),'contact')
    if m not in ORDER:
        need(not row['records'] and not row['markers']);return {}
    record,=row['records']
    idx,opened,start,steps,end,closed,ticket=record
    need(integer(idx) and idx==m and all(integer(n,1,row['lines']) for n in (opened,start,end,closed))
        and opened<start<end<closed and pinned(ticket) and len(set(ticket))>1)
    sequence=[[site,phase] for site in ORDER[m]for phase in (1,2,3)]
    need(pack([[site,phase]for pos,site,phase in steps])==pack(sequence) and all(start<pos<end for pos,site,phase in steps))
    need(pack(row['markers'])==pack([[start,m,0],*steps,[end,m,5]]),'action timestamps')
    return {m:sequence}

def accept(doc,bound):
    need(set(doc)==set(bound)|{'state','xcode','sdk','plan','buildCode','rows','secondsMS','failLine'}
         and pack({k:doc[k] for k in bound})==pack(bound) and integer(doc['state']) and doc['state'] in (1,4)
         and re.fullmatch(r'26(?:\.\d+){0,2}',doc['xcode']) and re.fullmatch(r'26(?:\.\d+){0,2}',doc['sdk'])
         and pinned(doc['plan']) and integer(doc['buildCode'],0,0) and doc['failLine']==[]
         and integer(doc['secondsMS'],1,GLOBAL_BUDGET*1000+15000),'execution')
    need(type(doc['rows'])is list and len(doc['rows'])==len(CASES))
    seen=set()
    for row,(f,m) in zip(doc['rows'],CASES):
        numeric(row,f,m)
        if row['reason']:
            need(doc['state']==4 and not row['nativeCounts'] and not row['records'] and row['native']=='')
            continue
        prove(row,f,m)
        for key in (row['native'],row['stdout'],row['device'],*[r[-1]for r in row['records']]):
            need(key not in seen,'cross-case reuse');seen.add(key)
    need((doc['state']==1)==all(row['exit']==0 and not row['reason'] for row in doc['rows']))


def select_developer():
    apps=Path('/Applications')
    picks=[]
    for p in apps.glob('Xcode*.app'):
        match=re.fullmatch(r'Xcode[_-](26(?:\.\d+){0,2})\.app',p.name)
        if match and p.is_dir() and (p/'Contents/Developer/usr/bin/xcodebuild').is_file():
            picks.append((tuple(map(int,match[1].split('.'))),p))
    if picks:os.environ['DEVELOPER_DIR']=str(max(picks)[1]/'Contents/Developer')
    version=read('xcodebuild','-version')
    x=re.search(r'(?m)^Xcode (26(?:\.\d+){0,2})$',version)
    sdk=read('xcrun','--sdk','iphonesimulator','--show-sdk-version')
    need(x and re.fullmatch(r'26(?:\.\d+){0,2}',sdk),'toolchain')
    return x[1],sdk

def owned(f,known):
    inventory=available_devices(sim)
    model,kind,runtime=select_hardware(inventory,f)
    existing={r['udid'].upper() for rows in inventory['devices'].values() for r in rows}
    tag='InputCheck-'+str(uuid.uuid4())
    key=str(uuid.UUID(sim('create',tag,kind,runtime))).upper()
    need(key not in existing|known,'device already used')
    check_created(sim,key,tag,kind,runtime)
    known.add(key)
    return key,tag,kind,runtime,model

def release(unit):
    key,tag,kind,runtime,_=unit
    if check_created(sim,key,tag,kind,runtime)!='Shutdown':
        sim('shutdown',key,timeout=27)
    check_created(sim,key,tag,kind,runtime)
    sim('delete',key,timeout=25)

def compile_once(doc,project,device):
    base=invocation(device,scratch)
    args=[x for x in base if not x.startswith('-only-testing:')]
    args[1]='build-for-testing'
    args[args.index('-jobs')+1]='2'
    args[args.index('-resultBundlePath')+1]=str(scratch/'build.xcresult')
    args[args.index('-destination-timeout')+1]='660'
    args.append('COMPILER_INDEX_STORE_ENABLE=NO')
    rc,log=execute_test(args,project,budget(2400,1700))
    doc['buildCode']=rc
    if rc:
        doc['failLine']=[int(n)for n in re.findall(rb'\.swift:([0-9]{1,5}):[0-9]+: error:',log)][:8]
        raise ValueError('build')
    plan=_test_plan(scratch)
    doc['plan']=plan[1]
    return plan

def one(row,unit,project,plan,maximum):
    global ACTIVE
    family,m=row['family'],row['id']
    ACTIVE=m
    device,tag,kind,runtime,model=unit
    row.update(model=model,runtime=runtime,device=digest(device.encode()),phase=2)
    row['launch']=launch_signals(plan)
    boot=time.monotonic()
    try:sim('bootstatus',device,'-b',timeout=660)
    finally:row['clock'][1]=span(boot)
    confirm=time.monotonic()
    try:check_created(sim,device,tag,kind,runtime,booted=True)
    finally:row['clock'][2]=span(confirm)
    row['phase']=3
    pressure(row)
    marker='INPUT8_DISPOSABLE_SIMULATOR'
    sim('spawn',device,'launchctl','setenv',marker,device,timeout=25)
    need(sim('spawn',device,'launchctl','getenv',marker,timeout=25)==device,'marker')
    need(_test_plan(scratch)==plan,'plan')
    flag,=[v for v in invocation(device,scratch) if v.startswith('-only-testing:')]
    need(flag=='-only-testing:'+TARGET+'/'+NT1_GROUPS[m-1]+'/'+TESTS[m-1])
    path=scratch/(family+str(m)+'.xcresult')
    need(not path.exists())
    args=['xcodebuild','test-without-building','-xctestrun',str(plan[0]),
          '-destination','platform=iOS Simulator,id='+device,'-destination-timeout','300',
          '-parallel-testing-enabled','NO',flag,'-resultBundlePath',str(path)]
    row['phase']=4
    # Launch the product selector once; the optional observer runs after XCResult checks.
    game_pid=None
    started=time.monotonic()
    try:
        code,log=execute_test(args,project,budget(maximum,140+(1350 if family=='iPhone' else 0)))
    except subprocess.TimeoutExpired as exc:
        with contextlib.suppress(Exception):observe(row,(exc.stdout or b'').decode('utf8','replace'))
        raise
    finally:
        row['clock'][4]=span(started)
        with contextlib.suppress(Exception):game_pid=native_probe(row,unit,None)
    row.update(exit=code,phase=5)
    log=log.decode('utf8','replace')
    observe(row,log)
    row['phase']=6
    query=time.monotonic()
    def result(kind):
        return json.loads(read('xcrun','xcresulttool','get','test-results',kind,'--path',str(path),timeout=60))
    summary=result('summary')
    row['phase']=7
    details=result('tests')
    row['phase']=8
    need(_test_plan(scratch)==plan,'plan changed')
    native_result(row,summary,details,device,log)
    if m!=3:row['settings']=installed(sim,read,device)
    row['phase']=9
    row['clock'][5]=span(query)
    follow_if_needed(row,args,unit,project,plan,game_pid)

def incomplete(row,reason):
    row.update(reason=reason,native='',nativeCounts=[],records=[])

def run(doc,project):
    global ACTIVE
    doc['xcode'],doc['sdk']=select_developer()
    require_metal(component)
    known=set()
    plan=None
    for index,(f,m) in enumerate(CASES):
        ACTIVE=m
        row=empty(f,m)
        begin=time.monotonic()
        unit=None
        row['phase']=1
        try:
            budget(10,235)
            unit=owned(f,known)
            if plan is None:
                need(index==0,'single build')
                build=time.monotonic()
                try:plan=compile_once(doc,project,unit[0])
                finally:row['clock'][0]=span(build)
            remaining=len(CASES)-index-1
            maximum=min(SLOTS[index],max(210,int(end-time.monotonic()-140-remaining*1490)))
            one(row,unit,project,plan,maximum)
        except subprocess.TimeoutExpired:incomplete(row,1)
        except (KeyError,ValueError,TypeError,AssertionError):incomplete(row,2)
        except subprocess.CalledProcessError:incomplete(row,3)
        except Exception:incomplete(row,4)
        finally:
            if unit is not None:
                cleaning=time.monotonic()
                try:
                    release(unit)
                    row['clean']=True
                except Exception:incomplete(row,5)
                finally:row['clock'][6]=span(cleaning)
        row['elapsed']=max(1,int(1000*(time.monotonic()-begin))-row['reference']['elapsed'])
        try:
            if not row['reason']:prove(row,f,m)
        except Exception:incomplete(row,6)
        try:numeric(row,f,m)
        except Exception:
            row=empty(f,m);incomplete(row,7)
        doc['rows'].append(row)
        need(plan is not None,'build incomplete')
    doc['state']=1 if all(v['exit']==0 and not v['reason']for v in doc['rows']) else 4

def main():
    global end,scratch
    start=time.monotonic()
    end=start+GLOBAL_BUDGET
    e=os.environ
    guard(e)
    need(platform.system()=='Darwin' and platform.machine()=='arm64' and sys.argv[1:]==[])
    project,cfg,driver=inventory(ROOT)
    bound=identity(e['GITHUB_SHA'],int(e['GITHUB_RUN_ID']),cfg,driver)
    doc=dict(bound,state=0,xcode='',sdk='',plan='',buildCode=-1,rows=[],secondsMS=0,failLine=[])
    output=Path(e['RUNNER_TEMP']).resolve(strict=True)/'help22-arm.json'
    need(not output.exists() and not output.is_symlink())
    try:
        with tempfile.TemporaryDirectory(prefix='help22-') as td:
            scratch=Path(td).resolve()
            need(read('git','-C',str(ROOT),'rev-parse','HEAD')==bound['commit'])
            folder=scratch/'neutral'
            for name,b in project.items():
                p=folder/name
                need(p.resolve().is_relative_to(folder))
                p.parent.mkdir(exist_ok=True,parents=True)
                with p.open('xb') as fp:fp.write(b)
                need(digest(p.read_bytes())==digest(b))
            run(doc,folder)
        doc['secondsMS']=max(1,int(1000*(time.monotonic()-start)))
        accept(doc,bound)
    except Exception:
        doc['state']=2
        doc['secondsMS']=max(1,int(1000*(time.monotonic()-start)))
    body=pack(dict(receipt=doc,digest=digest(pack(doc))))
    need(0<len(body)<64000)
    with output.open('xb') as stream:stream.write(body+b'\n')
    return doc['state'],body

if __name__=='__main__':
    with contextlib.redirect_stdout(io.StringIO()),contextlib.redirect_stderr(io.StringIO()):
        status,body=main()
    print('ARMRECEIPT '+body.decode('ascii'),flush=True)
    sys.exit(0 if status==1 else 1)
