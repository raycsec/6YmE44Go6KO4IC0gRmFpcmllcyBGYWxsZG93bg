"""Disposable simulator controls. Raw output stays inside each invocation's process."""
from __future__ import annotations
import contextlib,hashlib,io,json,os,platform,plistlib,re,signal,subprocess,sys,tempfile,time,uuid
from pathlib import Path
from collections import Counter
ROOT=Path(__file__).resolve().parent
CONFIG='bb910eee15e18a1de9022d55bf1c1c26863db8bf4def43a28634b28fcac42b1b'
PREFIX='14051d51128ed99cee893193bcd025cfd235c0c72dec57b99f92b30c7aeb205d'
BRANCH='ci/engine-creditoutside-intel-1312'
FLOW='.github/workflows/creditoutside-intel-1312.yml'
JOB='creditoutside'
TITLE='Credits and outside controls Intel 1.3.12'
VERSION='1.3.12'
ENGINE='7be1ba7ecb464de2cae4dca19eb134c6b5e8f7e0'
NEUTRAL='0f9020447b2e6e7f13deb521ce80e0ced3fff8eff124cdeaad907d1ac61e8a9a'
TARGET='FairiesUITests'
TARGETS={'iPhone': [3, 969, 970], 'iPad': [3, 969, 970]}
METHODS={3: ('IndependentReach9', 'testR9CreditStopsAtEdgesAcrossReentry'), 969: ('Outside137Tests', 'testGenericMarginRestoreAndSingleTurn'), 970: ('Outside137Tests', 'testGenericMissingDrawAndGuardedRetry')}
CASES=[('iPhone', 3), ('iPad', 3), ('iPhone', 969), ('iPad', 969), ('iPhone', 970), ('iPad', 970)]
MODELS={'iPhone': ('iPhone 17 Pro',), 'iPad': ('iPad Pro 11-inch (M5)', 'iPad Pro 11-inch (M4)', 'iPad Pro 13-inch (M5)', 'iPad Pro 13-inch (M4)')}
ACTIVE=None
SLOTS=(1900, 1900, 1700, 1700, 2050, 2050)
GLOBAL_BUDGET=18000
FINGER='[a-f0-9]{64}'
ORDER={3: [[0, 3, 0], [0, 302, 1], [0, 302, 2], [0, 302, 3], [0, 305, 1], [0, 305, 2], [0, 305, 3], [0, 306, 1], [0, 306, 2], [0, 306, 3], [1, 3101, 1], [1, 3101, 2], [1, 3101, 3], [1, 3102, 1], [1, 3102, 2], [1, 3102, 3], [1, 3103, 1], [1, 3103, 2], [1, 3103, 3], [1, 3104, 1], [1, 3104, 2], [1, 3104, 3], [1, 3105, 1], [1, 3105, 2], [1, 3105, 3], [1, 3106, 1], [1, 3106, 2], [1, 3106, 3], [0, 307, 1], [0, 307, 2], [0, 307, 3], [0, 3, 4]], 969: [[0, 0, 77], [1, 1, 97], [1, 2, 99], [1, 3, 104], [2, 1, 97], [2, 2, 99], [2, 3, 104], [3, 1, 108], [3, 2, 110], [3, 3, 112], [0, 9, 119]], 970: [[0, 0, 77], [1, 1, 134], [1, 2, 136], [1, 4, 138], [1, 5, 141], [1, 3, 147], [2, 1, 134], [2, 2, 136], [2, 4, 138], [2, 5, 141], [2, 3, 147], [0, 9, 150]]}
def need(test,why='scope'):
    if not test:raise ValueError(why)
require=need
def pack(obj):return json.dumps(obj,sort_keys=True,separators=(',',':'),allow_nan=False).encode('ascii')
def digest(data):return hashlib.sha256(data).hexdigest()
def integer(v,a=0,b=10_000_000):return type(v)is int and a<=v<=b
def pinned(s):return type(s)is str and re.fullmatch(FINGER,s) is not None and len(set(s))>1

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
            "-destination-timeout","300","-parallel-testing-enabled","NO",
            "-disableAutomaticPackageResolution","-skipPackageUpdates",
            "-only-testing:"+TARGET+"/"+METHODS[ACTIVE][0]+"/"+METHODS[ACTIVE][1],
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
         and e['RUNNER_ARCH']=='X64' and e['RUNNER_OS']=='macOS' and e['GITHUB_WORKFLOW']==TITLE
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
    config=files.pop(FLOW);script=files.pop('creditoutside.py')
    token=digest(script).encode()
    need(config.count(token)==1 and digest(config.replace(token,b'@@DRIVER@@'))==CONFIG,'workflow changed')
    need(digest(pack({k:digest(v)for k,v in files.items()}))==PREFIX,'manifest')
    meta=json.loads(files.pop('creditoutside.json'))
    project={k[8:]:v for k,v in files.items() if k.startswith('neutral/')}
    need(len(project)==115 and meta['files']=={k:digest(v) for k,v in project.items()}
         and meta['engine']==ENGINE and meta['release']==NEUTRAL and meta['targets']==TARGETS
         and meta['version']==VERSION and meta['build']==17 and pack(meta['cases'])==pack(CASES)
         and pack(meta['methods'])==pack(METHODS) and meta['branch']==BRANCH and meta['flow']==FLOW)
    return project,digest(config),digest(script)

