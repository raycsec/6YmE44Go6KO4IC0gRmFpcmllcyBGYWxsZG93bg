"""Single checkout, one iPad build, six isolated selectors. No application or XCTest logs leave the worker."""
from __future__ import annotations
import hashlib,json,os,platform,plistlib,re,signal,subprocess,sys,tempfile,time,uuid
from collections import Counter
from pathlib import Path
BRANCH='ci/engine-padread-1312'
FLOW='.github/workflows/padread-1312.yml'
FLOW_TITLE='Tablet reading ARM 1.3.12'
METHODS=('testParentMenuAndDirectButtons', 'testTapSwipesAndAutomaticStopsAtChoice', 'testReplayHistoryAndAutomaticRequestMissingClips', 'testDialogueLayoutHideRestoreAndReset', 'testTimingLevelsAndRestart', 'testSettingsOptionsPersistAndFeedPreview')
ENGINE='7be1ba7ecb464de2cae4dca19eb134c6b5e8f7e0'
NEUTRAL='0f9020447b2e6e7f13deb521ce80e0ced3fff8eff124cdeaad907d1ac61e8a9a'
VERSION='1.3.12'
CONFIG='13aaa411069bb3795eb955dc936bf0c61e3656cbe3413c04fc897c97ff4b39db'
INPUTS='814dc7490aa50a449e573298571081161b3a29356701dfbbe969e609a8096465'
STEPS=[[594, 596, 597, 598, 599, 600, 601, 602, 603, 604, 605, 606, 610, 615, 617, 639, 641, 642, 610, 615, 617, 639, 641, 642, 610, 615, 617, 639, 641, 642, 610, 615, 617, 639, 641, 642, 610, 615, 617, 639, 641, 642, 610, 615, 617, 639, 641, 642, 644, 645, 646, 647, 648, 649, 650, 651, 652, 653, 654, 655, 657, 659, 662, 663, 664, 671, 675, 676, 677, 679, 682, 683, 684, 685, 686, 687, 690, 691, 692, 693], [756, 758, 761, 762, 763, 764, 765, 766, 771, 772, 773, 774, 775, 776, 778, 779, 780, 781, 782, 783, 784, 785, 786, 787, 791, 796, 797, 798, 791, 796, 797, 798, 800, 813, 814, 815, 816, 817, 818, 819, 820, 821, 822, 823, 824, 825, 826, 827, 828, 829, 830, 831], [1185, 1203, 1204, 1205, 1206, 1207, 1208, 1209, 1210, 1211, 1212, 1213, 1214, 1215, 1216, 1217, 1218, 1219, 1220, 1221, 1222, 1223, 1224, 1225, 1226, 1227], [1232, 1243, 1244, 1245, 1246, 1247, 1248, 1249, 1250, 1251, 1252, 1253, 1254, 1255, 1256, 1257, 1258, 1259, 1260, 1261, 1262, 1265, 1266, 1267, 1268, 1270, 1271, 1272, 1273, 1274, 1275, 1276, 1277, 1278, 1279, 1280, 1281, 1282, 1283, 1284, 1285, 1286, 1287, 1288, 1289, 1290, 1291, 1292, 1293, 1294, 1295, 1296, 1297, 1298, 1299, 1301, 1302, 1305, 1306, 1307, 1308, 1309, 1310], [1315, 1402, 1403, 1404, 1405, 1406, 1407, 1404, 1405, 1406, 1407, 1409, 1412, 1413, 1414, 1415, 1416, 1417, 1419, 1420, 1421, 1422, 1423, 1424, 1425, 1426, 1427, 1428], [1433, 1487, 1488, 1489, 1490, 1491, 1492, 1493, 1494, 1495, 1496, 1497, 1498, 1499, 1500, 1501, 1502, 1503, 1504, 1505, 1506, 1507, 1508, 1509, 1510, 1511, 1512, 1513, 1514, 1515, 1516, 1517, 1518, 1519, 1520, 1521, 1522, 1523, 1524, 1525, 1526, 1527, 1528, 1529, 1530, 1531, 1532]]
ORDINALS=(1, 3, 8, 9, 10, 11)
MODELS={'iPad': ('iPad Pro 11-inch (M5)', 'iPad Pro 11-inch (M4)', 'iPad Pro 13-inch (M5)', 'iPad Pro 13-inch (M4)')}
TARGET='FairiesUITests'
GROUPS=[[method] for method in METHODS]
ROOT=Path(__file__).resolve().parent
FINGER=r'[a-f0-9]{64}'
GLOBAL_BUDGET=8280
CAP=(1450,1000,840,1200,1520,1220)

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
        pass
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
            pass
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
             "unable to find utility 'metal'","metal toolchain is not installed")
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
    branch='refs/heads/'+BRANCH
    need(e['GITHUB_EVENT_NAME']=='push' and e['GITHUB_REF']==branch and
         e['GITHUB_REF_TYPE']=='branch' and e['GITHUB_ACTIONS']=='true' and e['GITHUB_RUN_ATTEMPT']=='1' and
         e['GITHUB_JOB']=='padread' and e['RUNNER_ARCH']=='ARM64' and e['RUNNER_OS']=='macOS' and
         e['GITHUB_WORKFLOW']==FLOW_TITLE and e['GITHUB_WORKFLOW_REF']==e['GITHUB_REPOSITORY']+'/'+FLOW+'@'+branch and
         e['GITHUB_WORKFLOW_SHA']==e['GITHUB_SHA'] and re.fullmatch('[0-9a-f]{40}',e['GITHUB_SHA']) and
         re.fullmatch('[1-9][0-9]{4,19}',e['GITHUB_RUN_ID']) and e['PR_EVENT_CREATED']=='true' and
         e['PR_GROUP']=='all' and Path(e['GITHUB_WORKSPACE']).resolve(strict=True)==ROOT,'scope')
    event=json.loads(Path(e['GITHUB_EVENT_PATH']).read_bytes())
    need(event['created'] is True and event['before']=='0'*40 and event['after']==e['GITHUB_SHA'] and
         event['ref']==branch and event['deleted'] is False and event['forced'] is False and
         event['repository']['full_name']==e['GITHUB_REPOSITORY'],'not a first creation')
    return e['PR_GROUP']
