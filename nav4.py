"""One manual Circle workflow, one simulator build, four independently recorded XCTest results."""
import hashlib,json,os,plistlib,re,signal,subprocess,sys,tempfile,time,uuid
from collections import Counter
from pathlib import Path
BASE=Path(__file__).resolve().parent
ROOT=BASE/'neutral'
BRANCH='ci/circle-nav4-check-1310'
TREE='ece5863fd9a124bb4f37eca7c0a1de9f7956f4b64a1daa97a1be4296d4d5a16e'
SCOPE=('testGenericMenuRapidReentryAndEditorOwnership', 'testSettingsInsertZoomReturnsToSameTabAndReadingLine', 'testDesktopZoomAndPanReturnOnlyToNestedHelp', 'testSavedFrameTwoEntrancesKeepSecondPageAndBlockSlots')
TARGET='FairiesUITests'
GROUPS=[[name] for name in SCOPE]
CLOCK=Path('/tmp/nav4-clock')
RESULT=Path('/tmp/nav4.json')
XCODE='Xcode 26.6\nBuild version 17F113'
DEVELOPER='/Applications/Xcode-26.6.app/Contents/Developer'
LIMIT=2350
MODELS={'iPad': ('iPad Pro 11-inch (M5)', 'iPad Pro 11-inch (M4)', 'iPad Pro 13-inch (M5)', 'iPad Pro 13-inch (M4)')}
def need(value,message):
    if not value:
        raise ValueError(message)

def digest(data):
    return hashlib.sha256(data).hexdigest()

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
            "-only-testing:"+TARGET+"/"+TARGET,
            "-derivedDataPath",str(scratch/"DerivedData"),"-resultBundlePath",str(result),
            "-jobs","3","COPY_PHASE_STRIP=NO","STRIP_INSTALLED_PRODUCT=NO"]

def matches_device(machine,device,runtime):
    expected=runtime.split(".iOS-",1)[1].replace("-",".")
    return (machine["platform"]=="iOS Simulator" and machine["deviceId"].upper()==device
            and (machine["osVersion"]==expected or machine["osVersion"].startswith(expected+".")))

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

def ipad_test(device,scratch,group,registered):
    need(type(group) is int and 1<=group<=len(GROUPS),"unknown reader group")
    need(_test_plan(scratch)==registered,"test plan changed")
    plan,_=registered
    base=invocation(device,scratch)
    destination=base[base.index("-destination")+1]
    bundle=scratch/("reader-"+str(group)+"-UI.xcresult")
    need(not bundle.exists(),"reused result path")
    selectors=["-only-testing:"+TARGET+"/"+TARGET+"/"+name for name in GROUPS[group-1]]
    return ["xcodebuild","test-without-building","-xctestrun",str(plan),
            "-destination",destination,"-destination-timeout","180",
            "-parallel-testing-enabled","NO",*selectors,"-resultBundlePath",str(bundle)]

def verify_reader(summary,details,device,runtime,group):
    expected=GROUPS[group-1]
    counts=dict(passedTests=len(expected),failedTests=0,skippedTests=0,expectedFailures=0)
    need(summary.get("result")=="Passed" and type(summary.get("totalTestCount")) is int
         and summary["totalTestCount"]==len(expected),"incomplete reader batch")
    target,=summary["devicesAndConfigurations"]
    for row in (summary,target):
        need(all(type(row.get(k)) is int and row[k]==v for k,v in counts.items())
             and not row.get("testFailures"),"invalid reader counts")
    machine=target["device"]
    need(matches_device(machine,device,runtime),"foreign reader result")
    if "devices" in details:
        actual,=details["devices"]
        need(matches_device(actual,device,runtime) and actual["osVersion"]==machine["osVersion"],
             "foreign reader test tree")
    for row in (summary,target,details):
        need(not any(row.get(k) for k in ("errors","failures","crashes","testFailures","testErrors")),
             "other reader failures")
    executed=[]
    def walk(node):
        if node.get("nodeType")=="Test Case":
            name=node["name"].rsplit("/",1)[-1].removesuffix("()")
            need(node.get("result")=="Passed" and name in expected,"unexpected reader case")
            executed.append(name)
        need(node.get("nodeType")!="Failure Message" and node.get("result") not in
             ("Failed","Skipped","Expected Failure"),"reader failure in test tree")
        for child in node.get("children",[]):
            walk(child)
    for node in details["testNodes"]:
        walk(node)
    need(Counter(executed)==Counter(expected),"duplicate or missing reader test")
    return executed,machine["osVersion"]

