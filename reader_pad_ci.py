"""Manually approved neutral iPad pair. One project, model and receipt per method."""
import hashlib, json, os, plistlib, re, signal, subprocess, sys, tempfile, time, uuid
from collections import Counter
from pathlib import Path

BASE=Path(__file__).resolve().parent
BRANCH='ci/circle-reader-pad-1310'
TREE='9c5bccf4f141481573c12b984ee00dd2343d19177de8b6333ca1340a09828d47'
METHODS=('testFocusedChoiceDoesNotOverrideTouch', 'testFocusedChoiceSurvivesHideAndExport')
LAST=(17, 35)
TARGET="FairiesUITests"
GROUPS=[[name] for name in METHODS]
TESTS=[METHODS[1]]
CLOCK=Path('/tmp/readerpad1310-clock')
RESULT=Path('/tmp/readerpad1310.json')
XCODE='Xcode 26.6\nBuild version 17F113'
DEVELOPER='/Applications/Xcode-26.6.app/Contents/Developer'
ROOT=BASE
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

def verify_result(summary,details,device,runtime):
    need(summary.get("result")=="Passed" and summary.get("totalTestCount")==len(TESTS) and
         summary.get("passedTests")==len(TESTS) and summary.get("failedTests")==0 and
         summary.get("skippedTests")==0 and summary.get("expectedFailures",0)==0 and
         not summary.get("testFailures"),"tests did not pass exactly once each")
    reports=summary["devicesAndConfigurations"]
    need(len(reports)==1 and reports[0]["passedTests"]==len(TESTS) and reports[0]["failedTests"]==0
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
    need(Counter(executed)==Counter(TESTS),"unexpected, duplicate or missing test")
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

def photos_setup(device,tag,device_type,runtime,scratch,sim):
    import plistlib
    need(tag.startswith("PhotoProbe-") and str(uuid.UUID(tag[11:]))==tag[11:] and
         runtime.startswith("com.apple.CoreSimulator.SimRuntime.iOS-26-"),
         "dedicated new iOS simulator required")
    args=invocation(device,scratch)
    need(args[:2]==["xcodebuild","test"] and "-sdk" in args and
         args[args.index("-sdk")+1]=="iphonesimulator","simulator SDK expected")
    args[1]="build-for-testing"
    args.extend(["-showBuildTimingSummary","COMPILER_INDEX_STORE_ENABLE=NO"])
    args=[argument for argument in args if not argument.startswith("-only-testing:")]
    args[args.index("-resultBundlePath")+1]=str(scratch/"Photo-build.xcresult")
    output=photo_command(subprocess.run,args,cwd=ROOT,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,
                          text=True,errors="replace",timeout=2400 if device_type.startswith(
                              "com.apple.CoreSimulator.SimDeviceType.iPad-") else 1500)
    if output.returncode:
        raise subprocess.CalledProcessError(output.returncode,"photo-stage-8")
    app=scratch/"DerivedData/Build/Products/Debug-iphonesimulator/Fairies.app"
    need(app.is_dir() and app.resolve().is_relative_to(scratch.resolve()) and
         (app/"Info.plist").resolve().parent==app.resolve(),"invalid simulator product")
    info=plistlib.loads((app/"Info.plist").read_bytes())
    bundle="local.fairies.reader"
    need(info["CFBundleIdentifier"]==bundle and info.get("CFBundleSupportedPlatforms")==["iPhoneSimulator"]
         and info.get("NSPhotoLibraryAddUsageDescription") and "NSPhotoLibraryUsageDescription" not in info,
         "only a local simulator application with add-only access is permitted")
    check_created(sim,device,tag,device_type,runtime,booted=True)
    sim("install",device,str(app),timeout=240)
    check_created(sim,device,tag,device_type,runtime,booted=True)
    sim("privacy",device,"grant","photos-add",bundle)
    check_created(sim,device,tag,device_type,runtime,booted=True)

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
                branch=BRANCH,family='iPad',provider='circleci',schema='readerpad1310.v1',tree=TREE,
                driver=digest(Path(__file__).read_bytes()),admitted=0)

