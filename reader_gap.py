"""Manual iPad simulator checks. Numeric observations only. Never send logs, frames or app data."""
from __future__ import annotations
import hashlib,json,os,platform,plistlib,re,subprocess,sys,tempfile,time,uuid
from collections import Counter
from pathlib import Path
BRANCH='ci/cm-reader-gaps-1310'
METHODS=('testLandscapeOnPortraitLaunchAndRotation', 'testRouteReplayRestoresCatalogueAndOriginalLine', 'testNormalAndQuickSaveIsolation', 'testResumeAndRestartBothArchiveProgress', 'testTimingLevelsAndRestart')
SEGMENTS={'route': (1, 2), 'saves': (3, 4), 'levels': (5,), 'rotation': (1,), 'catalogue': (2,), 'quick': (3,), 'resume': (4,)}
STEPS=((698, 700, 701, 707, 709, 714, 720, 721, 742, 743, 709, 714, 720, 721, 742, 743, 709, 714, 720, 721, 742, 743, 709, 714, 720, 721, 742, 743, 709, 714, 720, 721, 742, 743, 745, 747, 749, 750, 751), (877, 879, 882, 885, 888, 893, 901, 904, 906, 907, 911, 913, 914, 915, 923, 926, 915, 923, 926, 928, 929, 931, 932, 933), (938, 940, 942, 946, 949, 951, 977, 982, 986, 987, 992, 998, 1011, 1014, 1027, 1031, 1034, 1036, 1039, 1041, 1044, 1048, 1052, 1055, 1059, 1061), (1066, 1068, 1071, 1075, 1078, 1081, 1084, 1089, 1095, 1102, 1109, 1113, 1128, 1131, 1143, 1149, 1151, 1157, 1160, 1165, 1168, 1171, 1177, 1180), (1315, 1402, 1403, 1404, 1405, 1406, 1407, 1404, 1405, 1406, 1407, 1409, 1412, 1413, 1414, 1415, 1416, 1417, 1419, 1420, 1421, 1422, 1423, 1424, 1425, 1426, 1427, 1428))
ENGINE='72893d20c4543dacda19ac406a6fce22c4c6ce27'
NEUTRAL='98ac034fb6a3ba4b52fcee40a2a97819ae2916460b436ec2070e69995b1c9ad7'
CONFIG='7c89c055ca4a419c615bb9eace9de2c374feb7fca6290339e5bea7b13234c3f7'
INPUTS='d1fcaa4daaf7de67b37d9280df6e1b3016d24aca7de4df0df2c8c569cd755046'
VERSION='1.3.10'
MODEL='iPad Pro 11-inch (M5)'
MODELS={'iPad':(MODEL,'iPad Pro 11-inch (M4)','iPad Pro 13-inch (M5)','iPad Pro 13-inch (M4)')}
RUNTIME='com.apple.CoreSimulator.SimRuntime.iOS-26-5'
XCODE='Xcode 26.6\nBuild version 17F113'
TARGET='FairiesUITests'
GROUPS=[[name] for name in METHODS]
ROOT=Path(__file__).resolve().parent
OUTPUT=Path('/tmp/reader-gap-1310.json')
BUILD=r'(?:[a-f0-9]{24,40}|[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12})'
FINGER=r'[a-f0-9]{64}'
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

def pack(o):return json.dumps(o,sort_keys=True,separators=(',',':'),allow_nan=False).encode()

def guard(e):
    mode=e['READER_SEGMENT']
    need(mode in SEGMENTS and e['CM_BRANCH']==BRANCH and e['CM_TRIGGER_SOURCE'].lower()=='api'
         and not e.get('CM_TAG') and not e.get('CM_PULL_REQUEST_NUMBER') and
         e.get('CM_PULL_REQUEST','').lower() in ('','false') and
         re.fullmatch(BUILD,e['CM_BUILD_ID']) and re.fullmatch('[a-f0-9]{40}',e['CM_COMMIT']),'manual scope')
    return mode

def context(mode,commit,build,config,script):
    return dict(schema=1,version=VERSION,number=15,branch=BRANCH,origin='codemagic',family='iPad',
                engine=ENGINE,neutral=NEUTRAL,inputs=INPUTS,config=config,script=script,segment=mode,
                selected=list(SEGMENTS[mode]),commit=commit,build=build,admitted=0)

