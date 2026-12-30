"""Disposable simulator controls. Raw output stays inside each invocation's process."""
from __future__ import annotations
import contextlib,hashlib,io,json,os,platform,plistlib,re,signal,subprocess,sys,tempfile,time,uuid
from pathlib import Path
from collections import Counter
ROOT=Path(__file__).resolve().parent
CONFIG='c97cfed305fa192245249063e1a998d349e7cccc704e2334062115040785479f'
PREFIX='cd26643e7f7dab22a442b62ce0d75e48016f90a41639cf533999a97c80dc946a'
BRANCH='ci/engine-shortdock-arm2-1312'
FLOW='.github/workflows/shortdock-arm2-1312.yml'
JOB='shortdock'
TITLE='Short dock coordinates ARM 1.3.12'
VERSION='1.3.12'
ENGINE='7be1ba7ecb464de2cae4dca19eb134c6b5e8f7e0'
NEUTRAL='0f9020447b2e6e7f13deb521ce80e0ced3fff8eff124cdeaad907d1ac61e8a9a'
TARGET='FairiesUITests'
TARGETS={'iPhone': [1, 2, 3]}
METHODS={1: ('ShortScreen12Tests', 'testShortDockReturns'), 2: ('ShortScreen12Tests', 'testSquareDockReturns'), 3: ('ShortScreen12Tests', 'testWideDockReturns')}
CASES=[('iPhone', 1), ('iPhone', 2), ('iPhone', 3)]
MODELS={'iPhone': ('iPhone 17 Pro',)}
ACTIVE=None
GLOBAL_BUDGET=4400
FINGER='[a-f0-9]{64}'
CONTACT={'Sources/OutsideControls.swift': '2d9f15c6285ae0547945e84d019cda78131acc62e631a8945dc29be6afea3f2e', 'Sources/SubtitlePages.swift': 'b62d41b15dd7f865a199196bd1679e0730c231ee55033b30bbea371f15e1922b'}
SOURCE='64d53b0bffa867a56d7c853871a98c96fea86d119b07ebec43e7937248e6b3df'
def need(test,why='scope'):
    if not test:raise ValueError(why)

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
    need(attempt==1,"unexpected simulator attempt")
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
        data=sim(*args,timeout=300)
    except subprocess.TimeoutExpired:
        print("Device discovery timed out. Retrying one read.",flush=True)
        data=sim(*args,timeout=400)
    return json.loads(data)

def _read_created_devices(sim,booted):
    # CoreSimulator can be slow to answer the first list after bootstatus.
    # Only this read is repeatable. Creation, shutdown and XCTest are not.
    import time
    phase="booted" if booted else "created"
    for attempt,limit in enumerate((240,300),1):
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

def sim(*args,timeout=300):return read('xcrun','simctl',*args,timeout=timeout)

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
    config=files.pop(FLOW);script=files.pop('shortdock.py')
    token=digest(script).encode()
    need(config.count(token)==1 and digest(config.replace(token,b'@@DRIVER@@'))==CONFIG,'workflow changed')
    need(digest(pack({k:digest(v)for k,v in files.items()}))==PREFIX,'manifest')
    meta=json.loads(files.pop('shortdock.json'))
    project={k[8:]:v for k,v in files.items() if k.startswith('neutral/')}
    need(len(project)==115 and meta['files']=={k:digest(v) for k,v in project.items()}
         and meta['engine']==ENGINE and meta['release']==NEUTRAL and meta['targets']==TARGETS
         and meta['version']==VERSION and meta['build']==17 and pack(meta['cases'])==pack(CASES)
         and pack(meta['methods'])==pack(METHODS) and meta['branch']==BRANCH and meta['flow']==FLOW)
    need(meta['contact']==CONTACT and meta['project']==SOURCE==digest(pack(meta['files'])))
    return project,digest(config),digest(script)