def pack(obj):
    return json.dumps(obj,sort_keys=True,separators=(',',':'),allow_nan=False).encode()

def gate(env):
    need(env.get('CIRCLECI')=='true' and env.get('PD_EVENT')=='api' and
         env['PD_BRANCH']==BRANCH==env['CIRCLE_BRANCH'] and env['PD_DEVICE']=='iPad','manual branch')
    need(not any(env.get(k) for k in ('CIRCLE_TAG','CIRCLE_PULL_REQUEST','CIRCLE_PULL_REQUESTS')),'not a branch run')
    rev=env['CIRCLE_SHA1']
    need(env['PD_REVISION']==rev and re.fullmatch(r'[0-9a-f]{40}',rev),'commit')
    need(re.fullmatch(r'[1-9][0-9]{0,17}',env['CIRCLE_BUILD_NUM']),'build')
    need(re.fullmatch(r'[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}',env['CIRCLE_WORKFLOW_ID']),'workflow')
    return dict(workflow=env['CIRCLE_WORKFLOW_ID'],job=int(env['CIRCLE_BUILD_NUM']),sha=rev,
                branch=BRANCH,family='iPad',provider='circleci',schema='nav4pad1310.check32.v2',tree=TREE,
                driver=digest(Path(__file__).read_bytes()),admitted=0)

def write(doc):
    body=pack(doc)+b'\n'
    need(len(body)<65536,'output size')
    tmp=RESULT.with_suffix('.'+str(os.getpid()))
    with tmp.open('xb') as f:f.write(body)
    tmp.replace(RESULT)

def read(cmd,timeout):
    return subprocess.run(cmd,stdin=subprocess.DEVNULL,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,
                          cwd=ROOT,text=True,errors='replace',timeout=timeout,check=True).stdout.strip()

def component(*args,timeout):
    try:return 0,read(args,timeout)
    except subprocess.CalledProcessError as e:return e.returncode,e.stdout

def sim(*args,timeout=180):
    return read(['xcrun','simctl',*args],timeout)

def read_report(path,key):
    return json.loads(read(['xcrun','xcresulttool','get','test-results',key,'--path',str(path)],90))

def sample(row):
    step,w,h,x,y,*cap=row
    if len(cap)!=9 or not (44<=x<=w and 44<=y<=h):return False
    if step==1 and not (276<=w==h<=490):return False
    if step==2 and (w,h)!=(320,160):return False
    if step==3 and (w,h)!=(224,132):return False
    if step==4 and not (528<=w<=720 and 132<=h<=160 and w>=4*h):return False
    hit,ax=cap[:2]
    return (1<=step<=4 and 131072<=hit<=262143 and max(cap[1:])<=255
        and hit & 5647==5647 and hit & 10736==0 and (hit>>14)&7 in (1,2)
        and ax&31==31 and not ax&64 and cap[5:7]==[1,1] and cap[8]==0)

"""Numeric-only iPad optic diagnostics. No result admission from log rows."""
import re
METHODS=('testSettingsInsertZoomReturnsToSameTabAndReadingLine',
         'testDesktopZoomAndPanReturnOnlyToNestedHelp',
         'testSavedFrameTwoEntrancesKeepSecondPageAndBlockSlots')

def _pf_valid(r):
    if type(r)is not list or not 3<=len(r)<=28 or not all(type(x)is int and 0<=x<=999999 for x in r):return False
    which,tag,phase,*v=r
    if tag not in (1,2,3) or phase not in range(1,8):return False
    if which==310:
        return phase>=4 and (v==[0] or (len(v)==11 and v[0]==1 and max(v)<=9999 and
                v[3]<=255 and v[5]<=255 and v[6]<=31 and v[7]<=127 and v[8]<=31 and v[9]<=3))
    if which!=136 or (phase<4 and tag!=3):return False
    if phase==1:return not v
    if phase==2:return len(v)==4 and 1<=v[0]<=9999 and v[1]<=v[0] and v[2]<=min(3,v[0]-v[1])
    if phase==3:return v in ([0],[1])
    return v==[0] or (len(v)==25 and v[0]==1 and max(v[1:17])<=9999 and v[12]<=511
               and v[13]<=1023 and v[14]<=4 and max(v[17:])<=10000 and v[23]<=7 and v[24]<=1)

