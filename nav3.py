"""A single manual simulator build, three isolated methods. Numeric evidence only."""
from __future__ import annotations
import hashlib,json,os,platform,plistlib,re,signal,subprocess,sys,tempfile,time,uuid
from collections import Counter
from pathlib import Path
BASE=Path(__file__).resolve().parent
ROOT=BASE/'neutral'
OUT=Path('/tmp/nav3-1311')
BRANCH='ci/cm-nav3-1311'
FLOW='nav3-1311'
VERSION='1.3.11'
ENGINE='49b1e2c9c3034f95f48d65c06a921e33b3af2175'
NEUTRAL='e5ecf577f145cf9378f616aeade2b1d3d0d83ce655c7c9f517bf8edc0905f4c8'
TREE='aa115e892e4e0b2e8f119f6a89c09ff5ab32ee3fb4134ed122002f0f198f8544'
CONFIG='2c109bc59adee4a1801591e5ad0fa4dd003049a1e1a937d6cae9b54c52317ff7'
SCOPE=('testGenericMenuRapidReentryAndEditorOwnership', 'testSettingsInsertZoomReturnsToSameTabAndReadingLine', 'testDesktopZoomAndPanReturnOnlyToNestedHelp', 'testSavedFrameTwoEntrancesKeepSecondPageAndBlockSlots')
SITES=(9551, 9581, 9552, 9582, 9630, 9640, 9661, 9681, 9981, 10001, 9662, 9682, 9982, 10002, 9663, 9683, 9701, 9751, 9702, 9752, 9983, 10003, 9664, 9684, 9830, 9984, 10004, 9665, 9685, 9890, 9910, 9930, 9950, 9985, 10005, 9666, 9686, 9986, 10006, 17920, 17940, 17970, 18020, 18050, 18150, 18190, 18210, 18290, 18300, 21210, 21241, 21242, 21243, 21244, 18301, 18360)
TARGET='FairiesUITests'
GROUPS=[[name] for name in SCOPE]
INDEX={'iPad':[0,2],'iPhone':[0]}
MODELS={'iPad':('iPad Pro 11-inch (M5)','iPad Pro 11-inch (M4)','iPad Pro 13-inch (M5)','iPad Pro 13-inch (M4)'),
        'iPhone':('iPhone 17 Pro','iPhone 17','iPhone 16 Pro')}
RUNTIME='com.apple.CoreSimulator.SimRuntime.iOS-26-5'
XCODE='Xcode 26.6\nBuild version 17F113'
LIMIT=2170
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

def device_test(device,scratch,group,registered,family):
    need(family in INDEX and group-1 in INDEX[family],"foreign selector")
    need(type(group) is int and 1<=group<=len(GROUPS),"unknown reader group")
    need(_test_plan(scratch)==registered,"test plan changed")
    plan,_=registered
    base=invocation(device,scratch)
    destination=base[base.index("-destination")+1]
    bundle=scratch/("reader-"+family+"-"+str(group)+"-UI.xcresult")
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


def new(i):
    return dict(method=SCOPE[i],status='not-run',phase='pending',failedAt=None,events=[],trace=[],issues=[],cwg=[],diag=[],
                invalid=False,code=None,counts=[],xcvalid=False,plan='',stdout='',model='',runtime='',
                clean=False,error=0,elapsed=0)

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

def valid(events):
    return (type(events) is list and len(events)<=len(SITES) and
            all(type(n) is int and n in SITES for n in events) and
            [k for k in SITES if k in events]==events)

def note(row,i,n,line):
    if line.startswith('NAV-TEN46 '):
        hit=re.fullmatch(r'NAV-TEN46 ([1-9][0-9]{0,4})',line)
        if (i!=0 or not hit or len(row['events'])!=1 or row['events'][0][1]!='started'
            or not valid(row['diag']+[int(hit[1])])):return False
        row['diag'].append(int(hit[1]))
        return True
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

def proof(r,i,family):
    need(family in INDEX and i in INDEX[family] and valid(r['diag']) and (i==0 or not r['diag']),'scope')
    need(r['method']==SCOPE[i] and type(r['code']) is int and r['code']==0 and r['invalid'] is False and
         r['xcvalid'] is True and pack(r['counts'])==b'[1,0,0,1]' and not r['issues'],'native result')
    need(r['model'] in MODELS[family] and r['runtime']==RUNTIME and re.fullmatch(r'com\.apple\.CoreSimulator\.SimRuntime\.iOS-26(?:-\d+)+',r['runtime']),'device family')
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