def read_stage(base):
    inputs={}
    for f in base.rglob('*'):
        key=f.relative_to(base).as_posix()
        if key.split('/')[0]=='.git':continue
        need(f.resolve()==f and not f.is_symlink(),'redirect')
        if f.is_dir():continue
        need(f.is_file() and 0<f.stat().st_size<2_000_000,'file')
        if key not in ('reader_pad_ci.py','.circleci/config.yml'):inputs[key]=f.read_bytes()
    need(digest(pack({k:digest(b) for k,b in inputs.items()}))==TREE,'tree')
    meta=json.loads(inputs['pad.json'])
    need(meta['version']=='1.3.10' and meta['branch']==BRANCH and meta['targets']=={'iPad':list(METHODS)}
         and len(meta['product'])==114 and len(meta['routes'])==2,'registration')
    projects=[]
    for i,stage in enumerate(('reader','photo')):
        proj=projects[0].copy() if i else {}
        proj.update({k.split('/',1)[1]:v for k,v in inputs.items() if k.startswith(stage+'/')})
        route=meta['routes'][i]
        need(set(proj)==set(meta['product'])|{'Tests/FairiesUITests.swift'}
             and route['method']==METHODS[i] and route['family']=='iPad'
             and len(route['sequence'])==LAST[i] and {k:digest(b) for k,b in proj.items()}==route['files'],'isolated route')
        projects.append(proj)
    return projects

def empty(i):
    return dict(method=METHODS[i],state='not-run',phase='waiting',failedAt=None,error=0,
                model='',runtime='',events=[],trace=[],lines=[],diagnostic=[],invalid=False,
                counts=[],code=None,xcvalid=False,plan='',stdout='',clean=False,timing=[])

def note(row,i,n,line):
    """Never export a console line, image, simulator ID or Xcode path."""
    if line.startswith("Test Case '"):
        hit=re.fullmatch(r"Test Case '-\[FairiesUITests\.FairiesUITests (test[A-Za-z0-9_]+)\]' (started|passed|failed|skipped)(?: \([0-9.]+ seconds?\))?\.",line)
        if not hit or hit[1]!=METHODS[i] or len(row['events'])>=2:row['invalid']=True
        else:row['events'].append([n,hit[2]])
    elif line.startswith('RPD10 '):
        hit=re.fullmatch(r'RPD10 ([12]) ([1-9][0-9]?)',line)
        if (not hit or int(hit[1])!=i+1 or int(hit[2])!=len(row['trace'])+1 or
                len(row['trace'])>=LAST[i] or len(row['events'])!=1):row['invalid']=True
        elif hit:row['trace'].append([n,int(hit[2])])
    elif 'FairiesUITests.swift:' in line and 'error:' in line and len(row['lines'])<12:
        for value in re.findall(r'FairiesUITests\.swift:([0-9]{1,5})(?::|\b)',line)[:1]:
            row['lines'].append([n,int(value)])
    else:
        return False
    return True

def diagnostics(row,n,line):
    for code,key in enumerate(('error:','timed out','testing failed','did not respond','unable to boot',
                                'not hittable','phase=missing','phase=idle','phase=busy','phase=failed',
                                'phase=clean','assertion failed','failed to launch','compiler error'),1):
        if key in line.lower() and all(x[1]!=code for x in row['diagnostic']) and len(row['diagnostic'])<16:
            row['diagnostic'].append([n,code])
            return True
    return False

def proof(row,i):
    need(type(row['code']) is int and row['code']==0 and row['invalid'] is False and
         row['xcvalid'] is True and pack(row['counts'])==b'[1,0,0,1]' and not row['lines'],'native result')
    need(row['model'] in MODELS['iPad'] and re.fullmatch(
        r'com\.apple\.CoreSimulator\.SimRuntime\.iOS-26(?:-\d+)+',row['runtime']),'machine')
    need(row['method']==METHODS[i] and all(re.fullmatch('[0-9a-f]{64}',row[k]) for k in ('plan','stdout')),'binding')
    (a,first),(b,last)=row['events']
    need([first,last]==['started','passed'] and
         pack([item[1] for item in row['trace']])==pack(list(range(1,LAST[i]+1))),'order')
    positions=[a]+[x[0] for x in row['trace']]+[b]
    need(positions==sorted(set(positions)) and all(type(n)is int and 0<n<10**9 for n in positions),'trace interval')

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

