"""Manual iPhone simulator checks. Numeric observations only. Never send logs, frames or app data."""
from __future__ import annotations
import hashlib,json,os,platform,plistlib,re,signal,subprocess,sys,tempfile,time,uuid
from collections import Counter
from pathlib import Path
BRANCH='ci/engine-r9-phone6-serial-1322'
METHODS=('testIntervalDirectionHelpAndPreviewVisibility', 'testGenericFormEndpointsAndIndependentGainValues', 'testGenericDirectVoicePitchRoundTripAndTitle')
SEGMENTS={'six': (3,)}
STEPS=((403, 404, 405, 406, 408, 410, 411, 412, 414, 415, 416, 417, 418, 419, 420, 421, 422, 424), (501, 507, 510, 513, 516), (605, 606, 607, 608, 609))
ENGINE='0591898239d7a43a345bc9c7e4675aec5f9044fd'
NEUTRAL='fb49ccc3a89e9e69ac0ba1695c6d11951056f38d6702cbd2b2d194b9de6bac0f'
CONFIG='e8f51a93eab9418324971a10195abd5b91c5d38a20a2c54c00206ee0b17a1bb2'
INPUTS='c14808a40b51512b38eb892ec1a0d74599b56bc481c7efb6a41869cec21360e7'
VERSION='1.3.22'
MODEL='iPhone 17 Pro'
MODELS={'iPhone':(MODEL,)}
TARGET='FairiesUITests'
BATCHES=((4,), (5,), (6,))
FLOW='.github/workflows/r9-phone6-serial-1322.yml'
GROUPS=[[METHODS[o-4] for o in batch] for batch in BATCHES]
ROOT=Path(__file__).resolve().parent
ORDINALS=(4,5,6)
SM=(405, 406, 410, 414, 416, 417, 418, 420, 421, 422, 424)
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
            "-only-testing:"+TARGET+"/IndependentControls9",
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
    return row.get("state")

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

def phone_test(device,scratch,group,registered):
    need(type(group) is int and group==3,"unknown controls group")
    need(_test_plan(scratch)==registered,"test plan changed")
    plan,_=registered
    base=invocation(device,scratch)
    destination=base[base.index("-destination")+1]
    bundle=scratch/("controls-"+str(group)+"-UI.xcresult")
    need(not bundle.exists(),"reused result path")
    selectors=["-only-testing:"+TARGET+"/IndependentControls9"+"/"+name for name in GROUPS[group-1]]
    return ["xcodebuild","test-without-building","-xctestrun",str(plan),
            "-destination",destination,"-destination-timeout","180",
            "-parallel-testing-enabled","NO",*selectors,"-resultBundlePath",str(bundle)]

def pack(o):return json.dumps(o,sort_keys=True,separators=(',',':'),allow_nan=False).encode()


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
    runner=raw.pop('r9.py');cfg=raw.pop(FLOW)
    token=digest(runner).encode()
    need(cfg.count(token)==1 and digest(cfg.replace(token,b'@@DRIVER@@'))==CONFIG,'configuration changed')
    need(digest(pack({k:digest(v) for k,v in raw.items()}))==INPUTS,'engine inputs')
    meta=json.loads(raw.pop('r9.json'))
    proj={k[8:]:v for k,v in raw.items() if k.startswith('neutral/')}
    need(meta['branch']==BRANCH and pack(meta['batches'])==pack(BATCHES) and meta['files']=={k:digest(v) for k,v in proj.items()} and len(proj)==115 and
         meta['engine']==ENGINE and meta['neutral']==NEUTRAL and meta['version']==VERSION and
         meta['methods']==list(METHODS) and pack(meta['ordinals'])==pack(ORDINALS) and pack(meta['segments'])==pack(SEGMENTS)
         and pack(meta['steps'])==pack(STEPS) and pack(meta['sm'])==pack(SM) and meta['build']=='27' and meta['family']=='iPhone','unexpected plan')
    return proj,digest(cfg),digest(runner)

def integer(n,lo=0,hi=10**9):return type(n)is int and lo<=n<=hi

GATES=('clip','origin','destination','direction','inactive','moved-window','moved-container',
       'moved-owner','moved-track','moved-start','moved-end','owner','visible','sample','invalid')
TITLES=('launch','foreground','proxy','button','owner','frames','ready')
ERRORS=('timed out','not hittable','launch failed','testing failed','unable to boot','did not respond',
        'lost connection','failed to launch','compiler error','assertion failed','form unreachable',
        'failed to get matching snapshots','incomplete or coupled inspector values')
