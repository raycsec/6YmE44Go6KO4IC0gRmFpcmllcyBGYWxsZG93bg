"""Only the rapid-menu method runs. One ARM build, one fresh simulator per family."""

from __future__ import annotations
import hashlib,os,json,platform,subprocess,sys,re,time,uuid,tempfile,plistlib,io,contextlib
from pathlib import Path
from collections import Counter


VERSION='1.3.22'
BUILD=27
APP='0591898239d7a43a345bc9c7e4675aec5f9044fd'
BRANCH='ci/engine-nav10-return-arm-1322'
FLOW='.github/workflows/nav10-return-arm-1322.yml'
TITLE='Navigation menu return ARM 1.3.22'
NAME='testGenericMenuRapidReentryAndEditorOwnership'
FAMILIES=('iPhone', 'iPad')
TARGETS={'iPhone': [10], 'iPad': [10]}
ROOT_ID='c62c7ee97677d25ad10b306bba39640ebe59bce736c559c79f9d4a275087f369'
CONFIG_ID='8506a65262cadcbf2eddad2a9237018a437b1054049c48851240ec63aa82f163'
NT1_UI='9f6348a5cc821df91634f3f89c63f5fe40357916c91a58d13e45c12cf4869714'
ONLY='-only-testing:FairiesUITests/FairiesUITests/testGenericMenuRapidReentryAndEditorOwnership'
INDEX={'iPhone': [0], 'iPad': [0]}
SCOPE=('testGenericMenuRapidReentryAndEditorOwnership',)
GROUPS=[['testGenericMenuRapidReentryAndEditorOwnership']]
TARGET='FairiesUITests'

SITES=(9551, 9581, 9552, 9582, 9630, 9640, 9661, 9681, 9981, 10001, 9662, 9682, 9982, 10002, 9663, 9683, 9701, 9703, 9711, 9721, 9731, 9741, 9743, 9751, 9702, 9704, 9712, 9722, 9732, 9742, 9744, 9752, 9983, 10003, 9664, 9684, 9830, 9984, 10004, 9665, 9685, 22001, 22002, 22003, 22004, 22005, 22006, 22008, 22009, 22011, 22012, 22013, 22014, 22015, 22016, 22018, 22019, 22021, 22022, 22023, 22024, 22025, 22026, 22028, 22029, 22031, 22032, 22033, 22034, 22035, 22036, 22038, 22039, 22041, 22042, 22043, 22044, 22045, 22046, 22048, 22049, 22051, 22052, 22053, 22054, 22055, 22056, 22058, 22059, 22061, 22062, 22063, 22064, 22065, 22066, 22068, 22069, 22071, 22072, 22073, 22074, 22075, 22076, 22078, 22079, 22081, 22082, 22083, 22084, 22085, 22086, 22088, 22089, 22091, 22092, 22093, 22094, 22095, 22096, 22098, 22099, 22101, 22102, 22103, 22104, 22105, 22106, 22108, 22109, 22111, 22112, 22113, 22114, 22115, 22116, 22118, 22119, 22121, 22122, 22123, 22124, 22125, 22126, 22128, 22129, 9890, 9910, 9930, 9950, 9985, 10005, 9666, 9686, 9986, 10006, 17920, 17940, 17970, 18020, 18050, 18150, 18190, 18210, 18290, 18300, 21210, 21241, 21242, 23000, 23001, 23002, 23003, 23004, 23005, 23006, 23007, 23008, 23010, 23011, 23012, 23013, 23014, 23015, 23016, 23017, 23018, 23099, 21243, 21244, 18301, 18360, 24000, 24001, 24101, 24102, 24103, 24104, 24105, 24106, 24108, 24109, 24111, 24112, 24113, 24114, 24115, 24116, 24118, 24119, 24121, 24122, 24123, 24124, 24125, 24126, 24128, 24129, 24131, 24132, 24133, 24134, 24135, 24136, 24138, 24139, 24141, 24142, 24143, 24144, 24145, 24146, 24148, 24149, 24151, 24152, 24153, 24154, 24155, 24156, 24158, 24159, 24161, 24162, 24163, 24164, 24165, 24166, 24168, 24169, 24171, 24172, 24173, 24174, 24175, 24176, 24178, 24179, 24181, 24182, 24183, 24184, 24185, 24186, 24188, 24189, 24191, 24192, 24193, 24194, 24195, 24196, 24198, 24199, 24201, 24202, 24203, 24204, 24205, 24206, 24208, 24209, 24211, 24212, 24213, 24214, 24215, 24216, 24218, 24219, 24221, 24222, 24223, 24224, 24225, 24226, 24228, 24229, 24300, 24401, 24402, 24403, 24404, 24405, 24406, 24408, 24409, 24411, 24412, 24413, 24414, 24415, 24416, 24418, 24419, 24421, 24422, 24423, 24424, 24425, 24426, 24428, 24429, 24431, 24432, 24433, 24434, 24435, 24436, 24438, 24439, 24441, 24442, 24443, 24444, 24445, 24446, 24448, 24449, 24451, 24452, 24453, 24454, 24455, 24456, 24458, 24459, 24461, 24462, 24463, 24464, 24465, 24466, 24468, 24469, 24471, 24472, 24473, 24474, 24475, 24476, 24478, 24479, 24481, 24482, 24483, 24484, 24485, 24486, 24488, 24489, 24491, 24492, 24493, 24494, 24495, 24496, 24498, 24499, 24501, 24502, 24503, 24504, 24505, 24506, 24508, 24509, 24511, 24512, 24513, 24514, 24515, 24516, 24518, 24519, 24521, 24522, 24523, 24524, 24525, 24526, 24528, 24529, 24600, 24601, 24602, 24603, 24604, 24605, 24606, 24607, 24608, 24609)


