"""Disposable simulator controls. Raw output stays inside each invocation's process."""
from __future__ import annotations
import contextlib,hashlib,io,json,os,platform,plistlib,re,signal,subprocess,sys,tempfile,time,uuid
from pathlib import Path
from collections import Counter
ROOT=Path(__file__).resolve().parent
CONFIG='0cbf1e163dfb2596d969382e4791c4fe924c61e98ddc61c2df9231417ea3c96d'
PREFIX='a5a793a764429cf4c4f62defa61bec6283c6a534fc603a06ba7bb922b627d339'
BRANCH='ci/engine-surface-dock-1313'
FLOW='.github/workflows/surface-dock-1313.yml'
JOB='surface'
TITLE='Story dock interaction Intel 1.3.13'
VERSION='1.3.13'
ENGINE='2de4e0850289e5e34ed70666d04cae56c1e652bf'
NEUTRAL='93c7ca79f0b778709933bc540b5049eef1f01fc0069261e9da81d556f539cd9e'
TARGET='FairiesUITests'
TARGETS={'iPhone': [364], 'iPad': [364]}
METHODS={364: ('Surface13Tests', 'testStoryDockCycle')}
CASES=[('iPhone', 364), ('iPad', 364)]
SURFACE={'index': 364, 'route': 'r8.09.06.001', 'control': 'expand-dock', 'owner': 'OutsideControls', 'ruleDigest': '61569f7bad23f78d31d8d1975a6fd11751741c7fd43ab409e47cb8cc0c706216', 'legacyMap': '3adfff63bcedf2f505b07dc37f85eef103e2587370d0ee8014468950c17b1c75', 'book': 'c38c10ed52d6883e29520204344270be0773699490b00e28c5a004a0a2d2d51c', 'mapping': '5fb186198cd719f939e8322b7eb30f67ade2516f925693316ec3a03bc756ae26', 'originSuite': '17eff4377163718ab8a7b3f6c5ef0c51cadc36530336a5aedfc5beb5325d997f', 'projection': '81865a8b6cab8c8cc5cd7c8aab686b95fd04e9c65f098a52720748868f906871', 'source': '60c164e12b24576cfcf0b7dbc2d67ffc8c154f155b56ecee18422053b384122e', 'ui': '1aaf3547bad34146b5e6a25af20a30fcca21b5855710562cffaaf1d7c2586248', 'layers': {'Sources/Demo.swift': ['70f9f5018ac72f4ba29cfe5415fc83b35ec2a59fd0353be90dfa7cd9b5c26acf', 'b62ad7bb5ae55591c013da872a3161b755bc60d972b1b0b945ae45f197407439'], 'Sources/FairiesApp.swift': ['668d0ac690d8178f9f404b47b7ba3d86789c2012cd117c4f1bcd5db9c3f4d6f9', 'f139bc805783af8e56af025a64501e4ac522fc14aad38fd293ccd8716b5f5742'], 'Sources/Shelf.swift': ['7f85502efc698c00b30b44075621f7625dfbf6950ea39d8784f39caf1252c9b5', 'f8cf73d6a7bc50bf69621042fa3d8acdee41ac8ee6a389a2ebf7c648d817aaf6'], 'Sources/SimulatorChecks.swift': ['291ff66f531646c6a7874f1f26ae58eafc96fa6fa8cbb80a063ba8fc94ca01a7', '41b2417d55393ab873e360a906b76d845eedb4ae9493badec4280501a504fdd7'], 'Fairies.xcodeproj/xcshareddata/xcschemes/Fairies.xcscheme': ['bd971ecad10e202859f6f35f63339c4a20f9a679ce61871d628ef0a26f64096d', '327d032bfb0d52c3aac6bebf0a229c077666d6200e034af868f96249dbd64264'], 'Fairies.xcodeproj/xcshareddata/xcschemes/FairiesChecks.xcscheme': ['64a208e413defe7b2abeb3c62887bbefd6d7d65bdc56d9fa453674bfd3c9a8ce', '5506067408b959486064e8b1abed5b1f63f9e74dd4789653c41d52818993ad5b']}}
MODELS={'iPhone': ('iPhone 17 Pro',), 'iPad': ('iPad Pro 11-inch (M5)', 'iPad Pro 11-inch (M4)', 'iPad Pro 13-inch (M5)', 'iPad Pro 13-inch (M4)')}
ACTIVE=None
SLOTS=(1650,1650)
GLOBAL_BUDGET=5400
FINGER='[a-f0-9]{64}'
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
    config=files.pop(FLOW);script=files.pop('surface.py')
    token=digest(script).encode()
    need(config.count(token)==1 and digest(config.replace(token,b'@@DRIVER@@'))==CONFIG,'workflow changed')
    need(digest(pack({k:digest(v)for k,v in files.items()}))==PREFIX,'manifest')
    meta=json.loads(files.pop('surface.json'))
    project={k[8:]:v for k,v in files.items() if k.startswith('neutral/')}
    need(len(project)==115 and meta['files']=={k:digest(v) for k,v in project.items()}
         and meta['engine']==ENGINE and meta['release']==NEUTRAL and meta['targets']==TARGETS
         and meta['version']==VERSION and meta['build']==18 and meta['surface']==SURFACE and pack(meta['cases'])==pack(CASES)
         and pack(meta['methods'])==pack(METHODS) and meta['branch']==BRANCH and meta['flow']==FLOW)
    return project,digest(config),digest(script)