def row(n):
    return dict(id=n,events=[],markers=[],tokens=[],trace=[],errors=[],issues=[],sweep=[],invalid=False,
                code=-1,counts=[],xc=0,log='',durationMS=0,reason=0)

def observe(record,b):
    n=record['id'];method=METHODS[n-1];ordinal=ORDINALS[n-1]
    record['log']=digest(b)
    tokens={}
    for pos,raw in enumerate(b.decode('utf-8','replace').splitlines(),1):
        line=raw.strip()
        if line.startswith("Test Case "):
            hit=re.fullmatch(r"Test Case '-\[FairiesUITests\.IndependentControls9 (test[A-Za-z0-9_]+)\]' (started|passed|failed|skipped)(?: \([0-9.]+ seconds?\))?\.",line)
            if not hit or hit[1]!=method or len(record['events'])>=2:record['invalid']=True
            else:record['events'].append([pos,('started','passed','failed','skipped').index(hit[2])])
        if line.startswith(('NT1','SM1')):
            hit=re.fullmatch(r'(NT1|SM1) ([1-9][0-9]{15}) (?:([4-6]) )?([0-9]{1,3}) (begin|before|action|result|held|end)',line)
            if not hit or len(record['events'])!=1 or len(record['markers'])>=3*len(STEPS[n-1])+4:
                record['invalid']=True
                continue
            kind=int(hit[1]=='SM1')
            if (hit[3]!=('4' if kind else None) or (kind and ordinal!=4) or
                tokens.setdefault(kind,hit[2])!=hit[2]):record['invalid']=True
            phase=('begin','before','action','result','held','end').index(hit[5])
            record['markers'].append([pos,kind,int(hit[4]),phase])
        # No raw AX labels, entered values, screenshot data or strings are exported.
        # Keep only bounded numbers or allowlisted enumerations from this method's log.
        obs=None
        if line.startswith('CTRL9 '):
            if (v:=re.fullmatch(r'CTRL9 title-([01])-(launch|foreground|proxy|button|owner|frames|ready)',line)):
                obs=[1,int(v[1]),TITLES.index(v[2]),0,0]
            elif (v:=re.fullmatch(r'CTRL9 (query|flip|verified)-([1-9][0-9]{0,3})',line)):
                obs=[2,int(v[2]),('query','flip','verified').index(v[1]),0,0]
            elif (v:=re.fullmatch(r'CTRL9 form-([1-9][0-9]{0,3})-([0-9]|1[0-4])-([01])-([01])',line)):
                obs=[3,*map(int,v.groups())]
            elif (v:=re.fullmatch(r'CTRL9 sweep-([4-6][0-9]{2})-(23|38|62|80|90)-([123])',line)) and int(v[1]) in STEPS[n-1]:
                obs=[4,*map(int,v.groups()),0]
            elif (v:=re.fullmatch(r'CTRL9 missing-([1-9][0-9]{0,3})-([0-4])-([0-9]{1,4})',line)) and int(v[3])<=4095:
                obs=[6,*map(int,v.groups()),0]
            elif n==3 and (v:=re.fullmatch(r'CTRL9 pitch-([1-7])',line)):
                obs=[8,int(v[1]),0,0,0]
            elif n==3 and (v:=re.fullmatch(r'CTRL9 bar-(1315|1325|1328|1330|1336|1339|1341)-([0-9]{1,2})-([0-9]{1,5})',line)):
                if int(v[2])<=63 and int(v[3])<=65535:
                    obs=[7,*map(int,v.groups()),0]
        if 'error:' in line:
            hit=re.search(r'FairiesUITests\.swift:([0-9]{1,5})',line)
            caller=re.search(r'\bline=([0-9]{1,5})\b',line)
            gate=re.search(r'\bgate=([a-z-]{2,24})\b',line)
            key=0 if not gate else GATES.index(gate[1])+1 if gate[1] in GATES else 99
            if len(record['errors'])<20:record['errors'].append([pos,int(hit[1]) if hit else 0,int(caller[1]) if caller else 0,key])
            if (v:=re.search(r'\bR9G1 ((?:-?[0-9]{1,5},){13}-?[0-9]{1,5})(?![0-9,])',line)) and len(record['sweep'])<4:
                record['sweep'].append([pos,*map(int,v[1].split(','))])
            if (v:=re.search(r'\bdrags=(\d{1,2}) down=(true|false) drift=(\d{1,2})\b',line)):
                obs=[5,int(v[1]),int(v[2]=='true'),int(v[3]),key]
        if obs is not None:
            record['trace'].append([pos,*obs]);del record['trace'][:-96]
        for k,tag in enumerate(ERRORS,1):
            if tag in line.lower() and not any(x[1]==k for x in record['issues']):record['issues'].append([pos,k])
    record['tokens']=[digest(tokens[k].encode()) for k in sorted(tokens)]