MODELS={'iPad':('iPad Pro 11-inch (M5)','iPad Pro 11-inch (M4)','iPad Pro 13-inch (M5)','iPad Pro 13-inch (M4)'),
        'iPhone':('iPhone 17 Pro','iPhone 17','iPhone 16 Pro')}
RUNTIME='com.apple.CoreSimulator.SimRuntime.iOS-26-5'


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

def build_request(udid,scratch):
    args=invocation(udid,scratch)
    args[1]='build-for-testing'
    args[args.index('-destination-timeout')+1]='660'
    args.remove('-only-testing:'+TARGET+'/'+TARGET)
    args[args.index('-resultBundlePath')+1]=str(scratch/'build.xcresult')
    args[args.index('-jobs')+1]='2'
    return args+['-showBuildTimingSummary','COMPILER_INDEX_STORE_ENABLE=NO']+['SWIFT_COMPILATION_MODE=incremental', 'SWIFT_ENABLE_BATCH_MODE=YES', 'OTHER_SWIFT_FLAGS=$(inherited) -j2 -driver-batch-count 6 -gline-tables-only']


def need(ok,why='record'):
    if not ok:raise ValueError(why)
def pack(v):return json.dumps(v,sort_keys=True,separators=(',',':'),allow_nan=False).encode()
def digest(data):return hashlib.sha256(data).hexdigest()
sha=digest
def chosen():return [NAME]
def ordinals():return {10}
def inventory(repo):
    found={}
    for top in repo.iterdir():
        if top.name=='.git':continue
        for p in (top,*top.rglob('*')):
            need(p.resolve()==p and not p.is_symlink(),'links')
            if p.is_dir():continue
            k=p.relative_to(repo).as_posix()
            need(re.fullmatch(r'[A-Za-z0-9._/-]+',k) and p.is_file() and 0<p.stat().st_size<500000 and len(found)<118)
            found[k]=digest(p.read_bytes())
    data=(repo/'nav10.json').read_bytes()
    meta=json.loads(data)
    need(pack(meta)+b'\n'==data and digest(pack(meta))==ROOT_ID)
    targets={k:[NAME] for k in FAMILIES}
    need(meta['version']==VERSION and meta['build']==BUILD and meta['app']==APP and meta['branch']==BRANCH and
         meta['targets']==TARGETS and meta['selected']==targets and len(meta['production'])==114 and
         meta['ui']==meta['files']['Tests/FairiesUITests.swift']==NT1_UI and len(meta['files'])==115)
    entries={'neutral/'+k:v for k,v in meta['files'].items()}
    need(set(found)==set(entries)|{FLOW,'nav10.py','nav10.json'} and all(found[k]==v for k,v in entries.items()))
    yaml=(repo/FLOW).read_bytes();pin=found['nav10.py'].encode()
    need(digest(yaml)==found[FLOW] and yaml.count(pin)==1 and digest(yaml.replace(pin,b'@@DRIVER@@'))==CONFIG_ID)
    return digest(pack(found))