def event(method,line):
    if type(line)is not str or not line.startswith(('NAV-PD136','NAV-PF310')):return None
    m=re.fullmatch(r'NAV-(PD136|PF310)((?: (?:0|[1-9][0-9]{0,5})){2,27})',line)
    if not m or method not in METHODS:return [0]
    row=[136 if m[1]=='PD136' else 310,*map(int,m[2].split())]
    return row if _pf_valid(row) and row[1]==METHODS.index(method)+1 else [0]

def samples_ok(method,rows):
    if method not in METHODS or type(rows)is not list or not all(_pf_valid(row) for row in rows):return False
    tag=METHODS.index(method)+1
    expected=([[136,3,n] for n in (1,2,3)] if tag==3 else [])+[
        [channel,tag,n] for n in (4,5,7) for channel in (136,310)]
    if [r[:3] for r in rows]!=expected:return False
    if tag==3 and (rows[1][5]!=3 or rows[1][6]>=32000 or rows[2][3:]!=[1]):return False
    # Both independent observation streams must be readable. Native XCTest and
    # XCResult still own pass/fail, including the pan, shield and return steps.
    if any(r[3]!=1 for r in rows[-6:]):return False
    initial,final=rows[-6][3:],rows[-2][3:]
    return (initial[24]==1 and final[19]==initial[19]+1 and final[20]==initial[20]+1 and
            final[21]==initial[21] and 110<=rows[-1][-1]<=600)


def inventory(root):
    body=(root/'nav4.json').read_bytes()
    meta=json.loads(body)
    need(pack(meta)+b'\n'==body and digest(pack(meta))==TREE,'manifest')
    need(meta['version']=='1.3.10' and meta['branch']==BRANCH and meta['targets']=={'iPad':list(SCOPE)}
         and len(meta['product'])==114 and SCOPE[1:]==METHODS,'scope')
    paths={}
    for f in root.rglob('*'):
        k=f.relative_to(root).as_posix()
        if k.split('/')[0]=='.git':continue
        need(f.resolve()==f and not f.is_symlink(),'redirection')
        if f.is_dir():continue
        need(f.is_file() and 0<f.stat().st_size<2_000_000,'file')
        paths[k]=digest(f.read_bytes())
    expected={'neutral/'+k:v for k,v in meta['files'].items()}
    need(len(expected)==115 and set(meta['files'])==set(meta['product'])|{'Tests/FairiesUITests.swift'},'source list')
    need(set(paths)==set(expected)|{'nav4.py','nav4.json','.circleci/config.yml'} and
         all(paths[k]==v for k,v in expected.items()),'stage')
    return digest(pack(paths))

def identity(env):
    ctx=gate(env)
    ctx.update(payload=inventory(BASE),fixture=digest((BASE/'nav4.json').read_bytes()),
               ui=digest((ROOT/'Tests/FairiesUITests.swift').read_bytes()))
    return ctx

def new(i):
    return dict(method=SCOPE[i],status='not-run',phase='pending',failedAt=None,events=[],trace=[],issues=[],cwg=[],
                invalid=False,code=None,counts=[],xcvalid=False,plan='',stdout='',model='',runtime='',
                clean=False,error=0,elapsed=0)

def init(ctx):
    return dict(ctx,state='running',stage='setup',plan='',rows=[new(i) for i in range(4)])

def packet(ctx):
    d=json.loads(RESULT.read_bytes())
    need({k:d[k] for k in ctx}==ctx and d['state']=='running','context')
    return d

def mark(row,values):
    if values not in row['issues'] and len(row['issues'])<20:row['issues'].append(values)