def numeric(r,n):
    need(type(r)is dict and set(r)==set(row(n)) and integer(r['id'],1,3) and r['id']==n
         and type(r['invalid'])is bool and integer(r['code'],-99,255) and integer(r['xc'],0,2)
         and integer(r['durationMS'],0,2000000) and integer(r['reason'],0,6)
         and (r['log']=='' or re.fullmatch(FINGER,r['log'])),'row identity')
    for key,width,bound in [('events',2,2),('markers',4,3*len(STEPS[n-1])+4),('issues',2,len(ERRORS)),
                            ('errors',4,20),('trace',6,96),('sweep',15,4)]:
        entries=r[key]
        need(type(entries)is list and len(entries)<=bound and
             all(type(item)is list and len(item)==width and all(integer(z,-99999 if key=='sweep' else 0) for z in item)
                 and item[0]>0 for item in entries) and
             [x[0] for x in entries]==sorted(set(x[0] for x in entries)),'numeric diagnostics')
    need(type(r['tokens'])is list and len(r['tokens'])<=1+int(n==1) and
         all(re.fullmatch(FINGER,x) for x in r['tokens']),'trace identities')
    need(type(r['counts'])is list and len(r['counts']) in (0,4) and all(integer(x,-1,100) for x in r['counts']),'counters')
    need(all(k<=3 for _,k in r['events']) and all(1<=x[1]<=len(ERRORS) for x in r['issues'])
         and all(1<=x[1]<=5 or
              (n==3 and x[1]==8 and 1<=x[2]<=7 and x[3:]==[0,0,0]) or
              (n==3 and x[1]==7 and x[2] in (1315,1325,1328,1330,1336,1339,1341)
               and 0<=x[3]<=63 and 0<=x[4]<=65535 and x[5]==0) or (x[1]==6 and 1<=x[2]<=9999 and 0<=x[3]<=4 and 0<=x[4]<=4095 and x[5]==0) for x in r['trace']),'numeric order')

def expected(n):
    ordinal=ORDINALS[n-1]
    seq=[[0,ordinal,0]]
    if n==1:seq.append([1,0,0])
    for site in STEPS[n-1]:
        seq.extend([[int(site in SM),site,k] for k in (1,2,3)])
    if n==1:seq.append([1,0,5])
    return seq+[[0,ordinal,5]]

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
    seq=[x[1:] for x in r['markers']]
    if not failed:
        need(not r['errors'] and all(x[1]!=6 for x in r['trace']) and len(set(r['tokens']))==1+int(n==1),'missing markers')
        # SM1 may report a held selection. It never contributes an NT1 action.
        clean=[[k,site,1 if (k,site,phase)==(1,416,4) else phase] for k,site,phase in seq]
        need(clean==expected(n),'transition order')
    need(all(k in (0,1) and (site in STEPS[n-1] and k==int(site in SM) or
             (k==0 and site==ORDINALS[n-1]) or (n==1 and k==1 and site==0))
             and 0<=phase<=5 for k,site,phase in seq),'foreign evidence')
    return [] if failed else [[site,phase] for kind,site,phase in seq if kind==0 and phase in (1,2,3)]


def phase(doc,n):
    mark=[n,int((time.monotonic()-start)*1000)]
    doc['timeline'].append(mark)
    print('R9STEP',*mark,flush=True)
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


# One native summary per independent batch. Never infer a batch total from printed events.
MAX_SECONDS=(1160,1200,1980)
GLOBAL_BUDGET=2800
FLOW_TITLE='Phone voice reopen serial 1.3.22'
def guard(e):
    branch='refs/heads/'+BRANCH
    need(e['GITHUB_EVENT_NAME']=='push' and e['GITHUB_REF']==branch and
         e['GITHUB_REF_TYPE']=='branch' and e['GITHUB_ACTIONS']=='true' and e['GITHUB_RUN_ATTEMPT']=='1' and
         e['GITHUB_JOB']=='iphone' and e['RUNNER_ARCH']=='X64' and e['RUNNER_OS']=='macOS' and
         e['GITHUB_WORKFLOW']==FLOW_TITLE and e['GITHUB_WORKFLOW_REF']==e['GITHUB_REPOSITORY']+'/'+FLOW+'@'+branch and
         e['GITHUB_WORKFLOW_SHA']==e['GITHUB_SHA'] and re.fullmatch('[0-9a-f]{40}',e['GITHUB_SHA']) and
         re.fullmatch('[1-9][0-9]{4,19}',e['GITHUB_RUN_ID']) and e['R9_EVENT_CREATED']=='true' and
         e['R9_GROUP']=='six' and Path(e['GITHUB_WORKSPACE']).resolve(strict=True)==ROOT,'scope')
    event=json.loads(Path(e['GITHUB_EVENT_PATH']).read_bytes())
    need(event['created'] is True and event['before']=='0'*40 and event['after']==e['GITHUB_SHA'] and
         event['ref']==branch and event['deleted'] is False and event['forced'] is False and
         event['repository']['full_name']==e['GITHUB_REPOSITORY'],'not a first creation')
    return e['R9_GROUP']