def identity(sha,run,cfg,driver):
    return dict(schema=1,origin='github',branch=BRANCH,workflow=FLOW,commit=sha,run=run,attempt=1,
                version=VERSION,build=17,app=ENGINE,release=NEUTRAL,driver=driver,config=cfg,
                inputs=PREFIX,targets=TARGETS,mode='both',admitted=0)


def empty(f,m):
    return dict(family=f,id=m,model='',runtime='',device='',phase=0,reason=0,clean=False,exit=-1,
                elapsed=0,events=[],markers=[],records=[],errors=[],lines=0,stdout='',native='',nativeCounts=[])

def observe(row,log):
    m=row['id']
    owner,test=METHODS[m]
    chunks=log.splitlines()
    row.update(lines=len(chunks),stdout=digest(log.encode('utf8')))
    case=re.compile(r"Test Case '-\[(?:FairiesUITests\.)?"+owner+" "+test+
                    r"\]' (started|passed|failed)(?: \(([0-9]+(?:\.[0-9]+)?) seconds?\))?\.")
    nonce=None
    points=[]
    live=False
    for i,raw in enumerate(chunks,1):
        line=raw.strip()
        if line.startswith('Test Case '):
            event=case.fullmatch(line)
            need(event is not None,'foreign case')
            phase=['started','passed','failed'].index(event[1])
            need(not row['events'] if phase==0 else live,'duplicate or unpaired')
            row['events'].append([m,phase])
            live=phase==0
            points.append([i,round(float(event[2])*1000) if event[2] else 0])
            continue
        if line.startswith(('OR7 ','NT1 ','QX1 ')):
            need(live and len(row['markers'])<48,'isolated marker only')
            if m==3:
                step=re.fullmatch(r'(NT1|QX1) ([1-9][0-9]{15}) ([1-9][0-9]{0,3}) (begin|before|action|result|end)',line)
                need(step is not None,'credit marker')
                token=step[2]
                fields=[int(step[1]=='QX1'),int(step[3]),['begin','before','action','result','end'].index(step[4])]
            else:
                step=re.fullmatch(r'OR7 ([1-9][0-9]{14}) '+str(m)+r' ([0-3]) ([0-59]) ([1-9][0-9]{0,5})',line)
                need(step is not None,'outside marker')
                token=step[1]
                fields=list(map(int,step.groups()[1:]))
            if nonce is None:nonce=token
            need(token==nonce,'mixed markers')
            row['markers'].append([i,*fields])
        if len(row['errors'])<8 and any(k in line for k in ('error:','XCTFail','XCTAssert')):
            failure=re.search(r'\bCR12 ([123]) ([0-9]|10) ([0-9]|10) ([0-9]{1,6})\b',line)
            orig=re.search(r'\bOR7 (969|970) ([1-9][0-9]{0,5})\b',line)
            source=re.search(r'FairiesUITests\.swift:([1-9][0-9]{0,4}):',line)
            fields=([int(k) for k in failure.groups()] if failure else
                    [int(orig[1]),int(orig[2]),0,0] if orig else [0]*4)
            row['errors'].append([i,int(source[1]) if source else 0,*fields])
    if len(points)==2 and not live:
        row['records']=[points[0][0],points[1][0],points[1][1],digest(nonce.encode()) if nonce else '']