def inventory(root):
    files={}
    for item in root.iterdir():
        if item.name=='.git':continue
        for path in (item,*item.rglob('*')):
            need(not path.is_symlink() and path.resolve()==path,'linked checkout')
            if path.is_dir():continue
            key=path.relative_to(root).as_posix()
            need(path.is_file() and re.fullmatch('[a-zA-Z0-9_./-]+',key)
                 and 0<path.stat().st_size<2_000_000 and len(files)<118,'checkout size')
            files[key]=digest(path.read_bytes())
    body=(root/'nav3.json').read_bytes()
    meta=json.loads(body)
    need(pack(meta)+b'\n'==body and digest(pack(meta))==TREE and digest(body)==files['nav3.json'],'metadata')
    need(meta['version']==VERSION and meta['build']=='16' and meta['branch']==BRANCH and
         meta['engine']==ENGINE and meta['neutral']==NEUTRAL and meta['targets']=={
             family:[SCOPE[i] for i in ns] for family,ns in INDEX.items()} and
         len(meta['product'])==114 and SCOPE[1:]==METHODS,'scope')
    expected={'neutral/'+k:v for k,v in meta['files'].items()}
    need(len(expected)==115 and set(meta['files'])==set(meta['product'])|{'Tests/FairiesUITests.swift'},'source list')
    need(set(files)==set(expected)|{'nav3.py','nav3.json','codemagic.yaml'} and
         all(files[k]==v for k,v in expected.items()),'payload')
    cfg=(root/'codemagic.yaml').read_bytes()
    token=files['nav3.py'].encode()
    need(digest(cfg)==files['codemagic.yaml'] and cfg.count(token)==1 and digest(cfg.replace(token,b'@@DRIVER@@'))==CONFIG,'workflow')
    return digest(pack(files))

def identity(env,family):
    need(env['CM_BRANCH']==BRANCH and env['CM_TRIGGER_SOURCE'].lower()=='api' and
         not env.get('CM_TAG') and not env.get('CM_PULL_REQUEST_NUMBER') and
         env.get('CM_PULL_REQUEST','').lower() in ('','false') and family in INDEX,'manual selection')
    build=env['CM_BUILD_ID'];commit=env['CM_COMMIT']
    need(re.fullmatch('[0-9a-f]{24}',build) and re.fullmatch('[0-9a-f]{40}',commit)
         and commit not in (ENGINE,'17d5f6184b2f8b0252bf07b69faed6bbddecc049'),'identifiers')
    return dict(workflow=FLOW,job=build,sha=commit,branch=BRANCH,family=family,provider='codemagic',
                version=VERSION,number=16,engine=ENGINE,neutral=NEUTRAL,schema='nav3cm1311.v1',admitted=0,
                tree=TREE,payload=inventory(BASE),fixture=digest((BASE/'nav3.json').read_bytes()),
                config=digest((BASE/'codemagic.yaml').read_bytes()),driver=digest(Path(__file__).read_bytes()),
                ui=digest((ROOT/'Tests/FairiesUITests.swift').read_bytes()))
def init(ctx):
    return dict(ctx,state='running',stage='setup',plan='',rows=[new(i) for i in INDEX[ctx['family']]],buildLines=[])
def write(doc,final=False):
    raw=pack(doc)
    need(len(raw)<32768,'evidence size')
    dest=OUT/(doc['family']+'.json')
    tmp=dest.with_suffix('.new')
    with tmp.open('xb') as h:h.write(raw+b'\n')
    tmp.replace(dest)
    if final:print('NAV3RESULT',doc['family'],raw.decode('ascii'),flush=True)

def budget(end,limit):
    left=min(limit,end-time.monotonic())
    if left<1:raise subprocess.TimeoutExpired('budget',1)
    return left
def commands(end):
    def read(*args,timeout=90):
        return subprocess.run(args,cwd=ROOT,timeout=budget(end,timeout),stdin=subprocess.DEVNULL,stdout=subprocess.PIPE,
                              stderr=subprocess.STDOUT,check=True,text=True,errors='replace').stdout.strip()
    def sim(*args,timeout=150):return read('xcrun','simctl',*args,timeout=timeout)
    return read,sim