def phase(name):
    row['phase']=name
    row['timing'].append([name,int(1000*(time.monotonic()-started))])
    write(doc)

def execute(argv,testing=False):
    h=hashlib.sha256()
    with subprocess.Popen(argv,cwd=ROOT,stdin=subprocess.DEVNULL,stdout=subprocess.PIPE,
                          stderr=subprocess.STDOUT) as proc:
        for n,line in enumerate(proc.stdout,1):
            h.update(line)
            text=line.decode('utf-8','replace').strip()
            changed=testing and note(row,index,n,text)
            if diagnostics(row,n,text) or changed:write(doc)
        rc=proc.wait()
    if testing:
        row.update(stdout=h.hexdigest(),code=rc)
        write(doc)
    return subprocess.CompletedProcess(argv,rc)

def photo_command(call,args,**kwargs):
    need(call is subprocess.run and args[:2]==['xcodebuild','build-for-testing']
         and kwargs['cwd']==ROOT,'photo build')
    phase('photo-build')
    output=execute(args)
    if not output.returncode:phase('photo-add')
    return output

def read_report(path,key):
    return json.loads(read(['xcrun','xcresulttool','get','test-results',key,'--path',str(path)],90))

def result(i,summary,details,device,runtime):
    if i==1:
        need(verify_result(summary,details,device,runtime)==[METHODS[1]],'photo result mismatch')
    executed,osversion=verify_reader(summary,details,device,runtime,i+1)
    need(executed==[METHODS[i]],'case ownership')

def run_one(proj,tmp):
    global ROOT
    ROOT=tmp/'project';scratch=tmp/'test';scratch.mkdir()
    for key,b in proj.items():
        dest=ROOT/key
        need(dest.resolve()==dest and dest.is_relative_to(ROOT),'project path')
        dest.parent.mkdir(parents=True,exist_ok=True)
        with dest.open('xb') as f:f.write(b)
    phase('discover')
    before=available_devices(sim)
    title,kind,runtime=select_hardware(before,'iPad')
    row.update(model=title,runtime=runtime)
    tag=('PhotoProbe-' if index else 'ReaderProbe-')+str(uuid.uuid4())
    phase('create')
    device=str(uuid.UUID(sim('create',tag,kind,runtime))).upper()
    need(not any(v['udid'].upper()==device for batch in before['devices'].values() for v in batch),'existing simulator')
    check_created(sim,device,tag,kind,runtime)
    try:
        if not index:
            phase('reader-build')
            args=invocation(device,scratch)
            args[1]='build-for-testing';args.remove('-only-testing:'+TARGET+'/'+TARGET)
            args[args.index('-resultBundlePath')+1]=str(scratch/'build.xcresult')
            args[args.index('-jobs')+1]='2'
            args.extend(['-showBuildTimingSummary','COMPILER_INDEX_STORE_ENABLE=NO'])
            need(execute(args).returncode==0,'reader compile')
        phase('boot')
        sim('bootstatus',device,'-b',timeout=600)
        check_created(sim,device,tag,kind,runtime,booted=True)
        if index:photos_setup(device,tag,kind,runtime,scratch,sim)
        phase('plan')
        registered=_test_plan(scratch);row['plan']=registered[1]
        args=ipad_test(device,scratch,index+1,registered)
        need([s for s in args if s.startswith('-only-testing:')]==['-only-testing:'+TARGET+'/'+TARGET+'/'+METHODS[index]],'selector')
        bundle=Path(args[args.index('-resultBundlePath')+1])
        check_created(sim,device,tag,kind,runtime,booted=True)
        phase('test')
        execute(args,True)
        phase('result')
        summary=read_report(bundle,'summary')
        numbers=[summary.get(k) for k in ('passedTests','failedTests','skippedTests','totalTestCount')]
        if all(type(n)is int and 0<=n<=100 for n in numbers):row['counts']=numbers
        write(doc)
        result(index,summary,read_report(bundle,'tests'),device,runtime)
        row['xcvalid']=True
        phase('evidence')
        proof(row,index)
    except BaseException:
        row['failedAt']=row['phase']
        raise
    finally:
        phase('cleanup')
        check_created(sim,device,tag,kind,runtime)
        try:sim('shutdown',device)
        finally:
            check_created(sim,device,tag,kind,runtime)
            sim('delete',device)
        row['clean']=True
    row['state']='passed'
    phase('complete')