def identity(sha,run,cfg,driver):
    return dict(schema=1,origin='github',branch=BRANCH,workflow=FLOW,commit=sha,run=run,attempt=1,
                version=VERSION,build=17,app=ENGINE,release=NEUTRAL,driver=driver,config=cfg,
                inputs=PREFIX,targets=TARGETS,mode='single',contact=CONTACT,project=SOURCE,admitted=0)

def empty(f,m):
    return dict(family=f,id=m,model='',runtime='',device='',phase=0,reason=0,clean=False,exit=-1,
                elapsed=0,events=[],axis=[],markers=[],records=[],errors=[],lines=0,stdout='',native='',nativeCounts=[])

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
    tag='ShortDock-'+str(uuid.uuid4())
    key=str(uuid.UUID(sim('create',tag,kind,runtime))).upper()
    need(key not in existing|known,'device already used')
    check_created(sim,key,tag,kind,runtime)
    known.add(key)
    return key,tag,kind,runtime,model

def release(unit):
    key,tag,kind,runtime,_=unit
    check_created(sim,key,tag,kind,runtime)
    sim('shutdown',key,timeout=27)
    check_created(sim,key,tag,kind,runtime)
    sim('delete',key,timeout=25)

def compile_once(doc,project,device):
    base=invocation(device,scratch)
    args=[x for x in base if not x.startswith('-only-testing:')]
    args[1]='build-for-testing'
    args[args.index('-jobs')+1]='3'
    args[args.index('-resultBundlePath')+1]=str(scratch/'build.xcresult')
    args.append('COMPILER_INDEX_STORE_ENABLE=NO')
    started=time.monotonic_ns()
    status=2
    log=b''
    try:
        rc,log=execute_test(args,project,budget(960,240))
        status=3 if rc else 4
    except subprocess.TimeoutExpired as exc:
        status=1
        log=exc.output or b''
        raise
    finally:
        span=max(1,(time.monotonic_ns()-started)//1000000)
        jobs=0
        units=0
        peak=0
        with contextlib.suppress(Exception):
            import resource
            peak=max(0,int(resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss))
        with contextlib.suppress(Exception):
            for line in log.splitlines():
                if line.startswith(b'SwiftCompile '):units+=1
                if b'swiftc ' in line or b'builtin-SwiftDriver ' in line:
                    flags=re.findall(rb'(?:^|\s)-j\s*([1-9]\d{0,2})(?:\s|$)',line)
                    if flags:jobs=max(jobs,*map(int,flags))
        doc['compile']=[status,span,jobs,units,peak]
    doc['buildCode']=rc
    if rc:
        doc['failLine']=[int(n)for n in re.findall(rb'\.swift:([0-9]{1,5}):[0-9]+: error:',log)][:8]
        raise ValueError('build')
    plan=_test_plan(scratch)
    need(plan[0].stat().st_nlink==1)
    doc['plan']=plan[1]
    doc['compile'][0]=5
    return plan

def one(row,unit,project,plan,maximum):
    global ACTIVE
    family,m=row['family'],row['id']
    ACTIVE=m
    device,tag,kind,runtime,model=unit
    row.update(model=model,runtime=runtime,device=digest(device.encode()),phase=2)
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
        code,log=execute_test(args,project,budget(maximum,140))
    except subprocess.TimeoutExpired as exc:
        with contextlib.suppress(Exception):observe(row,(exc.stdout or b'').decode('utf8','replace'))
        raise
    row.update(exit=code,phase=5)
    log=log.decode('utf8','replace')
    observe(row,log)
    row['phase']=6
    def result(kind):
        return json.loads(read('xcrun','xcresulttool','get','test-results',kind,'--path',str(path),timeout=60))
    summary=result('summary')
    row['phase']=7
    details=result('tests')
    row['phase']=8
    need(_test_plan(scratch)==plan,'plan changed')
    native_result(row,summary,details,device,log)
    check_created(sim,device,tag,kind,runtime,booted=True)
    row['phase']=9

def incomplete(row,reason):
    row.update(reason=reason,native='',nativeCounts=[],records=[])

"""Strict numeric evidence for a single S12 XCTest, never an independent pass."""
import re
SIZES=((224,132),(224,224),(568,132))
ORDER=(10,11,12,13,14,15,16,17,18,20,21,22,23,24,25,26,27,28,29,30,31,32,33,34,35,36,40,41)
OPTIONAL={16,28,29,35}
DRAGS={13,16,17,25,28,29,32,35}
TAPS={14,15,18,26,27,30,31,33,36}
WINDOWS={10,20,40}
def evidence_need(x):
    if not x:raise ValueError('short-screen observation')
def event(shape,line):
    evidence_need(type(shape)is int and 1<=shape<=3 and type(line)is str)
    s=line.strip()
    if not s.startswith('SS12 '):return None
    evidence_need(len(s)<400 and re.fullmatch(r'SS12 [1-9]\d{14} [123] (?:\d{2})(?: -?\d{1,7}){1,18}',s,re.ASCII))
    ticket,n,k,*a=map(int,s.split()[1:])
    evidence_need(n==shape and (k in ORDER or k==98))
    evidence_need(len(a)==(18 if k in WINDOWS else 1 if k==41 else 2 if k==98 else 5))
    return [ticket,n,k,*a]
def validate(shape,rows):
    evidence_need(type(shape)is int and 1<=shape<=3 and type(rows)is list and 24<=len(rows)<=28)
    evidence_need(all(type(r)is list and len(r)>=4 and all(type(v)is int for v in r)
             and r[1]==shape and event(shape,'SS12 '+' '.join(map(str,r)))==r for r in rows))
    evidence_need(len({r[0] for r in rows})==1)
    data={r[2]:r[3:] for r in rows}
    evidence_need([r[2]for r in rows]==[k for k in ORDER if k not in OPTIONAL or k in data])
    evidence_need(data[41]==[1] and data[10]==data[20]==data[40])
    w,h,left,top,right,bottom,p,q,rx,ry,rw,rh,a,b,c,d,ox,oy=data[10]
    evidence_need((p,q)==tuple(n*100 for n in SIZES[shape-1]) and min(left,top,right,bottom)>=0)
    evidence_need(all(v in (0,100,-100)for v in (a,b,c,d)) and a*d-b*c==10000)
    evidence_need((p*abs(a)+q*abs(c),p*abs(b)+q*abs(d))==(100*rw,100*rh))
    evidence_need(rx>=left-50 and ry>=top-50 and rx+rw<=w-right+50 and ry+rh<=h-bottom+50)
    def within(s,r):
        return s[0]>=r[0]-62 and s[1]>=r[1]-62 and s[0]+s[2]<=r[0]+r[2]+62 and s[1]+s[3]<=r[1]+r[3]+62
    def clear(x,y):
        return any(min(x[i]+x[i+2],y[i]+y[i+2])-max(x[i],y[i])<=62 for i in (0,1))
    def close(x,y):
        return all(abs(i-j)<=201 for i,j in zip(x,y))
    view=(rx+ox,ry+oy,rw,rh)
    boxes={}
    for k,row in data.items():
        if k in WINDOWS or k==41:continue
        steps,*r=row
        evidence_need(1<=steps<=16 if k in DRAGS else steps==0)
        evidence_need(min(r[2:])>=4399 and within(r,view))
        boxes[k]=r
    for owner,children in [(11,[12,13,14,16,17,18]),(21,[24,25,26,28,29,30,31,32]),(34,[35,36])]:
        evidence_need(all(within(boxes[k],boxes[owner]) for k in children if k in data))
    for i,j in [(12,17),(17,18),(13,14),(13,16),(24,32),(25,26),(25,28),(29,30),(30,31),(22,33),(35,36)]:
        if i in data and j in data:evidence_need(close(boxes[i],boxes[j]))
    evidence_need(all(clear(boxes[i],boxes[j]) for i,j in [(21,22),(21,23),(22,23)]))
    # Verify the production scroll axes even when the window rotates independently.
    for k,horizontal in [(11,shape!=3),(21,shape==2)]:
        dx,dy=boxes[k][2:]
        along=dx if a else dy
        across=dy if a else dx
        length=p if horizontal else (q if k==11 else q-5000)
        evidence_need(abs((along if horizontal else across)-length)<=105)
    return dict(shape=shape,window=[w,h],insets=[left,top,right,bottom],viewport=[p,q],
                taps=sorted(TAPS),drags=sum(data[k][0]for k in DRAGS if k in data),credited=0)

# SS12 records are supplementary. A marker never creates an XCTest result.
from concurrent.futures import ThreadPoolExecutor
def observe(row,log):
    n=row['id']
    group,name=METHODS[n]
    case=re.compile(r"Test Case '-\[(?:FairiesUITests\.)?"+group+" "+name+
                    r"\]' (started|passed|failed)(?: \(([0-9]+(?:\.[0-9]+)?) seconds?\))?\.")
    lines=log.splitlines()
    row.update(lines=len(lines),stdout=digest(log.encode('utf8')))
    live=False
    points=[]
    for i,raw in enumerate(lines,1):
        line=raw.strip()
        if line.startswith('Test Case '):
            seen=case.fullmatch(line)
            need(seen is not None,'other case')
            state=('started','passed','failed').index(seen[1])
            need(not row['events'] if state==0 else live,'unpaired')
            points.append((i,int(round(1000*float(seen[2] or '0')))))
            row['events'].append([n,state])
            live=state==0
            continue
        if line.startswith('SSAX'):
            got=re.fullmatch(r'SSAX ([1-9][0-9]{14}) ([123]) ([123])',line)
            need(live and got and int(got[2])==n and not row['axis'],'display axes')
            row['axis']=[i,int(got[1]),int(got[3])]
            continue
        if line.startswith('SS12 '):
            need(live and len(row['markers'])<29,'outside case')
            result=event(n,line)
            need(result is not None and (not row['markers'] or result[0]==row['markers'][0][1]),'nonce')
            row['markers'].append([i,*result])
        if len(row['errors'])<8 and any(k in line for k in ('error:','XCTFail','XCTAssert')):
            src=re.search(r'FairiesUITests\.swift:([1-9][0-9]{0,4}):',line)
            detail=re.search(r'\bSS12-condition ([123]) (\d{1,2}) ([1-9]\d{0,4})\b',line)
            row['errors'].append([i,int(src[1]) if src else 0,*([int(k)for k in detail.groups()] if detail else [0]*3)])
    if len(points)==2 and not live:
        row['records']=[points[0][0],points[1][0],points[1][1]]

def numeric(row,n):
    need(type(row)is dict and set(row)==set(empty('iPhone',n)) and row['family']=='iPhone' and integer(row['id'],n,n))
    need(row['model']==MODELS['iPhone'][0] and re.fullmatch(r'com\.apple\.CoreSimulator\.SimRuntime\.iOS-26(?:-\d+)+',row['runtime']))
    need(pinned(row['device']) and integer(row['reason'],0,7) and integer(row['phase'],1,9) and
         type(row['clean']) is bool and integer(row['elapsed'],1,GLOBAL_BUDGET*1000) and
         integer(row['exit'],-99,255) and integer(row['lines']) and
         (not row['stdout'] and row['stdout']=='' or pinned(row['stdout'])))
    need(type(row['markers'])is list and len(row['markers'])<=29)
    for raw in row['markers']:
        need(type(raw)is list and len(raw)>=5 and all(type(v)is int for v in raw))
        need(event(n,'SS12 '+' '.join(map(str,raw[1:])))==raw[1:])
    need(len({line[1]for line in row['markers']})<=1)
    axis=row['axis']
    need(type(axis)is list and len(axis)in(0,3) and all(type(v)is int for v in axis))
    if axis:
        need(0<axis[0]<=row['lines'] and axis[2] in (1,2,3)
             and [r[3]for r in row['markers'] if r[0]<axis[0]]==[10,11,12]
             and all(r[0]!=axis[0] and r[1]==axis[1]for r in row['markers']))
    for key,width,limit in [('errors',5,8),('events',2,2)]:
        need(type(row[key])is list and len(row[key])<=limit and all(type(r)is list and len(r)==width and
             all(integer(v) for v in r) for r in row[key]))
    need(all(k==n and state in (0,1,2)for k,state in row['events']))
    for key in ('errors','markers'):
        seq=[r[0]for r in row[key]]
        need(seq==sorted(set(seq)) and all(0<x<=row['lines']for x in seq))
    if row['reason']:
        need(row['native']=='' and row['nativeCounts']==row['records']==[])
    else:
        need(pinned(row['stdout']) and pinned(row['native']) and type(row['nativeCounts'])is list and
             len(row['nativeCounts'])==5 and all(integer(v)for v in row['nativeCounts']) and
             type(row['records'])is list and len(row['records'])==3 and all(integer(v)for v in row['records']))

def prove(row,n):
    numeric(row,n)
    need(row['reason']==0 and row['phase']==9 and row['exit'] in (0,65))
    bad=int(row['exit']==65)
    need(row['nativeCounts']==[row['exit'],1-bad,bad,0,1] and row['events']==[[n,0],[n,1+bad]])
    lo,hi,ms=row['records']
    need(0<lo<hi<=row['lines'] and all(lo<r[0]<hi for r in row['markers']))
    if bad:return {}
    need(row['axis'] and lo<row['axis'][0]<hi)
    need(not row['errors'])
    return validate(n,[r[1:] for r in row['markers']])

def accept(doc,bound):
    need(type(doc)is dict and set(doc)==set(bound)|{'state','xcode','sdk','plan','buildCode','rows','secondsMS',
          'failLine','boot','cleanup','compile'} and pack({k:doc[k]for k in bound})==pack(bound))
    need(integer(doc['state']) and doc['state'] in (1,2,4) and integer(doc['buildCode'],-99,255) and
          integer(doc['secondsMS'],1,GLOBAL_BUDGET*1000+30000) and type(doc['cleanup'])is bool)
    need(type(doc['boot'])is list and len(doc['boot'])==2 and integer(doc['boot'][0],0,4) and
         integer(doc['boot'][1],0,GLOBAL_BUDGET*1000) and (doc['plan']=='' or pinned(doc['plan'])))
    need(type(doc['failLine'])is list and len(doc['failLine'])<=8 and all(integer(v,0,99999)for v in doc['failLine']))
    need(type(doc['rows'])is list and len(doc['rows'])<=3 and all(re.fullmatch(r'(?:26(?:\.\d+){0,2})?',doc[k])for k in ('sdk','xcode')))
    for row,(_,n)in zip(doc['rows'],CASES):
        numeric(row,n)
    diag=doc['compile']
    need(type(diag)is list and len(diag)==5 and all(type(v)is int and 0<=v<=2**53 for v in diag))
    reason,ms,jobs,units,peak=diag
    need(reason<=5 and jobs<=999 and units<=1000000 and ms<=GLOBAL_BUDGET*1000+30000)
    if reason==0:need(diag==[0]*5)
    else:need(ms>0)
    if reason<5:
        need(doc['state']==2 and not doc['rows'] and doc['plan']=='')
        if reason<=2:need(doc['buildCode']==-1 and not doc['failLine'])
        elif reason==3:need(doc['buildCode']!=0)
        else:need(doc['buildCode']==0 and not doc['failLine'])
    else:need(pinned(doc['plan']) and doc['buildCode']==0 and not doc['failLine'])
    if doc['state']==2:return
    need(doc['cleanup'] and doc['boot'][0]==1 and doc['boot'][1]>0 and doc['buildCode']==0 and
         pinned(doc['plan']) and not doc['failLine'] and doc['xcode'] and doc['sdk'] and len(doc['rows'])==3)
    bad=False
    unique=[set()for _ in range(3)]
    need(len({(r['device'],r['model'],r['runtime']) for r in doc['rows']})==1,'simulator identity')
    sizes=set()
    for row,(_,n)in zip(doc['rows'],CASES):
        need(row['clean'])
        if not row['reason']:
            evidence=prove(row,n)
            if evidence:sizes.add(tuple(evidence['window']))
        if row['exit'] or row['reason']:bad=True
        for value,pool in zip([row['stdout'],row['native'],row['markers'][0][1] if row['markers']else 0],unique):
            if value:
                need(value not in pool,'duplicate run observation')
                pool.add(value)
    need(len(sizes)<=1 and doc['state']==(4 if bad else 1))

def warm(doc,device):
    clock=time.monotonic_ns()
    status=1
    try:sim('bootstatus',device,'-b',timeout=550)
    except subprocess.TimeoutExpired:status=2
    except subprocess.CalledProcessError:status=3
    except Exception:status=4
    finally:doc['boot']=[status,max(1,(time.monotonic_ns()-clock)//1000000)]
    return status==1

def run(doc,project):
    global ACTIVE
    doc['xcode'],doc['sdk']=select_developer()
    require_metal(component)
    ACTIVE=1
    unit=owned('iPhone',set())
    device,tag,kind,runtime,model=unit
    try:
        need(not any(scratch.rglob('*.xctestrun')) and not (scratch/'DerivedData').exists())
        with ThreadPoolExecutor(max_workers=1) as workers:
            ready=workers.submit(warm,doc,device)
            plan=compile_once(doc,project,device)
            need(ready.result(),'simulator launch failed')
        check_created(sim,device,tag,kind,runtime,booted=True)
        for index,(family,n) in enumerate(CASES):
            row=empty(family,n)
            row.update(model=model,runtime=runtime,device=digest(device.encode()),phase=1)
            before=time.monotonic()
            try:
                maximum=min(1040,max(240,int(end-time.monotonic()-180-(2-index)*650)))
                one(row,unit,project,plan,maximum)
            except subprocess.TimeoutExpired:incomplete(row,1)
            except (KeyError,ValueError,TypeError,AssertionError):incomplete(row,2)
            except subprocess.CalledProcessError:incomplete(row,3)
            except Exception:incomplete(row,4)
            row['elapsed']=max(1,int((time.monotonic()-before)*1000))
            try:
                if not row['reason']:prove(row,n)
            except Exception:incomplete(row,6)
            try:numeric(row,n)
            except Exception:
                row=empty(family,n)
                row.update(model=model,runtime=runtime,device=digest(device.encode()),phase=1,elapsed=1)
                incomplete(row,7)
            doc['rows'].append(row)
        need(_test_plan(scratch)==plan)
    finally:
        release(unit)
        doc['cleanup']=True
        for row in doc['rows']:row['clean']=True
    doc['state']=1 if all(r['exit']==0 and not r['reason']for r in doc['rows'])else 4

def main():
    global end,scratch
    start=time.monotonic()
    end=start+GLOBAL_BUDGET
    e=os.environ
    guard(e)
    need(platform.system()=='Darwin' and platform.machine()=='arm64' and sys.argv[1:]==[])
    project,cfg,driver=inventory(ROOT)
    bound=identity(e['GITHUB_SHA'],int(e['GITHUB_RUN_ID']),cfg,driver)
    doc=dict(bound,state=0,xcode='',sdk='',plan='',buildCode=-1,compile=[0]*5,rows=[],secondsMS=0,failLine=[],boot=[0,0],cleanup=False)
    output=Path(e['RUNNER_TEMP']).resolve(strict=True)/'shortdock-arm.json'
    need(not output.exists() and not output.is_symlink())
    try:
        with tempfile.TemporaryDirectory(prefix='shortdock-') as td:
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