def report(doc,final=False):
    data=pack(dict(receipt=doc,digest=digest(pack(doc))))+b'\n'
    need(len(data)<65536,'oversize')
    tmp=OUTPUT.with_name(OUTPUT.name+'.'+str(os.getpid()))
    with tmp.open('xb') as f:f.write(data)
    tmp.replace(OUTPUT)
    if final:print('ARMRECEIPT '+data.decode('ascii').strip(),flush=True)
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
    runner=raw.pop('padread.py');cfg=raw.pop(FLOW)
    token=digest(runner).encode()
    need(cfg.count(token)==1 and digest(cfg.replace(token,b'@@DRIVER@@'))==CONFIG,'configuration changed')
    need(digest(pack({k:digest(v) for k,v in raw.items()}))==INPUTS,'engine inputs')
    meta=json.loads(raw.pop('padread.json'))
    proj={k[8:]:v for k,v in raw.items() if k.startswith('neutral/')}
    need(meta['files']=={k:digest(v) for k,v in proj.items()} and len(proj)==115 and
         meta['engine']==ENGINE and meta['neutral']==NEUTRAL and meta['version']==VERSION and
         meta['methods']==list(METHODS) and pack(meta['ordinals'])==pack(ORDINALS) and meta['build']==17 and meta['branch']==BRANCH
         and pack(meta['steps'])==pack(STEPS) and meta['family']=='iPad','unexpected plan')
    return proj,digest(cfg),digest(runner)

def integer(n,lo=0,hi=10**9):return type(n)is int and lo<=n<=hi