def inventory(repo):
    raw={}
    for item in repo.iterdir():
        if item.name=='.git':continue
        for path in (item,*item.rglob('*')):
            need(not path.is_symlink() and path.resolve()==path,'linked checkout')
            if path.is_dir():continue
            k=path.relative_to(repo).as_posix()
            need(path.is_file() and re.fullmatch('[a-zA-Z0-9_./-]+',k)
                 and 0<path.stat().st_size<2_000_000 and len(raw)<118,'unexpected checkout')
            raw[k]=path.read_bytes()
    need(len(raw)==118,'wrong checkout size')
    runner=raw.pop('reader_gap.py');cfg=raw.pop('codemagic.yaml')
    token=digest(runner).encode()
    need(cfg.count(token)==1 and digest(cfg.replace(token,b'@@DRIVER@@'))==CONFIG,'configuration changed')
    need(digest(pack({k:digest(v) for k,v in raw.items()}))==INPUTS,'engine inputs')
    meta=json.loads(raw.pop('reader.json'))
    proj={k[8:]:v for k,v in raw.items() if k.startswith('neutral/')}
    need(meta['files']=={k:digest(v) for k,v in proj.items()} and len(proj)==115 and
         meta['engine']==ENGINE and meta['neutral']==NEUTRAL and meta['version']==VERSION and
         meta['methods']==list(METHODS) and pack(meta['segments'])==pack(SEGMENTS)
         and pack(meta['steps'])==pack(STEPS) and meta['family']=='iPad','unexpected plan')
    return proj,digest(cfg),digest(runner)

def integer(n,lo=0,hi=10**9):return type(n)is int and lo<=n<=hi

def row(n):
    return dict(id=n,events=[],markers=[],axes=[],levels=[],errors=[],issues=[],launch=[],invalid=False,
                code=-1,counts=[],xc=0,log='',durationMS=0)

def observe(record,b):
    n=record['id'];method=METHODS[n-1]
    record['log']=digest(b)
    for pos,raw in enumerate(b.decode('utf-8','replace').splitlines(),1):
        line=raw.strip()
        if line.startswith("Test Case '"):
            hit=re.fullmatch(r"Test Case '-\[FairiesUITests\.FairiesUITests (test[A-Za-z0-9_]+)\]' (started|passed|failed|skipped)(?: \([0-9.]+ seconds?\))?\.",line)
            if not hit or hit[1]!=method or len(record['events'])>=2:record['invalid']=True
            else:record['events'].append([pos,('started','passed','failed','skipped').index(hit[2])])
        elif line.startswith('RG10M'):
            hit=re.fullmatch(r'RG10M ([1-5]) ([1-9][0-9]{2,3})',line)
            idx=len(record['markers'])
            if (not hit or int(hit[1])!=n or idx>=len(STEPS[n-1]) or int(hit[2])!=STEPS[n-1][idx]
                or len(record['events'])!=1):record['invalid']=True
            else:record['markers'].append([pos,int(hit[2])])
        elif line.startswith('READER_AXIS_V2 '):
            parts=line.split()
            if (n!=1 or len(parts)!=13 or parts[1]!=method+'()' or
                not all(re.fullmatch('-?[0-9]{1,8}',x) for x in parts[2:]) or len(record['axes'])>=30):
                record['invalid']=True
            else:record['axes'].append([pos,*map(int,parts[2:])])
        elif line.startswith('AX_STEP_V1 ') and ' preset ' in line:
            hit=re.fullmatch(r'AX_STEP_V1 '+re.escape(method)+r'\(\) preset samples=(\d+) drags=(\d+) waits=(\d+) elapsed_us=(\d+)',line)
            if n!=5 or not hit or len(record['levels'])>=16:record['invalid']=True
            else:record['levels'].append([pos,*map(int,hit.groups())])
        elif line.startswith('Reader phase ') and len(record['launch'])<80:
            hit=re.search(r' (launch|foreground|window query|geometry stable|frame|ready|target) ([0-9]+)s$',line)
            if hit:record['launch'].append([pos,('launch','foreground','window query','geometry stable','frame','ready','target').index(hit[1]),int(hit[2])])
        if 'error:' in line and len(record['errors'])<20:
            hit=re.search(r'FairiesUITests\.swift:([0-9]+)',line)
            record['errors'].append([pos,int(hit[1]) if hit else 0])
        for k,tag in enumerate(('timed out','not hittable','launch failed','testing failed','unable to boot','did not respond','lost connection','failed to launch','compiler error','assertion failed'),1):
            if tag in line.lower() and not any(x[1]==k for x in record['issues']):record['issues'].append([pos,k])