def observe_issue(row,line):
    # XCResult and the console can carry the same message. Never retain text.
    for m in re.finditer(r'\bCW136 ([1-4]) ([1-9]) \[([1-9][0-9]{0,4}) checks in ([0-9]{1,4})s\] CWQ=([1-9][0-9]?),([0-9]{1,5}),([0-9]{1,5}) line [1-9][0-9]{0,3}\b',line):
        step,op,n,seconds,why,captured,aligned=map(int,m.groups())
        if (row['method']==SCOPE[0] and op in {1:(2,9),2:(2,3,9),3:(2,4,7,8,9),4:(2,7,8,9)}[step]
                and why in {*range(1,16),*range(20,51),*range(52,63),*range(64,68)}
                and 0<=aligned<=max(0,captured-1) and captured<=n):
            mark(row,[1,step,op,n,seconds,why,captured,aligned])
    for m in re.finditer(r'\bline ([1-9][0-9]{0,3})\b|FairiesUITests\.swift:([1-9][0-9]{0,3})\b',line):
        mark(row,[2,int(m[1] or m[2])])
    for i,k in enumerate(('timed out','not hittable','launch failed','missing transition','assertion failed',
                          'failed to launch','failed to boot','connection interrupted','test crashed'),3):
        if k in line.lower():mark(row,[i])

def note(row,i,n,line):
    if line.startswith('NAV-CWG32 '):
        if i!=0 or len(row['cwg'])>=20:return False
        m=re.fullmatch(r'NAV-CWG32 ([1-4]) ([2345789]) ([12]) ([1-6])'+r' (0|[1-9][0-9]{0,4})'*4,line)
        if not m:return False
        values=list(map(int,m.groups()))
        if max(values[4:])>65535 or values in row['cwg']:return False
        row['cwg'].append(values)
        return True
    before=len(row['issues'])
    if line.startswith("Test Case '"):
        m=re.fullmatch(r"Test Case '-\[FairiesUITests\.FairiesUITests (test[A-Za-z0-9_]+)\]' (started|passed|failed|skipped)(?: \([0-9.]+ seconds?\))?\.",line)
        if not m or m[1]!=SCOPE[i] or len(row['events'])>=2:row['invalid']=True
        else:row['events'].append([n,m[2]])
        return True
    if line.startswith(('NAV-CW136','NAV-PD136','NAV-PF310')):
        r=event(SCOPE[i],line)
        if line.startswith('NAV-CW136'):
            m=re.fullmatch(r'NAV-CW136 ([1-4]) ([1-9]\d{2}) ([1-9]\d{2}) ([1-9]\d{1,2}) ([1-9]\d{1,2}) ([1-2]\d{5}(?:,(?:0|[1-9]\d{0,2})){8})',line)
            r=list(map(int,line[10:].replace(',',' ').split())) if m and i==0 else [0]
            if r==[0] or not sample(r) or r[0]!=len(row['trace'])+1:r=[0]
        if (not r or r==[0] or len(row['trace'])>=12 or len(row['events'])!=1 or row['events'][0][1]!='started'):
            row['invalid']=True
        else:row['trace'].append([n,r])
        return True
    if 'error:' in line or 'CWQ=' in line:observe_issue(row,line)
    return before!=len(row['issues'])

def proof(r,i):
    need(r['method']==SCOPE[i] and type(r['code']) is int and r['code']==0 and r['invalid'] is False and
         r['xcvalid'] is True and pack(r['counts'])==b'[1,0,0,1]' and not r['issues'],'native result')
    need(r['model'] in MODELS['iPad'] and re.fullmatch(r'com\.apple\.CoreSimulator\.SimRuntime\.iOS-26(?:-\d+)+',r['runtime']),'device family')
    need(all(re.fullmatch('[0-9a-f]{64}',r[k]) for k in ('plan','stdout')),'plan and output')
    (a,first),(b,last)=r['events']
    times=[a]+[n for n,_ in r['trace']]+[b]
    need([first,last]==['started','passed'] and times==sorted(set(times)) and
         all(type(n)is int and 0<n<10**9 for n in times),'native event order')
    rows=[v for _,v in r['trace']]
    if i==0:
        need(len(rows)==4 and all(type(v)is list and len(v)==14 and
             all(type(k)is int and 0<=k<=999999 for k in v) and v[0]==step and sample(v)
             for step,v in enumerate(rows,1)),'four measured window steps')
        need(all(all(a<=b for a,b in zip(p[7:],q[7:])) for p,q in zip(rows,rows[1:])),'caption counters')
    else:need(samples_ok(SCOPE[i],rows),'three zoom phases')