def identity(sha,run,cfg,driver):
    return dict(schema=1,origin='github',branch=BRANCH,workflow=FLOW,commit=sha,run=run,attempt=1,
                version=VERSION,build=18,app=ENGINE,release=NEUTRAL,driver=driver,config=cfg,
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
        if line.startswith('S13V'):
            need(live and len(row['markers'])<52,'isolated method')
            tokenized=re.fullmatch(r'S13V ([1-9][0-9]{14})((?: (?:0|[1-9][0-9]{0,6})){8})',line)
            need(tokenized is not None,'syntax')
            if nonce is None:nonce=tokenized[1]
            need(nonce==tokenized[1],'session mismatch')
            row['markers'].append([i,*map(int,tokenized[2].split())])
        if len(row['errors'])<8 and any(k in line for k in ('error:','XCTFail','XCTAssert')):
            info=re.search(r'\bS13-condition ([1-4]) (-1|[0-9]|1[0-2]) ([1-9][0-9]{0,4})\b',line)
            source=re.search(r'FairiesUITests\.swift:([1-9][0-9]{0,4}):',line)
            row['errors'].append([i,int(source[1]) if source else 0,*([int(info[1]),int(info[2])+1,int(info[3]),0] if info else [0]*4)])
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
    for key,width,lim in (('markers',9,52),('events',2,2),('errors',6,8)):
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
    need(ms>0 and (ms<=r["elapsed"]+2000))
    return check_trace(visible,ms)

def check_trace(visible,ms):
    need(len(visible)==52 and [(x[0],x[1])for x in visible]==[(visit,k)for visit in range(1,5)for k in range(13)],'visits')
    need([x[2]for x in visible]==sorted(x[2]for x in visible) and 0<visible[-1][2]<=ms+1000,'timer')
    need(len({visible[i][3]for i in range(0,52,13)})==4,'profile reset')
    need(all(1<=x[3]<=1048576 if x[1]==0 else x[3]==0 for x in visible),'shape fields')
    def inside(a,b):
        x,y,w,h=a;left,top,width,height=b
        return (x+61>=left and y+61>=top and x+w<=left+width+61 and y+h<=top+height+61)
    def close(a,b):return all(abs(i-j)<=201 for i,j in zip(a,b))
    bounds=[]
    for k in range(4):
        visit=visible[k*13:(k+1)*13]
        rc=[x[4:]for x in visit]
        w,v=rc[:2]
        need(w[2]>w[3]>0 and inside(v,w) and v[2]>0 and v[3]>0,'window')
        need(all(close(w,visible[z][4:]) for z in range(0,52,13)),'different windows')
        if k<2:
            need(v[2]>=w[2]*0.73 and v[3]>=w[3]*0.70 and v[2]>v[3],'natural size')
        else:
            expected=(36400,36400) if k==2 else (74000,29600)
            need(all(abs(a-b)<=51 for a,b in zip(v[2:],expected)),'probe shape')
        need(all(min(r[2:])>=4399 and inside(r,v)for r in rc[2:]),'contact or clipping')
        need(all(rc[j]==rc[j+1]for j in (2,4,6,8,10)),'tap pair')
        need(close(rc[4],rc[6]) and close(rc[4],rc[12]),'slot moved')
        if k==2:need(rc[4][0]+rc[4][2] >= v[0]+v[2]-2400,'square edge')
        if k==3:need(abs((rc[4][0]+rc[4][2]/2)-(v[0]+v[2]/2))>0.25*v[2],'wide edge')
        need(0<visit[6][2]-visit[4][2]<6000 and visit[12][2]>visit[10][2],'six second menu window')
        bounds.append([v,rc[4],visit[6][2]-visit[4][2]])
    need(close(bounds[0][0],bounds[1][0])and close(bounds[0][1],bounds[1][1]),'reset drift')
    return dict(bounds=bounds,transitions=visible)

def accept(doc,bound):
    need(type(doc.get("rows"))is list)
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
    tag='Surface-'+str(uuid.uuid4())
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
    rc,log=execute_test(args,project,budget(960,240))
    doc['buildCode']=rc
    if rc:
        doc['failLine']=[int(n)for n in re.findall(rb'\.swift:([0-9]{1,5}):[0-9]+: error:',log)][:8]
        raise ValueError('build')
    plan=_test_plan(scratch)
    need(plan[0].stat().st_nlink==1)
    doc['plan']=plan[1]
    return plan

def one(row,unit,project,plan,maximum):
    global ACTIVE
    family,m=row['family'],row['id']
    ACTIVE=m
    device,tag,kind,runtime,model=unit
    row.update(model=model,runtime=runtime,device=digest(device.encode()),phase=2)
    sim('bootstatus',device,'-b',timeout=285)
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
            budget(10,235)
            unit=owned(f,known)
            if plan is None:
                need(index==0,'single build')
                plan=compile_once(doc,project,unit[0])
            remaining=len(CASES)-index-1
            maximum=min(SLOTS[index],max(210,int(end-time.monotonic()-140-remaining*680)))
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
    output=Path(e['RUNNER_TEMP']).resolve(strict=True)/'surface-arm.json'
    need(not output.exists() and not output.is_symlink())
    try:
        with tempfile.TemporaryDirectory(prefix='surface-') as td:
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