def identity(mode,commit,run,cfg,driver):
    return dict(schema=1,branch=BRANCH,version=VERSION,number=27,engine=ENGINE,neutral=NEUTRAL,
                inputs=INPUTS,origin='github',workflow=FLOW,mode=mode,selected=list(SEGMENTS[mode]),family='iPhone',
                commit=commit,run=run,attempt=1,config=cfg,driver=driver,admitted=0)

def report(doc,final=False):
    data=pack(dict(receipt=doc,digest=digest(pack(doc))))+b'\n'
    need(len(data)<65536,'oversize')
    tmp=OUTPUT.with_name(OUTPUT.name+'.'+str(os.getpid()))
    with tmp.open('xb') as f:f.write(data)
    tmp.replace(OUTPUT)
    if final:print('ARMRECEIPT '+data.decode('ascii').strip(),flush=True)

def newbatch(index):
    return dict(index=index,ordinals=list(BATCHES[index-1]),code=-1,reason=0,limit=0,elapsed=0,
                log='',counts=[],cases=[],events=[],rows=[],progress=[],hint6=[])

def ordinals_in_output(b):
    events=[];previous=None;chunks=[]
    for line in b.splitlines(keepends=True):
        clean=line.strip()
        if clean.startswith(b'Test Case '):
            hit=re.fullmatch(rb"Test Case '-\[FairiesUITests\.IndependentControls9 (test[A-Za-z0-9_]+)\]' (started|passed|failed|skipped)(?: \(([0-9.]+) seconds?\))?\.",clean)
            need(hit is not None,'foreign event')
            ordinal=ORDINALS[METHODS.index(hit[1].decode())]
            sign=(b'started',b'passed',b'failed',b'skipped').index(hit[2])
            events.append([ordinal,sign])
            if not sign:
                need(previous is None,'parallel cases')
                previous=ordinal; chunk=[line]
            else:
                need(ordinal==previous and sign in (1,2),'case boundaries')
                chunk.append(line)
                ms=round(float(hit[3])*1000) if hit[3] else 0
                chunks.append((ordinal,sign,b''.join(chunk),ms))
                previous=None
        elif previous is not None:chunk.append(line)
        else:need(not clean.startswith((b'SM1',b'NT1')),'orphan marker')
    need(previous is None,'missing terminal')
    return events,chunks

def progress(output):
    values=[]
    for name,state in re.findall(rb"Test Case '-\[FairiesUITests\.IndependentControls9 (test[A-Za-z0-9_]+)\]' (started|passed|failed|skipped)",output):
        if name.decode() in METHODS and len(values)<8:
            values.append([ORDINALS[METHODS.index(name.decode())],(b'started',b'passed',b'failed',b'skipped').index(state)])
    return values

def native_result(batch,summary,details,device,runtime):
    expected=batch['ordinals']
    counts=[summary[k] for k in ('passedTests','failedTests','skippedTests','totalTestCount')]
    p,f,s,n=counts
    need(all(integer(x,0,len(expected))for x in counts) and s==0 and p+f==n==len(expected) and
         batch['code']==(65 if f else 0) and summary['result']==('Failed' if f else 'Passed'),'batch summary')
    entry,=summary['devicesAndConfigurations']
    machine=entry['device']
    need(matches_device(machine,device,runtime),'foreign simulator')
    for target in (entry,summary):
        need(pack([target[k] for k in ('passedTests','failedTests','skippedTests','expectedFailures')])==pack([p,f,0,0]),'counts')
    if 'devices' in details:
        actual,=details['devices']
        need(matches_device(actual,device,runtime) and actual['osVersion']==machine['osVersion'],'second simulator')
    cases=[]
    for record in (summary,entry,details):
        need(not any(record.get(k)for k in ('errors','crashes','testErrors')),'other failure')
        if not f:need(not record.get('testFailures') and not record.get('failures'),'unexpected failure')
    def visit(node):
        if node.get('nodeType')=='Test Case':
            name=node['name'].rsplit('/',1)[-1].removesuffix('()')
            need(node['result'] in ('Passed','Failed'),'unexpected status')
            cases.append([ORDINALS[METHODS.index(name)],1 if node['result']=='Passed' else 2])
        if not f:need(node.get('nodeType')!='Failure Message' and node.get('result')!='Failed','failure')
        need(node.get('result') not in ('Skipped','Expected Failure'),'skip')
        for child in node.get('children',[]):visit(child)
    for node in details['testNodes']:visit(node)
    need(sorted(i for i,_ in cases)==sorted(expected) and sum(s==2 for _,s in cases)==f,'selector set')
    return counts,cases