def prove(r,n):
    need(set(r)==set(row(n)) and type(r['id']) is int and r['id']==n and not r['errors'] and
         r['invalid'] is False and type(r['code']) is int and r['code']==0 and
         type(r['xc']) is int and r['xc']==1 and pack(r['counts'])==b'[1,0,0,1]' and
         re.fullmatch(FINGER,r['log']) and integer(r['durationMS'],1),'result identity')
    a,b=r['events']
    need(pack([a[1],b[1]])==b'[0,1]' and all(len(x)==2 for x in [a,b,*r['markers']]) and
         pack([x[1] for x in r['markers']])==pack(STEPS[n-1]),'result sequence')
    spots=[a[0],*[x[0] for x in r['markers']],b[0]]
    need(all(integer(k,1) for k in spots) and spots==sorted(set(spots)),'marker interval')
    for key,width,bound in [('levels',5,15),('axes',12,27),('issues',2,10),('launch',3,80)]:
        entries=r[key]
        need(type(entries)is list and len(entries)<=bound and
             all(type(item)is list and len(item)==width and all(integer(z,-1) for z in item) for item in entries)
             and [x[0] for x in entries]==sorted(set(x[0] for x in entries)),'numeric diagnostics')
    need(len(r['levels'])==(15 if n==5 else 0) and len(r['axes'])==(27 if n==1 else 0),'missing detail')
    need(all(a[0]<x[0]<b[0] for x in r['axes']+r['levels']),'detail interval')
    if n==1:
        expected=[(0,k) for k in (0,1)]+[(edge,k) for edge in range(1,6) for k in (0,1,3,4,5)]
        need([(x[1],x[2]) for x in r['axes']]==expected,'rotation sequence')
        for x in r['axes']:
            need(x[3]==(1,1,3,2,4,1)[x[1]] and (x[2]==0 or x[3]==x[4]),'wrong orientation')
    if n==5:need(all(min(x[1:])>=0 and x[2]<=12 for x in r['levels']),'timing steps')

def accept(doc,identity):
    need(pack({k:doc[k] for k in identity})==pack(identity) and set(doc)==set(identity)|{
         'state','model','runtime','rows','plan','clean','timeline','platform','buildCode','buildLines'},'receipt fields')
    need(doc['state']==1 and type(doc['state'])is int and doc['clean'] is True and
         doc['model'] in MODELS['iPad'] and doc['runtime']==RUNTIME and
         doc['platform']==[2660,2650] and re.fullmatch(FINGER,doc['plan']) and
         type(doc['buildCode'])is int and doc['buildCode']==0 and doc['buildLines']==[],'compiler phase')
    expected=[0,1,2,3,4,5,6,7]+[10+n for n in identity['selected']]+[20,21]
    times=doc['timeline']
    need(pack([x[0] for x in times])==pack(expected) and all(len(x)==2 and integer(x[1]) for x in times) and
         [x[1] for x in times]==sorted(x[1] for x in times),'stage order')
    need(len(doc['rows'])==len(identity['selected']),'row count')
    for n,r in zip(identity['selected'],doc['rows']):prove(r,n)

def report(doc,final=False):
    data=pack(dict(receipt=doc,digest=digest(pack(doc))))
    need(len(data)<65536,'oversized summary')
    tmp=OUTPUT.with_name(OUTPUT.name+'.'+str(os.getpid()))
    with tmp.open('xb') as f:f.write(data+b'\n')
    tmp.replace(OUTPUT)
    if final:print('RG10REPORT '+data.decode(),flush=True)

def phase(doc,n):
    mark=[n,int((time.monotonic()-start)*1000)]
    doc['timeline'].append(mark)
    print('RG10STEP',*mark,flush=True)
    report(doc)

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