def scope(e,ev):
    need(e['GITHUB_ACTIONS']=='true' and e['GITHUB_EVENT_NAME']=='push' and e['GITHUB_JOB']=='nav10' and
         e['GITHUB_REF']=='refs/heads/'+BRANCH and e['GITHUB_RUN_ATTEMPT']=='1' and
         e['NAV10_CREATED']=='true' and e['RUNNER_ARCH']=='ARM64' and e['RUNNER_OS']=='macOS')
    run=e['GITHUB_RUN_ID'];commit=e['GITHUB_SHA']
    need(re.fullmatch('[1-9][0-9]{0,17}',run) and re.fullmatch('[a-f0-9]{40}',commit) and
         len(set(commit))>1 and commit!=APP and ev['created'] is True and ev['deleted'] is False and ev['forced'] is False
         and ev['after']==commit and ev['ref']==e['GITHUB_REF'] and ev['before']=='0'*40,'initial push')
    return int(run),commit
def identity(run,commit,tree):
    return dict(schema='nav10-arm.1',workflow=FLOW,branch=BRANCH,version=VERSION,build=BUILD,engine=APP,
                input=tree,manifest=ROOT_ID,ui=NT1_UI,sha=commit,run=run,attempt=1,job='nav10',admitted=0)
def developer():
    choices=[]
    for p in Path('/Applications').iterdir():
        m=re.fullmatch(r'Xcode[_-](26(?:\.\d+){0,2})\.app',p.name)
        if m and (p/'Contents/Developer').is_dir():
            choices.append((tuple(map(int,m[1].split('.'))),p.name,str(p/'Contents/Developer')))
    need(choices,'Xcode')
    return max(choices)[2]
def limit(end,maxsec):
    n=min(end-time.monotonic(),maxsec)
    if n<1:raise subprocess.TimeoutExpired('budget',1)
    return n
def readers(root,end):
    def read(*cmd,timeout=90):
        return subprocess.run(cmd,stdin=subprocess.DEVNULL,cwd=root,stderr=subprocess.STDOUT,stdout=subprocess.PIPE,
                  text=True,errors='replace',check=True,timeout=limit(end,timeout)).stdout.strip()
    def sim(*cmd,timeout=90):return read('xcrun','simctl',*cmd,timeout=timeout)
    return read,sim
def setup(doc,root,end):
    need(platform.system()=='Darwin' and platform.machine()=='arm64')
    os.environ['DEVELOPER_DIR']=developer()
    read,sim=readers(root,end)
    version=re.fullmatch(r'Xcode (26(?:\.\d+){0,2})',read('xcodebuild','-version').splitlines()[0])
    sdk=read('xcrun','--sdk','iphonesimulator','--show-sdk-version')
    need(version and re.fullmatch(r'26(?:\.\d+){0,2}',sdk))
    doc.update(xcode=version[1],sdk=sdk,stage='metal')
    def component(*cmd,timeout):
        try:answer=0,read(*cmd,timeout=min(timeout,140))
        except subprocess.CalledProcessError as exc:answer=exc.returncode,exc.stdout
        except subprocess.TimeoutExpired:
            doc['metal'].append(-900)
            raise
        doc['metal'].append(answer[0])
        return answer
    require_metal(component)
    doc['stage']='model'
    before=available_devices(sim)
    devices=before
    devices={'devices':{RUNTIME:devices['devices'][RUNTIME]}}
    which={f:select_hardware(devices,f) for f in FAMILIES}
    need(which['iPhone'][2]==which['iPad'][2],'runtime pair')
    doc['runtime']=which['iPhone'][2]
    return which,before