def record(batch,out,summary,details,device,runtime):
    counts,cases=native_result(batch,summary,details,device,runtime)
    events,chunks=ordinals_in_output(out)
    need(sorted([[o,t] for o,t,_,_ in chunks])==sorted(cases),'xcresult disagreement')
    rows=[]
    for ordinal,sign,data,ms in chunks:
        n=ORDINALS.index(ordinal)+1
        r=row(n)
        observe(r,data)
        r.update(xc=sign,durationMS=ms,code=batch['code'],counts=counts)
        prove(r,n)
        rows.append(r)
    batch.update(counts=counts,cases=cases,events=events,rows=rows)

def hint6_valid(v):
    # This is a non-scoring position hint, never a source of actions or test results.
    if v==[]:return True
    if not (type(v)is list and len(v)==15 and all(integer(k,0,999999) for k in v)):return False
    count,last,site,stage,at,kind,a,b,c,d,err,line,caller,gate,issue=v
    if count>len(expected(3)) or [0,site,stage]!=(expected(3)[count-1] if count else [0,0,0]):return False
    if not (bool(count)==bool(last) and bool(kind)==bool(at) and issue<=len(ERRORS)
            and max(line,caller)<=99999 and (gate<=len(GATES) or gate==99)
            and (err or not(line or caller or gate))):return False
    return ((kind==0 and a==b==c==d==0) or
            (kind==1 and a<=1 and b<len(TITLES) and not(c or d)) or
            (kind==2 and 1<=a<=9999 and b<=2 and not(c or d)) or
            (kind==4 and a in STEPS[2] and b in (23,38,62,80,90) and 1<=c<=3 and not d) or
            (kind==6 and 1<=a<=9999 and b<=4 and c<=4095 and not d) or
            (kind==8 and 1<=a<=7 and b==c==d==0) or
            (kind==7 and a in (1315,1325,1328,1330,1336,1339,1341) and b<=63 and c<=65535 and not d))

def timeout_hint6(out):
    try:
        case=("Test Case '-[FairiesUITests.IndependentControls9 "+METHODS[2]+"]' started.").encode()
        lines=out.splitlines()
        starts=[i for i,t in enumerate(lines)if t.strip().startswith(b'Test Case ')]
        if len(starts)!=1 or lines[starts[0]].strip()!=case:return []
        r=row(3)
        observe(r,b'\n'.join(lines[starts[0]:]))
        numeric(r,3)
        seq=r['markers']
        if r['invalid'] or r['events']!=[[1,0]] or [v[1:]for v in seq]!=expected(3)[:len(seq)]:return []
        tail=seq[-1] if seq else [0]*4
        trace=r['trace'][-1] if r['trace'] else [0]*6
        error=r['errors'][-1] if r['errors'] else [0]*4
        issue=r['issues'][-1][1] if r['issues'] else 0
        hint=[len(seq),tail[0],tail[2],tail[3],*trace,*error,issue]
        return hint if hint6_valid(hint) else []
    except Exception:
        return []