def row(n):
    return dict(id=n,events=[],markers=[],levels=[],touch=[],rows=[],errors=[],issues=[],launch=[],invalid=False,
                code=-1,counts=[],xc=0,log='',durationMS=0,reason=0)

def observe(record,b):
    n=record['id'];method=METHODS[n-1]
    record['log']=digest(b)
    for pos,raw in enumerate(b.decode('utf-8','replace').splitlines(),1):
        line=raw.strip()
        if line.startswith("Test Case '"):
            hit=re.fullmatch(r"Test Case '-\[FairiesUITests\.FairiesUITests (test[A-Za-z0-9_]+)\]' (started|passed|failed|skipped)(?: \([0-9.]+ seconds?\))?\.",line)
            if not hit or hit[1]!=method or len(record['events'])>=2:record['invalid']=True
            else:record['events'].append([pos,('started','passed','failed','skipped').index(hit[2])])
        elif line.startswith(('P5M','RG10M','PR12M')):
            hit=re.fullmatch(r'PR12M ([1-9][0-9]?) ([1-9][0-9]{2,3})',line)
            idx=len(record['markers'])
            if (not hit or int(hit[1])!=ORDINALS[n-1] or idx>=len(STEPS[n-1]) or int(hit[2])!=STEPS[n-1][idx]
                or len(record['events'])!=1):record['invalid']=True
            else:record['markers'].append([pos,int(hit[2])])
        elif n==1 and line.startswith('AX_TOUCH_V1 menu-library chapter-search ') and not record['touch']:
            hit=re.fullmatch(r'AX_TOUCH_V1 menu-library chapter-search (observed|stale|timeout) tap_ms=([0-9]{1,6})\.([0-9]{3}) wait_ms=([0-9]{1,6})\.([0-9]{3}) total_ms=([0-9]{1,6})\.([0-9]{3})',line)
            if hit:
                record['touch'].append([pos,('observed','stale','timeout').index(hit[1])+1,
                    *[int(hit[k])*1000+int(hit[k+1]) for k in (2,4,6)]])
        elif n==6 and line.startswith('AX_STEP_V1 ') and len(record['rows'])<24:
            hit=re.fullmatch(r'AX_STEP_V1 '+re.escape(method)+r'\(\) row samples=(\d+) drags=(\d+) waits=(\d+) elapsed_us=(\d+)',line)
            if hit:record['rows'].append([pos,*map(int,hit.groups())])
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

def numeric(r,n):
    need(type(r)is dict and set(r)==set(row(n)) and integer(r['id'],1,6) and r['id']==n
         and type(r['invalid'])is bool and integer(r['code'],-99,255) and integer(r['xc'],0,2)
         and integer(r['durationMS'],0,2000000) and integer(r['reason'],0,6)
         and (r['log']=='' or re.fullmatch(FINGER,r['log'])),'row identity')
    for key,width,bound in [('events',2,2),('markers',2,len(STEPS[n-1])),('issues',2,10),('launch',3,80),
                            ('errors',2,20),('touch',5,int(n==1)),('rows',5,24 if n==6 else 0),('levels',5,16 if n==5 else 0)]:
        entries=r[key]
        need(type(entries)is list and len(entries)<=bound and
             all(type(item)is list and len(item)==width and all(integer(z) for z in item)
                 and item[0]>0 for item in entries) and
             [x[0] for x in entries]==sorted(set(x[0] for x in entries)),'numeric diagnostics')
    need(type(r['counts'])is list and len(r['counts']) in (0,4) and all(integer(x,-1,100) for x in r['counts']),'counters')
    need(all(k<=3 for _,k in r['events']) and [k for _,k in r['markers']]==list(STEPS[n-1][:len(r['markers'])]),
         'numeric order')
    need(all(1<=v[1]<=3 for v in r['touch']) and all(1<=v[1]<=10 and v[2]<=9 for v in r['rows']),'local observations')