def build(doc,root,tmp,device,end):
    doc['stage']='compile'
    args=build_request(device,tmp)
    try:
        proc=subprocess.run(args,cwd=root,stdin=subprocess.DEVNULL,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,
                            timeout=limit(end,1800))
    except subprocess.TimeoutExpired as failure:
        doc['compile']=-900
        doc['errors']=[int(v) for v in re.findall(rb'\.swift:([1-9][0-9]{0,3}):[0-9]+: error:',failure.output or b'')[:12]]
        raise
    doc['compile']=proc.returncode
    doc['errors']=[int(v) for v in re.findall(rb'\.swift:([1-9][0-9]{0,3}):[0-9]+: error:',proc.stdout)[:12]]
    need(proc.returncode==0 and not doc['errors'])
    doc['stage']='plan'
    plan=_test_plan(tmp)
    doc['plan']=plan[1]
    doc['stage']='ready'
    return plan
def test_request(device,tmp,registered,fam):
    need(fam in FAMILIES and _test_plan(tmp)==registered and registered[0].is_file(),'plan drift')
    bundle=tmp/(fam+'.xcresult')
    need(not bundle.exists())
    return ['xcodebuild','test-without-building','-xctestrun',str(registered[0]),'-destination',
            'platform=iOS Simulator,id='+device,'-destination-timeout','180','-parallel-testing-enabled','NO',
            ONLY,'-resultBundlePath',str(bundle)]
# One owned boot. No second boot or XCTest retry. The first build runs on the caller thread.
from concurrent.futures import ThreadPoolExecutor
def boot_once(row,sim,device):
    ready=row['ready']
    started=time.monotonic_ns()
    try:
        sim('bootstatus',device,'-b',timeout=720)
        ready[0]=1
    except subprocess.TimeoutExpired:ready[0]=2
    except subprocess.CalledProcessError as ex:
        ready[0]=3
        ready[1]=int(ex.returncode)
    except Exception:ready[0]=4
    finally:ready[2]=(time.monotonic_ns()-started)//1000000
    return ready[0]==1

def boot_identity(row,sim,owned):
    ready=row['ready']
    started=time.monotonic_ns()
    try:
        check_created(sim,*owned,booted=True)
        ready[3]=1
    except subprocess.TimeoutExpired:ready[3]=2
    except subprocess.CalledProcessError:ready[3]=3
    except Exception:ready[3]=4
    finally:ready[4]=(time.monotonic_ns()-started)//1000000
    return ready[3]==1

def compile_owned(doc,root,tmp,device,end):
    need(tmp.resolve(strict=True)==tmp and root.resolve(strict=True)==tmp/'project','private build directory')
    folder=tmp/'DerivedData'
    need(not folder.exists() and not folder.is_symlink() and not any(tmp.rglob('*.xctestrun')),'stale plan')
    plan=build(doc,root,tmp,device,end)
    return plan,checked_file(tmp,plan)

def checked_file(tmp,registered):
    path=registered[0]
    folder=tmp/'DerivedData/Build/Products'
    need(tmp.resolve(strict=True)==tmp and list(folder.glob('*.xctestrun'))==[path] and
         path.resolve(strict=True)==tmp/'DerivedData/Build/Products'/path.name and not path.is_symlink(),'foreign plan')
    first=path.stat()
    need(first.st_nlink==1 and first.st_dev==tmp.stat().st_dev and _test_plan(tmp)==registered,'changed plan')
    last=path.stat()
    def key(f):return f.st_dev,f.st_ino,f.st_size,f.st_mtime_ns,f.st_ctime_ns
    need(key(first)==key(last),'plan changed when checked')
    return key(last)