def run(doc,project):
    need(platform.system()=='Darwin' and platform.machine()=='arm64','host')
    phase(doc,1)
    need(read('xcodebuild','-version')==XCODE,'xcode')
    need(read('xcrun','--sdk','iphonesimulator','--show-sdk-version')== '26.5','sdk')
    doc['platform']=[2660,2650]
    phase(doc,2)
    require_metal(component)
    phase(doc,3)
    before=available_devices(sim)
    model,kind,runtime=select_hardware(dict(devices={RUNTIME:before['devices'][RUNTIME]}),'iPad')
    doc.update(model=model,runtime=runtime)
    tag='ReaderNeutral-'+str(uuid.uuid4())
    device=str(uuid.UUID(sim('create',tag,kind,runtime))).upper()
    need(not any(x['udid'].upper()==device for group in before['devices'].values() for x in group),'existing simulator')
    check_created(sim,device,tag,kind,runtime)
    try:
        phase(doc,4)
        build=invocation(device,scratch)
        build[1]='build-for-testing'
        build.remove('-only-testing:'+TARGET+'/'+TARGET)
        build[build.index('-resultBundlePath')+1]=str(scratch/'build.xcresult')
        build[build.index('-jobs')+1]='2'
        build+=['-showBuildTimingSummary','COMPILER_INDEX_STORE_ENABLE=NO']
        cmd=subprocess.run(build,cwd=project,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,timeout=budget(550,120))
        doc['buildCode']=cmd.returncode
        if cmd.returncode:
            doc['buildLines']=[int(v) for v in re.findall(rb'\.swift:([0-9]{1,5}):[0-9]+: error:',cmd.stdout)[:12]]
            raise ValueError('compiler')
        phase(doc,5)
        registered=_test_plan(scratch)
        doc['plan']=registered[1]
        sim('bootstatus',device,'-b',timeout=360)
        phase(doc,6)
        check_created(sim,device,tag,kind,runtime,booted=True)
        phase(doc,7)
        for index,n in enumerate(doc['selected']):
            item=doc['rows'][index]
            phase(doc,10+n)
            check_created(sim,device,tag,kind,runtime,booted=True)
            args=ipad_test(device,scratch,n,registered)
            selectors=[s for s in args if s.startswith('-only-testing:')]
            need(selectors==['-only-testing:'+TARGET+'/'+TARGET+'/'+METHODS[n-1]],'method')
            bundle=args[args.index('-resultBundlePath')+1]
            left=budget(1100,100)
            if not index and len(doc['selected'])==2:left=min(left*0.55,690)
            began=time.monotonic()
            try:
                trial=subprocess.run(args,cwd=project,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,timeout=left)
            except subprocess.TimeoutExpired as ex:
                observe(item,ex.stdout or b'')
                raise
            finally:
                item['durationMS']=int((time.monotonic()-began)*1000)
            observe(item,trial.stdout)
            item['code']=trial.returncode
            report(doc)
            if not trial.returncode:
                def results(part):
                    return json.loads(read('xcrun','xcresulttool','get','test-results',part,'--path',bundle))
                summary=results('summary')
                item['counts']=[summary.get(k,-1) for k in ('passedTests','failedTests','skippedTests','totalTestCount')]
                verify_reader(summary,results('tests'),device,runtime,n)
                item['xc']=1
            print('RG10METHOD',n,item['durationMS'],item['code'],len(item['markers']),flush=True)
            report(doc)
    finally:
        phase(doc,20)
        for action in ('shutdown','delete'):
            check_created(sim,device,tag,kind,runtime)
            sim(action,device,timeout=60)
        doc['clean']=True
    need(_test_plan(scratch)==registered,'plan changed')
    phase(doc,21)

def main():
    global start,end,scratch
    start=time.monotonic()
    end=start+1610
    e=os.environ
    mode=guard(e)
    need(Path(e['CM_BUILD_DIR']).resolve(strict=True)==ROOT and not OUTPUT.exists() and not OUTPUT.is_symlink(),'fresh checkout')
    proj,cfg,driver=inventory(ROOT)
    identity=context(mode,e['CM_COMMIT'],e['CM_BUILD_ID'],cfg,driver)
    doc=dict(identity,state=0,model='',runtime='',rows=[row(n) for n in SEGMENTS[mode]],plan='',
             clean=False,timeline=[],platform=[],buildCode=-1,buildLines=[])
    phase(doc,0)
    try:
        with tempfile.TemporaryDirectory(prefix='reader-gap-') as tmp:
            scratch=Path(tmp).resolve()
            project=scratch/'Project'
            need(read('/usr/bin/git','-C',str(ROOT),'rev-parse','HEAD')==identity['commit'],'wrong commit')
            for k,v in proj.items():
                path=project/k
                need(path.resolve()==path and path.is_relative_to(project),'project path')
                path.parent.mkdir(parents=True,exist_ok=True)
                with path.open('xb') as f:f.write(v)
            run(doc,project)
            need(inventory(ROOT)==(proj,cfg,driver),'changed checkout')
            doc['state']=1
            accept(doc,identity)
    except subprocess.TimeoutExpired:doc['state']=3
    except Exception:doc['state']=2
    report(doc,True)
    return 0 if doc['state']==1 else 1

if __name__=='__main__':
    try:rc=main()
    except Exception:
        print('RG10STEP 99 0',flush=True)
        rc=2
    raise SystemExit(rc)