def init(ctx):
    return dict(ctx,state='running',rows=[empty(0),empty(1)])

def worker(ctx,i):
    global doc,row,index,started
    started=time.monotonic()
    index=i
    doc=json.loads(RESULT.read_bytes())
    need({k:doc[k] for k in ctx}==ctx and i in (0,1) and doc['state']=='running','parent')
    row=doc['rows'][i]
    need(row==empty(i),'no retry')
    try:
        row['state']='running'
        phase('inventory')
        projects=read_stage(BASE)
        phase('xcode')
        need(read(['xcodebuild','-version'],45)==XCODE,'wrong toolchain')
        phase('metal')
        require_metal(component)
        with tempfile.TemporaryDirectory(prefix='rpd10-') as scratch:
            run_one(projects[i],Path(scratch).resolve())
        return 0
    except Exception as exc:
        row['state']='failed'
        row['error']=2 if isinstance(exc,subprocess.TimeoutExpired) else 3 if isinstance(exc,subprocess.CalledProcessError) else 1
        row['failedAt']=row['failedAt'] or row['phase']
        write(doc)
        return 1

def supervise(ctx):
    need(not RESULT.exists() and not RESULT.is_symlink() and CLOCK.is_file() and not CLOCK.is_symlink(),'fresh clock')
    start=float(CLOCK.read_text())
    need(0<=time.monotonic()-start<2350,'checkout budget')
    doc=init(ctx)
    write(doc)
    for i in range(2):
        remaining=min((1190 if not i else 2350),2350-(time.monotonic()-start))
        timed=remaining<5
        rc=-1
        if not timed:
            cmd=[sys.executable,'-I','-B',str(Path(__file__).resolve()),str(i)]
            with subprocess.Popen(cmd,start_new_session=True,stdin=subprocess.DEVNULL,
                                  stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL) as proc:
                try:rc=proc.wait(timeout=remaining)
                except subprocess.TimeoutExpired:
                    timed=True
                    try:os.killpg(proc.pid,signal.SIGKILL)
                    except ProcessLookupError:pass
                    proc.wait(timeout=5)
        doc=json.loads(RESULT.read_bytes())
        need({k:doc[k] for k in ctx}==ctx,'job identity changed')
        r=doc['rows'][i]
        if timed or rc!=0 or r['state']!='passed' or not r['clean']:
            r.update(state='timeout' if timed else 'failed',error=4 if timed else r['error'] or 5,
                     failedAt=r['failedAt'] or r['phase'])
        else:proof(r,i)
        print('RPD10 result',i+1,r['state'],r['failedAt'],len(r['trace']),r['counts'],flush=True)
        write(doc)
    doc['state']='passed' if all(r['state']=='passed' for r in doc['rows']) else 'failed'
    write(doc)
    return int(doc['state']!='passed')

def main():
    need(sys.platform=='darwin' and sys.flags.isolated and sys.dont_write_bytecode,'isolated macOS')
    ctx=gate(os.environ)
    need(Path(DEVELOPER).is_dir(),'xcode path')
    os.environ['DEVELOPER_DIR']=DEVELOPER
    if len(sys.argv)==1:return supervise(ctx)
    need(sys.argv[1:] in (['0'],['1']),'worker role')
    return worker(ctx,int(sys.argv[1]))
if __name__=='__main__':
    try:raise SystemExit(main())
    except Exception:raise SystemExit(2) from None