def native_result(row,summary,details,device,log):
    m=row['id'];code=row['exit'];bad=int(code==65)
    need(code in (0,65) and device and row['device']==digest(device.encode()))
    status='Failed' if bad else 'Passed'
    need(summary['result']==status and integer(summary['totalTestCount'],1,1))
    report,=summary['devicesAndConfigurations']
    need(pack(report['expectedFailures'])==b'0' and pack(summary.get('expectedFailures',0))==b'0')
    for target in (summary,report):
        need(pack([target[k]for k in ('passedTests','failedTests','skippedTests')])==pack([1-bad,bad,0]))
    need(matches_device(report['device'],device,row['runtime']))
    if 'devices'in details:
        actual,=details['devices']
        need(matches_device(actual,device,row['runtime']) and actual['osVersion']==report['device']['osVersion'])
    found=[]
    def visit(node):
        if node.get('nodeType')=='Test Case':
            name=node['name'].rsplit('/',1)[-1].removesuffix('()')
            found.append([name,node['result']])
        need(node.get('result') not in ('Skipped','Expected Failure'))
        if not bad:need(node.get('nodeType')!='Failure Message' and node.get('result')!='Failed')
        for child in node.get('children',[]):visit(child)
    for node in details['testNodes']:visit(node)
    need(found==[[METHODS[m][1],status]])
    for target in (summary,report,details):
        need(not any(target.get(k)for k in ('errors','crashes','testErrors')))
        if not bad:need(not target.get('testFailures') and not target.get('failures'))
    need(row['stdout']==digest(log.encode('utf8')))
    row.update(native=digest(pack([summary,details])),nativeCounts=[code,summary['passedTests'],summary['failedTests'],
                  summary['skippedTests'],summary['totalTestCount']])

def numeric(r,f,m):
    need(set(r)==set(empty(f,m)) and r['family']==f and integer(r['id'],m,m))
    need(r['model'] in ('',*MODELS[f]) and (r['runtime']=='' or re.fullmatch(r'com\.apple\.CoreSimulator\.SimRuntime\.iOS-26(?:-\d+)+',r['runtime'])))
    need(integer(r['phase'],0,9) and integer(r['reason'],0,7) and type(r['clean']) is bool and
         integer(r['exit'],-99,255) and integer(r['elapsed'],0,GLOBAL_BUDGET*1000) and integer(r['lines']))
    need(all(r[k]=='' or pinned(r[k]) for k in ('device','stdout','native')))
    for key,width,lim in (('markers',4,48),('events',2,2),('errors',6,8)):
        values=r[key]
        need(type(values)is list and len(values)<=lim and all(type(p)is list and len(p)==width
             and all(integer(q) for q in p) for p in values))
    for seq in ('markers','errors'):
        positions=[p[0] for p in r[seq]]
        need(positions==sorted(set(positions)) and all(0<i<=r['lines']for i in positions))
    need(type(r['nativeCounts']) is list and len(r['nativeCounts']) in (0,5)
         and all(integer(j,-99,255)for j in r['nativeCounts']))
    rec=r['records']
    need(type(rec) is list and (not rec or len(rec)==4 and
         all(integer(j)for j in rec[:3]) and (rec[-1]=='' or pinned(rec[-1]))))
    if r['reason']:need(not rec and not r['nativeCounts'] and not r['native'])

def prove(r,f,m):
    numeric(r,f,m)
    need(r['phase']==9 and not r['reason'] and r['clean'] and r['model'] and r['runtime'] and
         r['elapsed'] and r['native'] and r['stdout'] and r['device'] and r['exit'] in (0,65))
    bad=int(r['exit']==65)
    need(r['nativeCounts']==[r['exit'],1-bad,bad,0,1] and r['events']==[[m,0],[m,1+bad]])
    first,last,ms,nonce=r['records']
    need(0<first<last<=r['lines'] and all(first<a[0]<last for a in r['markers']))
    if bad:return {}
    need(nonce and not r['errors'])
    visible=[x[1:]for x in r['markers']]
    need(visible==ORDER[m],'missing, extra or out-of-order marker')
    if m==3:
        return dict(NT1=[[key,phase]for code,key,phase in visible if not code and phase in (1,2,3)],
                    QX1=[[key,phase]for code,key,phase in visible if code])
    return dict(OR7=visible)