def prove(r,n):
    numeric(r,n)
    failed=r['xc']==2
    need(r['xc'] in (1,2) and r['invalid'] is False and r['reason']==0 and r['log'] and r['durationMS']>0,
         'result identity')
    need(r['code']==(65 if failed else 0) and r['counts']==([0,1,0,1] if failed else [1,0,0,1]),'native result')
    a,b=r['events']
    need([a[1],b[1]]==[0,2 if failed else 1],'event order')
    spots=[a[0],*[x[0] for x in r['markers']],b[0]]
    need(spots==sorted(set(spots)),'marker interval')
    if not failed:
        need(len(r['levels'])==(15 if n==5 else 0) and all(x[2]<=12 for x in r['levels']),'timing steps')
        need(not r['errors'] and len(r['markers'])==len(STEPS[n-1]),'missing or failed observation')
    need(all(a[0]<x[0]<b[0] for x in r['touch']+r['rows']+r['levels']),'observation interval')
def verify_failure(summary,details,device,runtime,n):
    machine,=summary['devicesAndConfigurations']
    need(summary['result']=='Failed' and integer(summary['totalTestCount'],1,1) and
         matches_device(machine['device'],device,runtime),'foreign failure')
    for entry in (summary,machine):
        need(pack([entry[k] for k in ('passedTests','failedTests','skippedTests','expectedFailures')])==
             b'[0,1,0,0]','failure count')
    if 'devices' in details:
        actual,=details['devices']
        need(matches_device(actual,device,runtime) and actual['osVersion']==machine['device']['osVersion'],'wrong runtime')
    cases=[]
    def visit(node):
        if node.get('nodeType')=='Test Case':
            cases.append((node['name'].rsplit('/',1)[-1].removesuffix('()'),node['result']))
        for child in node.get('children',[]):visit(child)
    for node in details['testNodes']:visit(node)
    need(cases==[(METHODS[n-1],'Failed')],'failed selector')
def developer():
    choices=[]
    for p in Path('/Applications').iterdir():
        match=re.fullmatch(r'Xcode[_-](26(?:\.\d+){0,2})\.app',p.name)
        if not match or not (p/'Contents/Developer').is_dir():continue
        choices.append((tuple(map(int,match[1].split('.'))),p.name,str(p/'Contents/Developer')))
    need(choices,'stable Xcode 26 missing')
    return max(choices)[2]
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
def one(doc,n,item,project,device,tag,kind,runtime,registered,limit):
    check_created(sim,device,tag,kind,runtime,booted=True)
    args=ipad_test(device,scratch,n,registered)
    selectors=[s for s in args if s.startswith(('-only-testing:','-skip-testing:'))]
    need(selectors==['-only-testing:'+TARGET+'/'+TARGET+'/'+METHODS[n-1]],'method')
    bundle=args[args.index('-resultBundlePath')+1]
    began=time.monotonic()
    try:
        code,output=execute_test(args,project,budget(limit,95))
    except subprocess.TimeoutExpired as ex:
        observe(item,ex.stdout or b'')
        item['reason']=1
        return
    finally:item['durationMS']=int((time.monotonic()-began)*1000)
    observe(item,output)
    item['code']=code
    report(doc)
    if code not in (0,65):
        item['reason']=2
        return
    try:
        def results(part):
            return json.loads(read('xcrun','xcresulttool','get','test-results',part,'--path',bundle,timeout=45))
        summary=results('summary')
        numbers=[summary.get(k,-1) for k in ('passedTests','failedTests','skippedTests','totalTestCount')]
        if all(integer(k,0,100) for k in numbers):item['counts']=numbers
        details=results('tests')
    except Exception:
        item['reason']=3
        return
    try:
        if code==0:verify_reader(summary,details,device,runtime,n)
        else:verify_failure(summary,details,device,runtime,n)
        check_tree(n,summary,details,code)
        verdict=1 if code==0 else 2
        prove(dict(item,xc=verdict),n)
        item['xc']=verdict
    except Exception:item['reason']=4