def create(family,sim):
    before=available_devices(sim)
    model,kind,runtime=select_hardware(dict(devices={RUNTIME:before['devices'][RUNTIME]}),family)
    tag='Nav3-'+str(uuid.uuid4())
    device=str(uuid.UUID(sim('create',tag,kind,runtime))).upper()
    need(not any(x['udid'].upper()==device for arr in before['devices'].values() for x in arr),'existing simulator')
    check_created(sim,device,tag,kind,runtime)
    return model,(device,tag,kind,runtime)
def retire(identity,booted,stop):
    _,sim=commands(min(stop,time.monotonic()+45))
    check_created(sim,*identity)
    try:
        if booted:sim('shutdown',identity[0],timeout=18)
    finally:
        check_created(sim,*identity)
        sim('delete',identity[0],timeout=18)
def build_request(udid,scratch):
    args=invocation(udid,scratch)
    args[1]='build-for-testing'
    args.remove('-only-testing:'+TARGET+'/'+TARGET)
    args[args.index('-resultBundlePath')+1]=str(scratch/'build.xcresult')
    args[args.index('-jobs')+1]='2'
    return args+['-showBuildTimingSummary','COMPILER_INDEX_STORE_ENABLE=NO']

def prepare_pair(docs,scratch,end):
    read,sim=commands(end)
    def phase(key):
        for d in docs.values():
            d['stage']=key
            write(d)
        print('NAV3SETUP',key,flush=True)
    phase('xcode')
    need(platform.system()=='Darwin' and platform.machine()=='arm64','macOS arm64')
    need(read('xcodebuild','-version')==XCODE,'xcode')
    need(read('xcrun','--sdk','iphonesimulator','--show-sdk-version')=='26.5','sdk')
    def component(*args,timeout):
        key='metal-install' if args[0]=='xcodebuild' else (
            'metal-recheck' if docs['iPad']['stage']=='metal-install' else 'metal')
        phase(key)
        try:return 0,read(*args,timeout=min(timeout,330))
        except subprocess.CalledProcessError as exc:return exc.returncode,exc.stdout
    require_metal(component)
    phase('model')
    _,identity=create('iPad',sim)
    try:
        phase('build')
        cmd=build_request(identity[0],scratch)
        built=subprocess.run(cmd,cwd=ROOT,stdin=subprocess.DEVNULL,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,
                             timeout=budget(end-35,550))
        if built.returncode:
            for d in docs.values():
                d['buildLines']=[int(x) for x in re.findall(rb'\.swift:([1-9][0-9]{0,4}):[0-9]+: error:',built.stdout)[:12]]
            raise ValueError('compiler')
        phase('plan')
        plan=_test_plan(scratch)
    finally:retire(identity,False,end)
    for d in docs.values():d['plan']=plan[1]
    phase('ready')
    return plan

def failed_tree(summary,details,identity,i):
    need(summary.get('result')=='Failed' and summary.get('expectedFailures',0)==0,'test failure')
    unit,=summary['devicesAndConfigurations']
    need(matches_device(unit['device'],identity[0],identity[3]),'failure target')
    need(pack([unit.get(k) for k in ('passedTests','failedTests','skippedTests','expectedFailures')])==b'[0,1,0,0]','target counts')
    if 'devices' in details:
        one,=details['devices']
        need(matches_device(one,identity[0],identity[3]),'failure devices')
    cases=[]
    def walk(node):
        if node.get('nodeType')=='Test Case':
            cases.append([node['name'].rsplit('/',1)[-1].removesuffix('()'),node['result']])
        for child in node.get('children',[]):walk(child)
    for node in details['testNodes']:walk(node)
    need(cases==[[SCOPE[i],'Failed']],'failure tree')