def accept(doc,bound):
    need(set(doc)==set(bound)|{'state','xcode','sdk','plan','buildCode','rows','secondsMS','failLine'} and
         pack({k:doc[k]for k in bound})==pack(bound) and integer(doc['state']) and doc['state'] in (1,4)
         and all(re.fullmatch(r'26(?:\.\d+){0,2}',doc[k]) for k in ('xcode','sdk'))
         and integer(doc['secondsMS'],1,GLOBAL_BUDGET*1000+10000) and integer(doc['buildCode'],0,0)
         and pinned(doc['plan']) and doc['failLine']==[] and len(doc['rows'])==len(CASES))
    bad=False
    unique=[set()for _ in range(4)]
    for row,(family,m) in zip(doc['rows'],CASES):
        numeric(row,family,m)
        if not row['reason']:prove(row,family,m)
        if row['reason'] or row['exit']!=0:bad=True
        for key,pool in zip([row['device'],row['stdout'],row['native'],row['records'][-1] if row['records'] else ''],unique):
            if key and (not row['reason'] or pool is unique[0]):
                need(key not in pool,'shared receipt, session or device')
                pool.add(key)
    need(doc['state']==(4 if bad else 1))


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
    tag='CreditOutside-'+str(uuid.uuid4())
    key=str(uuid.UUID(sim('create',tag,kind,runtime))).upper()
    need(key not in existing|known,'device already used')
    check_created(sim,key,tag,kind,runtime)
    known.add(key)
    return key,tag,kind,runtime,model

def release(unit):
    key,tag,kind,runtime,_=unit
    check_created(sim,key,tag,kind,runtime)
    sim('shutdown',key,timeout=55)
    check_created(sim,key,tag,kind,runtime)
    sim('delete',key,timeout=50)

def compile_once(doc,project,device):
    base=invocation(device,scratch)
    args=[x for x in base if not x.startswith('-only-testing:')]
    args[1]='build-for-testing'
    args[args.index('-jobs')+1]='3'
    args[args.index('-resultBundlePath')+1]=str(scratch/'build.xcresult')
    args.append('COMPILER_INDEX_STORE_ENABLE=NO')
    rc,log=execute_test(args,project,budget(1800,420))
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
    sim('bootstatus',device,'-b',timeout=540)
    check_created(sim,device,tag,kind,runtime,booted=True)
    row['phase']=3
    need(_test_plan(scratch)==plan,'plan')
    flag,=[v for v in invocation(device,scratch) if v.startswith('-only-testing:')]
    need(flag=='-only-testing:'+TARGET+'/'+METHODS[m][0]+'/'+METHODS[m][1])
    path=scratch/(family+str(m)+'.xcresult')
    need(not path.exists())
    args=['xcodebuild','test-without-building','-xctestrun',str(plan[0]),
          '-destination','platform=iOS Simulator,id='+device,'-destination-timeout','300',
          '-parallel-testing-enabled','NO',flag,'-resultBundlePath',str(path)]
    row['phase']=4
    try:
        code,log=execute_test(args,project,budget(maximum,270))
    except subprocess.TimeoutExpired as exc:
        with contextlib.suppress(Exception):observe(row,(exc.stdout or b'').decode('utf8','replace'))
        raise
    row.update(exit=code,phase=5)
    log=log.decode('utf8','replace')
    observe(row,log)
    row['phase']=6
    def result(kind):
        return json.loads(read('xcrun','xcresulttool','get','test-results',kind,'--path',str(path),timeout=120))
    summary=result('summary')
    row['phase']=7
    details=result('tests')
    row['phase']=8
    need(_test_plan(scratch)==plan,'plan changed')
    native_result(row,summary,details,device,log)
    row['phase']=9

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
            budget(10,420)
            unit=owned(f,known)
            if plan is None:
                need(index==0,'single build')
                plan=compile_once(doc,project,unit[0])
            remaining=len(CASES)-index-1
            maximum=min(SLOTS[index],max(210,int(end-time.monotonic()-270-remaining*1400)))
            one(row,unit,project,plan,maximum)
        except subprocess.TimeoutExpired:incomplete(row,1)
        except (KeyError,ValueError,TypeError,AssertionError):incomplete(row,2)
        except subprocess.CalledProcessError:incomplete(row,3)
        except Exception:incomplete(row,4)
        finally:
            if unit is not None:
                try:
                    release(unit)
                    row['clean']=True
                except Exception:incomplete(row,5)
        row['elapsed']=max(1,int(1000*(time.monotonic()-begin)))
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
    need(platform.system()=='Darwin' and platform.machine()=='x86_64' and sys.argv[1:]==[])
    project,cfg,driver=inventory(ROOT)
    bound=identity(e['GITHUB_SHA'],int(e['GITHUB_RUN_ID']),cfg,driver)
    doc=dict(bound,state=0,xcode='',sdk='',plan='',buildCode=-1,rows=[],secondsMS=0,failLine=[])
    output=Path(e['RUNNER_TEMP']).resolve(strict=True)/'creditoutside-arm.json'
    need(not output.exists() and not output.is_symlink())
    try:
        with tempfile.TemporaryDirectory(prefix='creditoutside-') as td:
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
            need(inventory(ROOT)==(project,cfg,driver),"checkout drift")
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