def identity(mode,commit,run,cfg,driver):
    need(mode=='all' and integer(run,1,10**20) and re.fullmatch('[a-f0-9]{40}',commit),'dispatch')
    return dict(schema=1,version=VERSION,number=17,origin='github',engine=ENGINE,neutral=NEUTRAL,
                branch=BRANCH,workflow=FLOW,job='padread',family='iPad',mode=mode,ordinals=list(ORDINALS),
                commit=commit,run=run,attempt=1,inputs=INPUTS,config=cfg,driver=driver,admitted=0)

def check_tree(n,summary,details,code):
    # Keep the selector, native counts and exact output span independent.
    name=METHODS[n-1]
    expected='Passed' if code==0 else 'Failed'
    for row in (summary,summary['devicesAndConfigurations'][0],details):
        need(not any(row.get(k) for k in ('errors','crashes','testErrors')),'non-case error')
        for issue in row.get('testFailures') or []:
            need(code==65 and isinstance(issue,dict) and
                 re.findall(r'\btest[A-Za-z0-9_]+\b',str(issue.get('testName','')))==[name],'foreign failure')
    nodes=[]
    def visit(t):
        need(t.get('result') not in ('Skipped','Expected Failure'),'skipped case')
        if t.get('nodeType')=='Test Case':
            nodes.append([t['name'].rsplit('/',1)[-1].removesuffix('()'),t['result']])
        for child in t.get('children',[]):visit(child)
    for t in details['testNodes']:visit(t)
    need(nodes==[[name,expected]],'wrong selector')

def accept(doc,bound):
    extra={'state','model','runtime','xcode','sdk','plan','clean','timeline','rows','buildCode','buildLines'}
    need(set(doc)==set(bound)|extra and pack({k:doc[k] for k in bound})==pack(bound) and
         integer(doc['state']) and doc['state'] in (1,4) and doc['clean'] is True and
         integer(doc['buildCode'],0,0) and doc['buildLines']==[] and re.fullmatch(FINGER,doc['plan']) and
         all(re.fullmatch(r'26(?:\.\d+){0,2}',doc[k]) for k in ('xcode','sdk')) and
         doc['model'] in MODELS['iPad'] and re.fullmatch(r'com\.apple\.CoreSimulator\.SimRuntime\.iOS-26(?:-\d+)+',doc['runtime']),'receipt')
    timeline=doc['timeline']
    need(pack([k for k,_ in timeline])==pack([*range(8),*range(11,17),20,21]) and
         all(integer(ms,0,GLOBAL_BUDGET*1000+10000) for _,ms in timeline) and
         [ms for _,ms in timeline]==sorted(ms for _,ms in timeline) and len(doc['rows'])==6,'timeline')
    logs=set()
    for n,r in enumerate(doc['rows'],1):
        numeric(r,n)
        if r['log']:
            need(r['log'] not in logs,'reused output')
            logs.add(r['log'])
        if r['xc']:
            prove(r,n)
        else:
            need(r['reason'] and doc['state']==4,'missing diagnostic')
    need((doc['state']==1)==all(r['xc']==1 for r in doc['rows']),'mixed state')

def phase(doc,n):
    doc['timeline'].append([n,round(1000*(time.monotonic()-start))])
    report(doc)