def plan_stamp(doc):
    need(doc['plan'] and doc['manifest'] and doc['input'])
    return digest(pack([doc[k] for k in ('sha','run','attempt','job','input','manifest','plan')]))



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

def bounded13(records):
    if type(records)is not list or len(records)>114:return False
    current=0
    previous=0
    moves=0
    for row in records:
        if type(row)is not list or len(row)!=3 or any(type(k)is not int for k in row):return False
        section,n,state=row
        if not (1<=section<=7 and current<=section and 0<=n<=12):return False
        if section!=current:
            current=section
            previous=moves=0
        if section==7:
            if n or not previous<state<=6:return False
        elif state in (1,2,3,4):
            if n or previous>=state or previous==2:return False
        elif state in (11,12):
            if n<=moves or previous in (2,4,5,6,7,8,9,10,13,14):return False
        elif state in (5,6,7,8,9,10,13,14):
            if n<moves or previous in (2,4,5,6,9,10,14):return False
            if state==10 and n!=12:return False
            if previous in (7,8,13) and (n!=moves or state not in (8,13,14) or state<=previous):return False
        else:return False
        moves,previous=n,state
    return True

def monitor13(row,index,line):
    if index!=0 or len(row['events'])!=1 or row['events'][0][1]!='started':return False
    pattern=r'NAV-MR13 ([1-7]) (0|[1-9]|1[0-2]) ([1-9]|1[0-4])'
    event=re.fullmatch(pattern,line)
    if event:
        add=list(map(int,event.groups()))
        if bounded13(row['rapid']+[add]):
            row['rapid'].append(add)
            return True
    row['rapidDropped']=True
    return False

def note(row,i,n,line):
    if line.startswith("NAV-MR13"):return monitor13(row,i,line)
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
        r=None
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

OLD_SITES=(9551, 9581, 9552, 9582, 9630, 9640, 9661, 9681, 9981, 10001, 9662, 9682, 9982, 10002, 9663, 9683, 9701, 9703, 9711, 9721, 9731, 9741, 9743, 9751, 9702, 9704, 9712, 9722, 9732, 9742, 9744, 9752, 9983, 10003, 9664, 9684, 9830, 9984, 10004, 9665, 9685, 9890, 9910, 9930, 9950, 9985, 10005, 9666, 9686, 9986, 10006, 17920, 17940, 17970, 18020, 18050, 18150, 18190, 18210, 18290, 18300, 21210, 21241, 21242, 21243, 21244, 18301, 18360)