def batch_ok(b,index):
    need(hint6_valid(b['hint6']) and (b['hint6']==[] or
         (index==3 and b['reason']==1 and b['progress']==[[6,0]])),'timeout-only evidence')
    need(set(b)==set(newbatch(index)) and pack(b['ordinals'])==pack(BATCHES[index-1]) and
         integer(b['index'],index,index) and integer(b['reason'],0,5) and integer(b['limit'],0,MAX_SECONDS[index-1])
         and integer(b['elapsed'],0,GLOBAL_BUDGET*1000) and integer(b['code'],-99,255)
         and (b['log']=='' or re.fullmatch(FINGER,b['log'])) and len(b['progress'])<=8
         and all(o in b['ordinals'] and integer(o,4,6) and integer(k,0,3) for o,k in b['progress']),'batch identity')
    if b['reason']:
        need((b['reason']==5 and b['limit']<60 and b['code']==-1 and b['elapsed']==0 and not b['log'] and not b['progress']) or
             (b['reason']!=5 and b['limit']>=60 and b['log'] and ((b['reason']==1 and b['code']==-1) or
             (b['reason']==2 and b['code'] not in (0,65)) or (b['reason'] in (3,4) and b['code'] in (0,65)))),'reason')
        need(all(b[k]==[] for k in ('rows','events','cases','counts')),'incomplete batch')
        return False
    p,f,s,n=b['counts']
    need(b['limit']>=60 and b['elapsed']>0 and b['log'] and
         all(integer(k,0,3)for k in b['counts']) and p+f==n==len(b['ordinals']) and not s
         and b['code']==(65 if f else 0),'result counters')
    need(len(b['rows'])==n and sorted(r['id']+3 for r in b['rows'])==sorted(b['ordinals']),'case count')
    for r in b['rows']:
        prove(r,r['id'])
        need(r['counts']==b['counts'] and r['code']==b['code'],'selector native result')
    statuses=[[r['id']+3,r['xc']] for r in b['rows']]
    expected=[[o,k] for o,status in statuses for k in (0,status)]
    need(pack(sorted(b['cases']))==pack(sorted(statuses)) and sum(s==2 for _,s in statuses)==f
         and pack(b['events'])==pack(expected)==pack(b['progress']),'event attribution')
    return not f