def run_one(d,scratch,i,plan,stop):
    family=d['family']
    row=d['rows'][INDEX[family].index(i)]
    need(d['stage']=='ready' and row==new(i),'no retry')
    row['status']='running'
    def phase(key):
        row['phase']=key
        write(d)
        print('NAV3CASE',family,i,key,flush=True)
    def observe(data):
        row['stdout']=digest(data)
        for n,line in enumerate(data.decode('utf8','replace').splitlines(),1):
            note(row,i,n,line.strip())
    start=time.monotonic()
    device=None;booted=False;timed=False
    read,sim=commands(stop-36)
    try:
        phase('plan')
        need(_test_plan(scratch)==plan and plan[1]==d['plan'],'xctestrun changed')
        row['plan']=plan[1]
        phase('create')
        row['model'],device=create(family,sim)
        row['runtime']=device[3]
        phase('boot')
        sim('bootstatus',device[0],'-b',timeout=280)
        booted=True
        check_created(sim,*device,booted=True)
        args=device_test(device[0],scratch,i+1,plan,family)
        need([v for v in args if v.startswith(('-only-testing','-skip-testing'))]==[
            '-only-testing:'+TARGET+'/'+TARGET+'/'+SCOPE[i]],'selector')
        bundle=Path(args[args.index('-resultBundlePath')+1])
        phase('test')
        try:
            trial=subprocess.run(args,cwd=ROOT,stdin=subprocess.DEVNULL,stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT,timeout=budget(stop-78,850))
        except subprocess.TimeoutExpired as exc:
            observe(exc.stdout or b'')
            raise
        observe(trial.stdout)
        row['code']=trial.returncode
        phase('result')
        def report(key):
            return json.loads(read('xcrun','xcresulttool','get','test-results',key,'--path',str(bundle),timeout=45))
        summary=report('summary')
        counts=[summary.get(k) for k in ('passedTests','failedTests','skippedTests','totalTestCount')]
        for failure in summary.get('testFailures') or []:
            if isinstance(failure,dict):observe_issue(row,str(failure.get('failureText','')))
        phase('evidence')
        details=report('tests')
        need(_test_plan(scratch)==plan,'plan changed')
        if row['code']==65 and pack(counts)==b'[0,1,0,1]':
            failed_tree(summary,details,device,i)
            row['counts']=counts
            raise ValueError('observed native failure')
        need(row['code']==0 and pack(counts)==b'[1,0,0,1]','nonterminal')
        executed,_=verify_reader(summary,details,device[0],device[3],i+1)
        need(executed==[SCOPE[i]],'method')
        row.update(counts=counts,xcvalid=True)
        proof(row,i,family)
    except subprocess.TimeoutExpired:
        row.update(failedAt=row['phase'],error=4)
        timed=True
    except Exception:
        row.update(failedAt=row['phase'],error=1)
    finally:
        if device:
            phase('cleanup')
            try:
                retire(device,booted,stop)
                row['clean']=True
            except Exception:
                row['failedAt']=row['failedAt'] or 'cleanup'
                if not timed:row['error']=2
        row['elapsed']=int(time.monotonic()-start)
    if row['failedAt'] is None and row['clean']:
        row.update(status='passed',phase='complete')
    elif timed:row['status']='timeout'
    elif row['code']==65 and row['counts']==[0,1,0,1] and not row['invalid'] and [v for _,v in row['events']]==['started','failed']:
        row['status']='failed'
    else:row['status']='incomplete'
    write(d)

def launch(docs,scratch,start):
    try:plan=prepare_pair(docs,scratch,start+720)
    except Exception as exc:
        for d in docs.values():
            d.update(state='setup-timeout' if isinstance(exc,subprocess.TimeoutExpired) else 'setup-failed',plan='')
            write(d,True)
        return 1
    ordered=[('iPad',0,6),('iPad',2,4),('iPhone',0,6)]
    for n,(family,i,w) in enumerate(ordered):
        now=time.monotonic()
        deadline=now+(start+LIMIT-now)*w/sum(v[2] for v in ordered[n:])
        run_one(docs[family],scratch,i,plan,deadline)
        if i==INDEX[family][-1]:
            d=docs[family]
            d['state']='passed' if all(row['status']=='passed' for row in d['rows']) else 'failed'
            write(d,True)
    return int(not all(d['state']=='passed' for d in docs.values()))

def main():
    start=time.monotonic()
    need(sys.platform=='darwin' and sys.flags.isolated and sys.dont_write_bytecode and len(sys.argv)==1,'host')
    need(Path(os.environ['CM_BUILD_DIR']).resolve(strict=True)==BASE and not OUT.is_symlink(),'root')
    docs={f:init(identity(os.environ,f)) for f in INDEX}
    need(commands(start+20)[0]('/usr/bin/git','-C',str(BASE),'rev-parse','HEAD')==docs['iPad']['sha'],'commit')
    OUT.mkdir(mode=0o700)
    with tempfile.TemporaryDirectory(prefix='nav3-') as tmp:
        rc=launch(docs,Path(tmp).resolve(),start)
    need(inventory(BASE)==docs['iPad']['payload']==docs['iPhone']['payload'],'end inventory')
    return rc

if __name__=='__main__':
    try:rc=main()
    except Exception:
        print('NAV3SETUP abort',flush=True)
        rc=2
    raise SystemExit(rc)