def passed22(events):
    if not valid(events):return False
    expected=list(OLD_SITES)
    for base in (22000,24100,24400):
        stream=[n-base for n in events if base<=n<=base+129]
        if not stream or len(stream)>13 or stream[-1]%10!=9:return False
        if [n//10 for n in stream]!=list(range(len(stream))):return False
        if any(n%10 not in (1,2,3,4,5,6) for n in stream[:-1]):return False
        expected.extend(base+n for n in stream)
    expected.extend([23000,23099,24000,24001,24300,*range(24600,24610)])
    return len(events)==len(expected) and set(events)==set(expected)

def proof(r,i,family):
    need(passed22(r['diag']),'complete 22 route')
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
    else:raise ValueError('unexpected method')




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



def new(family):
    return dict(family=family,method=NAME,stage='pending',status='incomplete',model='',runtime='',clean=False,
                ready=[0,0,0,0,0],plan='',planKey='',milliseconds=0,elapsed=[0,0,0,0,0,0],
                invalid=False,exit=-1,events=[],trace=[],issues=[],cwg=[],diag=[],rapid=[],rapidDropped=False,
                stdout='',native='',summary=[])
def scan(raw,row):
    row['stdout']=digest(raw.encode('utf-8'))
    for n,s in enumerate(raw.splitlines(),1):
        note(row,0,n,s.strip())
def elapsed(row,i,start):
    row['elapsed'][i]=max(0,(time.monotonic_ns()-start)//1000000)
def validate_complete(row):
    need(not row['invalid'] and [v for _,v in row['events']]==['started',row['status']])
    line1,line2=(v[0] for v in row['events'])
    need(0<line1<line2 and row['status'] in ('passed','failed'))
    if row['status']=='passed':
        need(row['summary']==[0,1,0,0,1] and row['exit']==0)
        proof(dict(row,code=row['exit'],counts=row['summary'][1:],xcvalid=True),0,row['family'])
    else:
        need(row['summary']==[65,0,1,0,1] and row['exit']==65)
def checknative(row,raw,summary,details,device):
    for f in summary.get('testFailures') or []:
        if isinstance(f,dict):observe_issue(row,str(f.get('failureText','')))
    runtime=row['runtime']
    counts=[summary[k] for k in ('passedTests','failedTests','skippedTests','totalTestCount')]
    need(row['exit'] in (0,65) and all(type(v)is int for v in counts))
    if not row['exit']:
        need(verify_reader(summary,details,device,runtime,1)[0]==[NAME])
    else:
        need(counts==[0,1,0,1])
        failed_tree(summary,details,(device,None,None,runtime),0)
    state='failed' if row['exit'] else 'passed'
    observed=dict(row,native=digest(pack([summary,details])),summary=[row['exit'],*counts],status=state)
    validate_complete(observed)
    row.update(observed)
def lane(doc,row,root,tmp,registered,identity,stop,first_file):
    family=row['family']
    device=identity[0]
    read,sim=readers(root,stop)
    need(row['ready'][0]==row['ready'][3]==1 and row['planKey']==plan_stamp(doc))
    cmd=test_request(device,tmp,registered,family)
    need([v for v in cmd if v.startswith(('-only-testing','-skip-testing'))]==[ONLY])
    need(checked_file(tmp,registered)==first_file,'changed plan before XCTest')
    row['stage']='test'
    start=time.monotonic_ns()
    try:
        trial=subprocess.run(cmd,stdin=subprocess.DEVNULL,cwd=root,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,
                             timeout=limit(stop-110,2400))
    except subprocess.TimeoutExpired as ex:
        row['stage']='timeout'
        scan((ex.output or b'').decode('utf-8','replace'),row)
        return
    finally:elapsed(row,1,start)
    row['stage']='observe'
    row['exit']=trial.returncode
    raw=trial.stdout.decode('utf-8','replace')
    scan(raw,row)
    def result(name,n):
        row['stage']=name
        start=time.monotonic_ns()
        try:return json.loads(read('xcrun','xcresulttool','get','test-results',name,'--path',cmd[-1],timeout=45))
        finally:elapsed(row,n,start)
    summary=result('summary',2)
    details=result('tests',3)
    row['stage']='verify'
    need(checked_file(tmp,registered)==first_file,'changed plan after XCTest')
    checknative(row,raw,summary,details,device)
    row['stage']='done'


def pair(doc,root,tmp,start):
    stop=start+9300
    which,first_inventory=setup(doc,root,stop-260)
    need(doc['runtime']==RUNTIME,'target iOS runtime')
    registered=None
    for idx,row in enumerate(doc['lanes']):
        family=row['family']
        title,kind,runtime=which[family]
        row.update(model=title,runtime=runtime,stage='create')
        began=time.monotonic()
        read,sim=readers(root,stop-(210 if not idx else 0))
        tag='Nav10-'+str(uuid.uuid4())
        owned=None
        try:
            born=time.monotonic_ns()
            before=available_devices(sim) if idx else first_inventory
            device=str(uuid.UUID(sim('create',tag,kind,runtime))).upper()
            need(all(x['udid'].upper()!=device for a in before['devices'].values() for x in a))
            owned=(device,tag,kind,runtime)
            check_created(sim,*owned)
            elapsed(row,0,born)
            end=min(began+(5310 if not idx else 3210),stop-(3600 if not idx else 370))
            row['stage']='boot'
            _,boot_sim=readers(root,end-48)
            if not idx:
                clock=time.monotonic_ns()
                try:registered,first_file=compile_owned(doc,root,tmp,device,end-1800)
                finally:elapsed(row,4,clock)
            ready=boot_once(row,boot_sim,device)
            row.update(plan=registered[1],planKey=plan_stamp(doc))
            if not ready or not boot_identity(row,boot_sim,owned):continue
            lane(doc,row,root,tmp,registered,owned,end,first_file)
        except Exception:
            if registered is None:raise
            row['status']='incomplete'
        finally:
            if owned is not None:
                clock=time.monotonic_ns()
                _,clean=readers(root,min(stop,time.monotonic()+350))
                try:
                    check_created(clean,*owned)
                    try:
                        if row['ready'][0]:clean('shutdown',device,timeout=55)
                    finally:
                        check_created(clean,*owned)
                        clean('delete',device,timeout=55)
                    row['clean']=True
                except Exception:
                    # An unscored timeout must not prevent the other family's run.
                    # Never credit dirty lanes or weaken either identity check.
                    if registered is None or row['status']!='incomplete' or row['native'] or row['summary']:raise
                    print('Incomplete simulator cleanup',idx,flush=True)
                finally:
                    elapsed(row,5,clock)
            row['milliseconds']=max(0,int((time.monotonic()-began)*1000))
    need(registered and checked_file(tmp,registered)==first_file)
    doc['stage']='done'
    doc['status']='passed' if all(r['status']=='passed' for r in doc['lanes']) else 'failed'
def save(doc,folder):
    payload=pack(dict(receipt=doc,digest=digest(pack(doc))))
    need(len(payload)<62000)
    dest=folder/'nav10-arm.json'
    with dest.open('xb') as f:f.write(payload+b'\n')
    print('ARMRECEIPT '+payload.decode(),flush=True)
def main():
    start=time.monotonic()
    need(sys.platform=='darwin' and sys.flags.isolated and sys.dont_write_bytecode and len(sys.argv)==1)
    repo=Path(__file__).resolve().parent
    need(Path(os.environ['GITHUB_WORKSPACE']).resolve(strict=True)==repo)
    output=Path(os.environ['RUNNER_TEMP']).resolve(strict=True)
    need(not output.is_relative_to(repo))
    run,commit=scope(os.environ,json.loads(Path(os.environ['GITHUB_EVENT_PATH']).read_bytes()))
    need(readers(repo,start+20)[0]('/usr/bin/git','rev-parse','HEAD')==commit)
    tree=inventory(repo)
    doc=dict(identity(run,commit,tree),status='incomplete',stage='xcode',runtime='',xcode='',sdk='',
             metal=[],compile=-1,plan='',errors=[],lanes=[new(f) for f in FAMILIES])
    try:
        with tempfile.TemporaryDirectory(prefix='nav10-arm-',dir=output) as temp:
            tmp=Path(temp).resolve()
            root=tmp/'project'
            for p in (repo/'neutral').rglob('*'):
                if not p.is_file():continue
                dst=root/p.relative_to(repo/'neutral')
                dst.parent.mkdir(parents=True,exist_ok=True)
                with dst.open('xb') as f:f.write(p.read_bytes())
            pair(doc,root,tmp,start)
    except Exception:
        doc['status']='incomplete'
    need(inventory(repo)==tree)
    save(doc,output)
    return 0 if doc['status']=='passed' else 1
if __name__=='__main__':
    try:rc=main()
    except Exception:rc=2
    raise SystemExit(rc)