def run(doc,project):
    need(platform.system()=='Darwin' and platform.machine()=='arm64','host')
    phase(doc,1)
    os.environ['DEVELOPER_DIR']=developer()
    v=read('xcodebuild','-version').splitlines()[0]
    version=re.fullmatch(r'Xcode (26(?:\.\d+){0,2})',v)
    sdk=read('xcrun','--sdk','iphonesimulator','--show-sdk-version')
    need(version and re.fullmatch(r'26(?:\.\d+){0,2}',sdk),'toolchain')
    doc.update(xcode=version[1],sdk=sdk)
    phase(doc,2)
    require_metal(component)
    phase(doc,3)
    before=available_devices(sim)
    model,kind,runtime=select_hardware(before,'iPad')
    doc.update(model=model,runtime=runtime)
    tag='NeutralReader-'+str(uuid.uuid4())
    device=str(uuid.UUID(sim('create',tag,kind,runtime))).upper()
    need(not any(x['udid'].upper()==device for group in before['devices'].values() for x in group),'existing device')
    try:
        check_created(sim,device,tag,kind,runtime)
        phase(doc,4)
        build=invocation(device,scratch)
        build[1]='build-for-testing'
        build.remove('-only-testing:'+TARGET+'/'+TARGET)
        build[build.index('-resultBundlePath')+1]=str(scratch/'build.xcresult')
        build[build.index('-jobs')+1]='2'
        build+=['-showBuildTimingSummary','COMPILER_INDEX_STORE_ENABLE=NO']
        result=subprocess.run(build,cwd=project,stdin=subprocess.DEVNULL,stdout=subprocess.PIPE,
                              stderr=subprocess.STDOUT,timeout=budget(650,160))
        doc['buildCode']=result.returncode
        if result.returncode:
            doc['buildLines']=[int(v) for v in re.findall(rb'\.swift:([0-9]{1,5}):[0-9]+: error:',result.stdout)[:12]]
            raise ValueError('compile')
        phase(doc,5)
        registered=_test_plan(scratch)
        doc['plan']=registered[1]
        sim('bootstatus',device,'-b',timeout=360)
        phase(doc,6)
        check_created(sim,device,tag,kind,runtime,booted=True)
        phase(doc,7)
        recover=False
        for n,item in enumerate(doc['rows'],1):
            phase(doc,10+n)
            left=end-time.monotonic()-210-60*(6-n)
            limit=max(0,min(CAP[n-1],int(left*CAP[n-1]/sum(CAP[n-1:]))))
            if limit<60:
                item['reason']=5
                continue
            try:
                if recover:
                    check_created(sim,device,tag,kind,runtime)
                    sim('shutdown',device,timeout=90)
                    sim('bootstatus',device,'-b',timeout=240)
                    recover=False
                one(doc,n,item,project,device,tag,kind,runtime,registered,limit)
            except Exception:
                item.update(xc=0,reason=6)
            if item['reason'] in (1,2):recover=True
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
    global OUTPUT,start,end,scratch
    start=time.monotonic()
    end=start+GLOBAL_BUDGET
    e=os.environ
    mode=guard(e)
    OUTPUT=Path(e['RUNNER_TEMP']).resolve(strict=True)/'padread-arm.json'
    need(not OUTPUT.exists() and not OUTPUT.is_symlink(),'fresh report')
    proj,cfg,driver=inventory(ROOT)
    bound=identity(mode,e['GITHUB_SHA'],int(e['GITHUB_RUN_ID']),cfg,driver)
    doc=dict(bound,state=0,model='',runtime='',xcode='',sdk='',rows=[row(n) for n in range(1,7)],
             plan='',clean=False,timeline=[],buildCode=-1,buildLines=[])
    phase(doc,0)
    try:
        with tempfile.TemporaryDirectory(prefix='padread-') as tmp:
            scratch=Path(tmp).resolve()
            project=scratch/'Project'
            need(read('/usr/bin/git','-C',str(ROOT),'rev-parse','HEAD')==bound['commit'],'checkout')
            for k,v in proj.items():
                dest=project/k
                need(dest.resolve()==dest and dest.is_relative_to(project),'source path')
                dest.parent.mkdir(parents=True,exist_ok=True)
                with dest.open('xb') as f:f.write(v)
            run(doc,project)
            need(inventory(ROOT)==(proj,cfg,driver),'changed checkout')
            doc['state']=1 if all(r['xc']==1 for r in doc['rows']) else 4
            accept(doc,bound)
    except subprocess.TimeoutExpired:doc['state']=3
    except Exception:doc['state']=2
    report(doc,True)
    return 0 if doc['state']==1 else 1

if __name__=='__main__':
    try:rc=main()
    except Exception:rc=2
    raise SystemExit(rc)