def boot_single(device):
    began=time.monotonic_ns()
    code=0
    try:
        sim('bootstatus',device,'-b',timeout=720)
        ready=1
    except subprocess.TimeoutExpired:ready=2
    except subprocess.CalledProcessError as error:
        ready=3
        code=error.returncode
    except Exception:ready=4
    return [ready,code,(time.monotonic_ns()-began)//1000000]

def paired_start(doc,build,project,device):
    # Keep the existing test target and destination. Explicit simulator boot
    # follows successful compilation only. Stage 8 is the build boundary.
    build[build.index('-destination-timeout')+1]='660'
    tick=time.monotonic_ns()
    try:
        proc=subprocess.run(build,cwd=project,stdin=subprocess.DEVNULL,stdout=subprocess.PIPE,
                            stderr=subprocess.STDOUT,timeout=budget(2100,210))
        doc['buildCode']=proc.returncode
    except subprocess.TimeoutExpired:
        doc['buildCode']=-900
    elapsed=(time.monotonic_ns()-tick)//1000000
    doc['startup']=[5,0,0,elapsed]
    phase(doc,8)
    need(doc['buildCode']==0,'compile incomplete')
    doc['startup']=boot_single(device)+[elapsed]
    need(doc['startup'][0]==1,'boot incomplete')

def startup_ok(doc):
    vector=doc['startup']
    times=doc['timeline']
    need(type(vector)is list and len(vector)==4 and integer(vector[0],1,5) and integer(vector[1],-255,255)
        and (vector[1]!=0)==(vector[0]==3) and all(integer(x,0,GLOBAL_BUDGET*1000+10000) for x in vector[2:])
        and (vector[0]==5)==(doc['buildCode']!=0) and (vector[0]!=5 or vector[2]==0)
        and len(times)>=7 and times[4][0]==4 and times[5][0]==8 and times[6][0] in (5,20)
        and vector[3]<=1+times[5][1]-times[4][1]
        and vector[2]<=1+times[6][1]-times[5][1],'serial startup timings')
    return vector[0]==1 and integer(doc['buildCode'],0,0)

def setup_overrun(doc):
    times=doc['timeline']
    compile_ms=min(doc['startup'][3],times[5][1]-times[4][1],2100000)
    boot_ms=min(doc['startup'][2],times[6][1]-times[5][1],720000)
    return max(0,compile_ms+boot_ms-840000)


def check_early(doc,bound):
    need(set(doc)==set(bound)|{'state','model','runtime','xcode','sdk','plan','clean','timeline','batches','buildCode','startup'}
        and pack({k:doc[k]for k in bound})==pack(bound) and integer(doc['state'],2,2) and not startup_ok(doc)
        and integer(doc['buildCode'],-900,255) and (doc['buildCode']==-900 or doc['buildCode']>=-255)
        and doc['clean'] is True and doc['plan']=='' and doc['batches']==[] and doc['model'] in MODELS['iPhone']
        and re.fullmatch(r'26(?:\.\d+){0,2}',doc['xcode']) and re.fullmatch(r'26(?:\.\d+){0,2}',doc['sdk'])
        and re.fullmatch(r'com\.apple\.CoreSimulator\.SimRuntime\.iOS-26(?:-\d+)+',doc['runtime']),'setup-only result')
    times=doc['timeline']
    need(pack([k for k,_ in times])==pack([0,1,2,3,4,8,20])
        and all(integer(ms,0,GLOBAL_BUDGET*1000+10000+setup_overrun(doc))for _,ms in times)
        and [ms for _,ms in times]==sorted(ms for _,ms in times),'setup stages')

def accept(doc,bound):
    if doc.get('state')==2:return check_early(doc,bound)
    need(startup_ok(doc),'confirmed startup')
    need(set(doc)==set(bound)|{'state','model','runtime','xcode','sdk','plan','clean','timeline','batches','buildCode','startup'} and
         pack({k:doc[k] for k in bound})==pack(bound) and integer(doc['state']) and doc['state'] in (1,4) and
         doc['clean'] is True and integer(doc['buildCode'],0,0) and re.fullmatch(FINGER,doc['plan']) and
         re.fullmatch(r'26(?:\.\d+){0,2}',doc['xcode']) and re.fullmatch(r'26(?:\.\d+){0,2}',doc['sdk']) and
         doc['model'] in MODELS['iPhone'] and re.fullmatch(r'com\.apple\.CoreSimulator\.SimRuntime\.iOS-26(?:-\d+)+',doc['runtime']),'identity')
    seq=[0,1,2,3,4,8,5,6,7]+[10+i for i in bound['selected']]+[20,21]
    times=doc['timeline']
    need(pack([k for k,_ in times])==pack(seq) and all(integer(ms,0,GLOBAL_BUDGET*1000+10000+setup_overrun(doc)) for _,ms in times)
         and [ms for _,ms in times]==sorted(ms for _,ms in times),'phase order')
    need(len(doc['batches'])==len(bound['selected']),'scope')
    logs=set();tokens=set();success=[]
    for b,index in zip(doc['batches'],bound['selected']):
        success.append(batch_ok(b,index))
        if b['reason']:continue
        for v in {b['log'],*[r['log'] for r in b['rows']]}:
            need(v not in logs,'duplicate log')
            logs.add(v)
        for r in b['rows']:
            need(not tokens.intersection(r['tokens']),'reused nonce')
            tokens.update(r['tokens'])
    need((doc['state']==1)==all(success),'overall result')

def run_batch(index,project,device,tag,kind,runtime,registered,limit,deadline):
    check_created(sim,device,tag,kind,runtime,booted=True)
    cmd=phone_test(device,scratch,index,registered)
    selectors=[v for v in cmd if v.startswith(('-only-testing:','-skip-testing:'))]
    need(selectors==['-only-testing:'+TARGET+'/IndependentControls9/'+METHODS[o-4] for o in BATCHES[index-1]],'scope')
    bundle=cmd[cmd.index('-resultBundlePath')+1]
    b=newbatch(index)
    limit=max(0,min(limit,int(deadline-time.monotonic())))
    b['limit']=limit
    if limit<60:b['reason']=5;return b
    began=time.monotonic()
    try:
        code,output=execute_test(cmd,project,limit)
    except subprocess.TimeoutExpired as error:
        code,output=-1,error.output or b''
        b['reason']=1
    b.update(code=code,elapsed=round(1000*(time.monotonic()-began)),log=digest(output),progress=progress(output))
    if b['reason']==1 and b['progress']==[[6,0]]:b['hint6']=timeout_hint6(output)
    if b['reason']:return b
    if code not in (0,65):b['reason']=2;return b
    try:
        def results(part):
            return json.loads(read('xcrun','xcresulttool','get','test-results',part,'--path',bundle,timeout=45))
        summary=results('summary');details=results('tests')
    except Exception:b['reason']=3;return b
    try:record(b,output,summary,details,device,runtime)
    except Exception:b.update(reason=4,events=[],cases=[],rows=[],counts=[])
    return b

def developer():
    choices=[]
    for p in Path('/Applications').iterdir():
        match=re.fullmatch(r'Xcode[_-](26(?:\.\d+){0,2})\.app',p.name)
        if not match or not (p/'Contents/Developer').is_dir():continue
        choices.append((tuple(map(int,match[1].split('.'))),p.name,str(p/'Contents/Developer')))
    need(choices,'stable Xcode 26 missing')
    return max(choices)[2]

def run(doc,project):
    need(platform.system()=='Darwin' and platform.machine()=='x86_64','host')
    phase(doc,1)
    os.environ['DEVELOPER_DIR']=developer()
    xcode=read('xcodebuild','-version').splitlines()[0]
    version=re.fullmatch(r'Xcode (26(?:\.\d+){0,2})',xcode)
    sdk=read('xcrun','--sdk','iphonesimulator','--show-sdk-version')
    need(version and re.fullmatch(r'26(?:\.\d+){0,2}',sdk),'toolchain')
    doc.update(xcode=version[1],sdk=sdk)
    phase(doc,2)
    require_metal(component)
    phase(doc,3)
    before=available_devices(sim)
    model,kind,runtime=select_hardware(before,'iPhone')
    doc.update(model=model,runtime=runtime)
    tag='ControlsNeutral-'+str(uuid.uuid4())
    device=str(uuid.UUID(sim('create',tag,kind,runtime))).upper()
    need(not any(x['udid'].upper()==device for group in before['devices'].values() for x in group),'existing simulator')
    try:
        check_created(sim,device,tag,kind,runtime)
        phase(doc,4)
        build=invocation(device,scratch)
        build[1]='build-for-testing'
        build.remove('-only-testing:'+TARGET+'/IndependentControls9')
        build[build.index('-resultBundlePath')+1]=str(scratch/'build.xcresult')
        build[build.index('-jobs')+1]='2'
        build+=['-showBuildTimingSummary','COMPILER_INDEX_STORE_ENABLE=NO','SWIFT_COMPILATION_MODE=incremental', 'SWIFT_ENABLE_BATCH_MODE=YES', 'OTHER_SWIFT_FLAGS=$(inherited) -j2 -driver-batch-count 6 -gline-tables-only']
        paired_start(doc,build,project,device)
        phase(doc,5)
        registered=_test_plan(scratch)
        doc['plan']=registered[1]
        phase(doc,6)
        check_created(sim,device,tag,kind,runtime,booted=True)
        phase(doc,7)
        for pos,index in enumerate(doc['selected']):
            phase(doc,10+index)
            rest=doc['selected'][pos+1:]
            # Share no more than the current group's approved cap. Always leave cleanup and later groups time.
            left=end-time.monotonic()-210-60*len(rest)
            caps=sum(MAX_SECONDS[i-1] for i in doc['selected'][pos:])
            limit=max(0,min(MAX_SECONDS[index-1],int(left*MAX_SECONDS[index-1]/caps)))
            deadline=min(end,start+GLOBAL_BUDGET+setup_overrun(doc)/1000)-210
            b=run_batch(index,project,device,tag,kind,runtime,registered,limit,deadline)
            doc['batches'].append(b)
            print('R9BATCH',index,b['reason'],b['code'],b['elapsed'],flush=True)
            report(doc)
    finally:
        phase(doc,20)
        for action in ('shutdown','delete'):
            state=check_created(sim,device,tag,kind,runtime)
            if action=='shutdown' and state=='Shutdown':continue
            sim(action,device,timeout=60)
        doc['clean']=True
    need(_test_plan(scratch)==registered,'plan changed')
    phase(doc,21)

def main():
    global OUTPUT,start,end,scratch
    start=time.monotonic();end=start+GLOBAL_BUDGET+1260+720
    e=os.environ
    mode=guard(e)
    OUTPUT=Path(e['RUNNER_TEMP']).resolve(strict=True)/'r9-arm.json'
    need(not OUTPUT.exists() and not OUTPUT.is_symlink(),'fresh output')
    proj,cfg,driver=inventory(ROOT)
    bound=identity(mode,e['GITHUB_SHA'],int(e['GITHUB_RUN_ID']),cfg,driver)
    doc=dict(bound,state=0,model='',runtime='',xcode='',sdk='',plan='',clean=False,timeline=[],batches=[],buildCode=-1,startup=[])
    phase(doc,0)
    try:
        with tempfile.TemporaryDirectory(prefix='r9-') as tmp:
            scratch=Path(tmp).resolve()
            project=scratch/'Project'
            need(read('/usr/bin/git','-C',str(ROOT),'rev-parse','HEAD')==bound['commit'],'wrong checkout')
            for k,v in proj.items():
                path=project/k
                need(path.resolve()==path and path.is_relative_to(project),'project path')
                path.parent.mkdir(parents=True,exist_ok=True)
                with path.open('xb') as f:f.write(v)
            run(doc,project)
            need(inventory(ROOT)==(proj,cfg,driver),'changed checkout')
            doc['state']=1 if all(not b['reason'] and b['code']==0 for b in doc['batches']) else 4
            accept(doc,bound)
    except subprocess.TimeoutExpired:doc['state']=3
    except Exception:doc['state']=2
    report(doc,True)
    return 0 if doc['state']==1 else 1

if __name__=='__main__':
    try:rc=main()
    except Exception:
        print('R9STEP 99 0',flush=True)
        rc=2
    raise SystemExit(rc)