def create():
    before=available_devices(sim)
    model,kind,runtime=select_hardware(before,'iPad')
    tag='Navigation-'+str(uuid.uuid4())
    device=str(uuid.UUID(sim('create',tag,kind,runtime))).upper()
    need(not any(x['udid'].upper()==device for arr in before['devices'].values() for x in arr),'existing simulator')
    check_created(sim,device,tag,kind,runtime)
    return model,(device,tag,kind,runtime)

def retire(identity,booted):
    device=identity[0]
    check_created(sim,*identity)
    try:
        if booted:sim('shutdown',device,timeout=35)
    finally:
        check_created(sim,*identity)
        sim('delete',device,timeout=35)

def compile_once(ctx,scratch):
    d=packet(ctx)
    def phase(key):
        d['stage']=key
        write(d)
    phase('xcode')
    need(read(['xcodebuild','-version'],45)==XCODE,'wrong toolchain')
    phase('metal')
    require_metal(component)
    phase('discover')
    _,device=create()
    try:
        phase('build')
        args=invocation(device[0],scratch)
        args[1]='build-for-testing'
        args.remove('-only-testing:'+TARGET+'/'+TARGET)
        args[args.index('-resultBundlePath')+1]=str(scratch/'build.xcresult')
        args[args.index('-jobs')+1]='2'
        args.extend(['-showBuildTimingSummary','COMPILER_INDEX_STORE_ENABLE=NO'])
        result=subprocess.run(args,cwd=ROOT,stdin=subprocess.DEVNULL,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
        need(result.returncode==0,'build')
        d['plan']=_test_plan(scratch)[1]
    finally:retire(device,False)
    phase('ready')
    return 0

def run_one(ctx,scratch,i):
    d=packet(ctx)
    need(d['stage']=='ready' and d['rows'][i]==new(i),'no retry')
    row=d['rows'][i]
    row['status']='running'
    def phase(name):
        row['phase']=name
        write(d)
    device=None
    booted=False
    try:
        phase('plan')
        reg=_test_plan(scratch)
        need(reg[1]==d['plan'],'stale plan')
        row['plan']=reg[1]
        phase('create')
        row['model'],device=create()
        row['runtime']=device[3]
        phase('boot')
        sim('bootstatus',device[0],'-b',timeout=240)
        booted=True
        check_created(sim,*device,booted=True)
        args=ipad_test(device[0],scratch,i+1,reg)
        need([v for v in args if v.startswith(('-only-testing','-skip-testing'))]==[
            '-only-testing:'+TARGET+'/'+TARGET+'/'+SCOPE[i]],'selector')
        bundle=Path(args[args.index('-resultBundlePath')+1])
        phase('test')
        h=hashlib.sha256()
        with subprocess.Popen(args,cwd=ROOT,stdin=subprocess.DEVNULL,stdout=subprocess.PIPE,stderr=subprocess.STDOUT) as p:
            for n,line in enumerate(p.stdout,1):
                h.update(line)
                if note(row,i,n,line.decode('utf-8','replace').strip()):write(d)
            row.update(stdout=h.hexdigest(),code=p.wait())
        phase('result')
        summary=read_report(bundle,'summary')
        counts=[summary.get(k) for k in ('passedTests','failedTests','skippedTests','totalTestCount')]
        if all(type(n)is int and 0<=n<=100 for n in counts):row['counts']=counts
        for failure in summary.get('testFailures') or []:
            if isinstance(failure,dict):observe_issue(row,str(failure.get('failureText','')))
        phase('evidence')
        executed,_=verify_reader(summary,read_report(bundle,'tests'),device[0],device[3],i+1)
        need(executed==[SCOPE[i]],'method')
        row['xcvalid']=True
        proof(row,i)
    except Exception:
        row['failedAt']=row['phase']
        row['error']=1
    finally:
        if device:
            phase('cleanup')
            try:
                retire(device,booted)
                row['clean']=True
            except Exception:
                row['failedAt']=row['failedAt'] or 'cleanup'
                row['error']=2
    if row['failedAt'] is None and row['clean']:
        row['status']='passed'
        phase('complete')
        return 0
    row['status']='failed' if any(v=='failed' for _,v in row['events']) else 'incomplete'
    write(d)
    return 1

def isolated(scratch,index,budget):
    if budget<1:return 'timeout'
    cmd=[sys.executable,'-I','-B',str(BASE/'nav4.py'),str(index),str(scratch)]
    with subprocess.Popen(cmd,start_new_session=True,stdin=subprocess.DEVNULL,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL) as p:
        try:return 'ok' if p.wait(timeout=budget)==0 else 'failed'
        except subprocess.TimeoutExpired:
            try:os.killpg(p.pid,signal.SIGKILL)
            except ProcessLookupError:pass
            p.wait(timeout=5)
            return 'timeout'

def supervise(ctx,scratch,start):
    need(not RESULT.exists() and not RESULT.is_symlink() and 0<=time.monotonic()-start<LIMIT,'clock')
    write(init(ctx))
    outcome=isolated(scratch,-1,min(820,LIMIT-(time.monotonic()-start)))
    d=packet(ctx)
    if outcome!='ok' or d['stage']!='ready':
        d['state']='setup-timeout' if outcome=='timeout' else 'setup-failed'
        write(d)
        return 1
    for i in range(4):
        before=time.monotonic()
        # Preserve a full independent window for every later invocation.
        remaining=LIMIT-(before-start)-5
        budget=min(720,remaining/(4-i))
        outcome=isolated(scratch,i,budget)
        d=packet(ctx)
        r=d['rows'][i]
        r['elapsed']=int(time.monotonic()-before)
        if outcome!='ok' or r['status']!='passed':
            r['status']='timeout' if outcome=='timeout' else ('failed' if r['status']=='failed' else 'incomplete')
            r['failedAt']=r['failedAt'] or r['phase']
            r['error']=4 if outcome=='timeout' else (r['error'] or 3)
        else:
            try:
                proof(r,i)
                need(r['clean'] is True and r['phase']=='complete' and r['plan']==d['plan'],'incomplete')
            except Exception:
                r.update(status='incomplete',error=5,failedAt='evidence')
        print('Navigation iPad',i+1,r['status'],r['failedAt'],r['counts'],len(r['trace']),r['elapsed'],flush=True)
        write(d)
    d['state']='passed' if all(r['status']=='passed' for r in d['rows']) else 'failed'
    write(d)
    return int(d['state']!='passed')

def main():
    global ROOT
    need(sys.platform=='darwin' and sys.flags.isolated and sys.dont_write_bytecode,'macOS')
    ctx=identity(os.environ)
    need(Path(DEVELOPER).is_dir(),'xcode')
    os.environ['DEVELOPER_DIR']=DEVELOPER
    if len(sys.argv)==1:
        need(CLOCK.is_file() and not CLOCK.is_symlink() and read(['/usr/bin/git','rev-parse','HEAD'],10)==ctx['sha'],'checkout')
        with tempfile.TemporaryDirectory(prefix='nav4-') as tmp:
            return supervise(ctx,Path(tmp).resolve(),float(CLOCK.read_text('ascii')))
    need(len(sys.argv)==3 and sys.argv[1] in ('-1','0','1','2','3'),'worker role')
    idx=int(sys.argv[1])
    scratch=Path(sys.argv[2])
    need(scratch.name.startswith('nav4-') and scratch.parent==Path(tempfile.gettempdir()).resolve() and
         scratch.is_dir() and scratch.resolve()==scratch,'scratch')
    ROOT=scratch/'project'
    for k,signature in json.loads((BASE/'nav4.json').read_bytes())['files'].items():
        f=ROOT/k
        need(f.resolve()==f and f.is_relative_to(ROOT),'project path')
        if idx<0:
            f.parent.mkdir(parents=True,exist_ok=True)
            with f.open('xb') as dest:dest.write((BASE/'neutral'/k).read_bytes())
        need(digest(f.read_bytes())==signature,'inconsistent project')
    return compile_once(ctx,scratch) if idx<0 else run_one(ctx,scratch,idx)
if __name__=='__main__':
    try:sys.exit(main())
    except Exception:raise SystemExit(2) from None
