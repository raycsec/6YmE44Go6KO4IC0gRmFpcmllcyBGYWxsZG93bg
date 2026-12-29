"""Manual iPad simulator checks. Numeric observations only. Never send logs, frames or app data."""
from __future__ import annotations
import hashlib,json,os,platform,plistlib,re,signal,subprocess,sys,tempfile,time,uuid
from collections import Counter
from pathlib import Path
BRANCH='ci/cm-r9-pad-1311'
METHODS=('testTouchOptionsRoundTripAcrossTabsAndReopen', 'testOverlayGaugesSeparateFromMarginTextAndPersist', 'testIntervalDirectionHelpAndPreviewVisibility', 'testGenericFormEndpointsAndIndependentGainValues', 'testGenericDirectVoicePitchRoundTripAndTitle', 'testClassicDirectoryScopeRecallAndLocalSearchReset', 'testGenericChapterEmptyAndMatchingSubmitBack')
SEGMENTS={'all': (1, 2, 3, 4, 7), 'classic': (1, 2, 3), 'generic': (4, 7), 'touch': (1,), 'gauges': (2,), 'interval': (3,), 'form': (4,), 'search': (7,), 'pitch': (5,), 'directory': (6,)}
STEPS=((202, 204, 206, 208, 212, 214, 216, 217, 218, 220, 224, 226, 229, 232, 238, 241, 244), (302, 303, 305, 307, 311, 312, 313, 314, 315, 316, 317, 318, 319, 320, 328), (403, 404, 405, 406, 408, 410, 411, 412, 414, 415, 416, 417, 418, 419, 420, 421, 422, 424), (501, 507, 510, 513, 516), (605, 606, 607, 608, 609), (703, 704, 707, 708, 709, 712, 714, 715, 717, 718, 720, 721), (803, 804, 806, 808, 810))
ENGINE='49b1e2c9c3034f95f48d65c06a921e33b3af2175'
NEUTRAL='e5ecf577f145cf9378f616aeade2b1d3d0d83ce655c7c9f517bf8edc0905f4c8'
CONFIG='ef817b4f0dac881ff86abcd591fc5444e98083b4a47258fdff130e8be50e861d'
INPUTS='6e0c910d60346860bf72b7821c8473d7562146b2bdd886029918af5c35d96c55'
VERSION='1.3.11'
MODEL='iPad Pro 11-inch (M5)'
MODELS={'iPad':(MODEL,'iPad Pro 11-inch (M4)','iPad Pro 13-inch (M5)','iPad Pro 13-inch (M4)')}
RUNTIME='com.apple.CoreSimulator.SimRuntime.iOS-26-5'
XCODE='Xcode 26.6\nBuild version 17F113'
TARGET='FairiesUITests'
GROUPS=[[name] for name in METHODS]
ROOT=Path(__file__).resolve().parent
OUTPUT=Path('/tmp/r9-pad-1311.json')
BUILD=r'[a-f0-9]{24}'
ORDINALS=(2,3,4,5,6,7,8)
SM=(202, 204, 206, 208, 212, 214, 216, 217, 218, 220, 224, 226, 229, 232, 238, 241, 244, 303, 305, 307, 311, 316, 317, 318, 319, 320, 328, 405, 406, 410, 414, 416, 417, 418, 420, 421, 422, 424)
HELD=(202, 217, 218, 220, 224, 303, 305, 307, 311, 316, 317, 318, 320, 328, 416)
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

def tablet_test(device,scratch,group,registered):
    need(type(group) is int and 1<=group<=len(GROUPS),"unknown controls group")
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

def verify_controls(summary,details,device,runtime,group):
    expected=GROUPS[group-1]
    counts=dict(passedTests=len(expected),failedTests=0,skippedTests=0,expectedFailures=0)
    need(summary.get("result")=="Passed" and type(summary.get("totalTestCount")) is int
         and summary["totalTestCount"]==len(expected),"incomplete controls batch")
    target,=summary["devicesAndConfigurations"]
    for row in (summary,target):
        need(all(type(row.get(k)) is int and row[k]==v for k,v in counts.items())
             and not row.get("testFailures"),"invalid controls counts")
    machine=target["device"]
    need(matches_device(machine,device,runtime),"foreign controls result")
    if "devices" in details:
        actual,=details["devices"]
        need(matches_device(actual,device,runtime) and actual["osVersion"]==machine["osVersion"],
             "foreign controls test tree")
    for row in (summary,target,details):
        need(not any(row.get(k) for k in ("errors","failures","crashes","testFailures","testErrors")),
             "other controls failures")
    executed=[]
    def walk(node):
        if node.get("nodeType")=="Test Case":
            name=node["name"].rsplit("/",1)[-1].removesuffix("()")
            need(node.get("result")=="Passed" and name in expected,"unexpected controls case")
            executed.append(name)
        need(node.get("nodeType")!="Failure Message" and node.get("result") not in
             ("Failed","Skipped","Expected Failure"),"controls failure in test tree")
        for child in node.get("children",[]):
            walk(child)
    for node in details["testNodes"]:
        walk(node)
    need(Counter(executed)==Counter(expected),"duplicate or missing controls test")
    return executed,machine["osVersion"]

def pack(o):return json.dumps(o,sort_keys=True,separators=(',',':'),allow_nan=False).encode()

def guard(e):
    mode=e['R9_SEGMENT']
    need(mode in SEGMENTS and e['CM_BRANCH']==BRANCH and e['CM_TRIGGER_SOURCE'].lower()=='api'
         and not e.get('CM_TAG') and not e.get('CM_PULL_REQUEST_NUMBER') and
         e.get('CM_PULL_REQUEST','').lower() in ('','false') and
         re.fullmatch(BUILD,e['CM_BUILD_ID']) and re.fullmatch('[a-f0-9]{40}',e['CM_COMMIT']),'manual scope')
    return mode

def context(mode,commit,build,config,script):
    return dict(schema=5,version=VERSION,number=16,branch=BRANCH,origin='codemagic',family='iPad',
                engine=ENGINE,neutral=NEUTRAL,inputs=INPUTS,config=config,script=script,segment=mode,
                selected=list(SEGMENTS[mode]),ordinals=[ORDINALS[k-1] for k in SEGMENTS[mode]],commit=commit,build=build,admitted=0)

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
    runner=raw.pop('r9.py');cfg=raw.pop('codemagic.yaml')
    token=digest(runner).encode()
    need(cfg.count(token)==1 and digest(cfg.replace(token,b'@@DRIVER@@'))==CONFIG,'configuration changed')
    need(digest(pack({k:digest(v) for k,v in raw.items()}))==INPUTS,'engine inputs')
    meta=json.loads(raw.pop('r9.json'))
    proj={k[8:]:v for k,v in raw.items() if k.startswith('neutral/')}
    need(meta['files']=={k:digest(v) for k,v in proj.items()} and len(proj)==115 and
         meta['engine']==ENGINE and meta['neutral']==NEUTRAL and meta['version']==VERSION and
         meta['methods']==list(METHODS) and pack(meta['ordinals'])==pack(ORDINALS) and pack(meta['segments'])==pack(SEGMENTS)
         and pack(meta['steps'])==pack(STEPS) and pack(meta['sm'])==pack(SM) and pack(meta['held'])==pack(HELD) and meta['build']=='16' and meta['family']=='iPad','unexpected plan')
    return proj,digest(cfg),digest(runner)

def integer(n,lo=0,hi=10**9):return type(n)is int and lo<=n<=hi

GATES=('clip','origin','destination','direction','inactive','moved-window','moved-container',
       'moved-owner','moved-track','moved-start','moved-end','owner','visible','sample','invalid')
TITLES=('launch','foreground','proxy','button','owner','frames','ready')
ERRORS=('timed out','not hittable','launch failed','testing failed','unable to boot','did not respond',
        'lost connection','failed to launch','compiler error','assertion failed','form unreachable',
        'failed to get matching snapshots','incomplete or coupled inspector values','empty before replacement','replacement draft','replaced draft','delete phase=1','delete phase=2','keyboard absent','keyboard unstable')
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
            hit=re.fullmatch(r'(NT1|SM1) ([1-9][0-9]{15}) (?:([2-4]) )?([0-9]{1,3}) (begin|before|action|result|held|end)',line)
            if not hit or len(record['events'])!=1 or len(record['markers'])>=3*len(STEPS[n-1])+4:
                record['invalid']=True
                continue
            kind=int(hit[1]=='SM1')
            if (hit[3]!=(str(ordinal) if kind else None) or (kind and ordinal>4) or (not kind and ordinal==2) or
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
            elif (v:=re.fullmatch(r'CTRL9 sweep-([3-6][0-9]{2})-(23|38|62|80|90)-([123])',line)) and int(v[1]) in STEPS[n-1]:
                obs=[4,*map(int,v.groups()),0]
            elif n==7 and (v:=re.fullmatch('CTRL9 draft-806-([1-6])',line)):
                obs=[6,806,int(v[1]),0,0]
        if 'error:' in line:
            hit=re.search(r'FairiesUITests\.swift:([0-9]{1,5})',line)
            caller=re.search(r'\bline=([0-9]{1,5})\b',line)
            gate=re.search(r'\bgate=([a-z-]{2,24})\b',line)
            key=0 if not gate else GATES.index(gate[1])+1 if gate[1] in GATES else 99
            if len(record['errors'])<20:record['errors'].append([pos,int(hit[1]) if hit else 0,int(caller[1]) if caller else 0,key])
            if (v:=re.search(r'\bR9G1 ((?:-?[0-9]{1,5},){13}-?[0-9]{1,5})(?![0-9,])',line)) and len(record['sweep'])<4:
                record['sweep'].append([pos,*map(int,v[1].split(','))])
            if n==7 and (v:=re.search(r'\bstep=806 chars=(-?[0-9]{1,3}) keyboard=([0-9]) enabled=(true|false)',line)):
                obs=[7,806,int(v[1])+1,int(v[2]),int(v[3]=='true')]
            if (v:=re.search(r'\bdrags=(\d{1,2}) down=(true|false) drift=(\d{1,2})\b',line)):
                obs=[5,int(v[1]),int(v[2]=='true'),int(v[3]),key]
        if obs is not None:
            record['trace'].append([pos,*obs]);del record['trace'][:-96]
        for k,tag in enumerate(ERRORS,1):
            if tag in line.lower() and not any(x[1]==k for x in record['issues']):record['issues'].append([pos,k])
    record['tokens']=[digest(tokens[k].encode()) for k in sorted(tokens)]

def numeric(r,n):
    need(type(r)is dict and set(r)==set(row(n)) and integer(r['id'],1,7) and r['id']==n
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
    need(type(r['tokens'])is list and len(r['tokens'])<=1+int(n in (2,3)) and
         all(re.fullmatch(FINGER,x) for x in r['tokens']),'trace identities')
    need(type(r['counts'])is list and len(r['counts']) in (0,4) and all(integer(x,-1,100) for x in r['counts']),'counters')
    need(all(k<=3 for _,k in r['events']) and all(1<=x[1]<=len(ERRORS) for x in r['issues'])
         and all(1<=x[1]<=7 for x in r['trace']),'numeric order')

def expected(n):
    ordinal=ORDINALS[n-1]
    seq=[] if n==1 else [[0,ordinal,0]]
    if n<=3:seq.append([1,0,0])
    for site in STEPS[n-1]:
        seq.extend([[int(site in SM),site,k] for k in (1,2,3)])
    if n<=3:seq.append([1,0,5])
    if n!=1:seq.append([0,ordinal,5])
    return seq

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
        need(not r['errors'] and len(set(r['tokens']))==1+int(n in (2,3)),'missing markers')
        # SM1 may report a held selection. It never contributes an NT1 action.
        clean=[[k,site,1 if k==1 and site in HELD and phase==4 else phase] for k,site,phase in seq]
        need(clean==expected(n),'transition order')
    need(all(k in (0,1) and (site in STEPS[n-1] and k==int(site in SM) or
             (k==0 and site==ORDINALS[n-1]) or (n<=3 and k==1 and site==0))
             and 0<=phase<=5 for k,site,phase in seq),'foreign evidence')
    return [] if failed else [[site,phase] for kind,site,phase in seq if kind==0 and phase in (1,2,3)]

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

def accept(doc,identity):
    need(pack({k:doc[k] for k in identity})==pack(identity) and set(doc)==set(identity)|{
         'state','model','runtime','rows','plan','clean','timeline','platform','buildCode','buildLines'},'receipt fields')
    need(integer(doc['state']) and doc['state'] in (1,4) and doc['clean'] is True and
         doc['model'] in MODELS['iPad'] and doc['runtime']==RUNTIME and doc['platform']==[2660,2650]
         and re.fullmatch(FINGER,doc['plan']) and integer(doc['buildCode'],0,0) and doc['buildLines']==[],'compiler phase')
    expected=[0,1,2,3,4,5,6,7]+[10+n for n in identity['selected']]+[20,21]
    times=doc['timeline']
    need(pack([x[0] for x in times])==pack(expected) and all(len(x)==2 and integer(x[1],0,2000000) for x in times)
         and [x[1] for x in times]==sorted(x[1] for x in times),'stage order')
    need(len(doc['rows'])==len(identity['selected']),'row count')
    seen=set();tokens=set()
    for n,r in zip(identity['selected'],doc['rows']):
        numeric(r,n)
        if not r['xc']:
            need(r['reason'] and doc['state']==4,'unresolved row without reason')
            continue
        prove(r,n)
        need(r['log'] not in seen,'same log for different methods')
        seen.add(r['log'])
        need(not tokens.intersection(r['tokens']),'reused marker nonce')
        tokens.update(r['tokens'])
    need((doc['state']==1)==all(r['xc']==1 for r in doc['rows']),'outcome mismatch')

def report(doc,final=False):
    data=pack(dict(receipt=doc,digest=digest(pack(doc))))
    need(len(data)<65536,'oversized summary')
    tmp=OUTPUT.with_name(OUTPUT.name+'.'+str(os.getpid()))
    with tmp.open('xb') as f:f.write(data+b'\n')
    tmp.replace(OUTPUT)
    if final:print('R9REPORT '+data.decode(),flush=True)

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

def one(doc,n,item,project,device,tag,kind,runtime,registered,limit):
    check_created(sim,device,tag,kind,runtime,booted=True)
    args=tablet_test(device,scratch,n,registered)
    selectors=[s for s in args if s.startswith(('-only-testing:','-skip-testing:'))]
    need(selectors==['-only-testing:'+TARGET+'/IndependentControls9'+'/'+METHODS[n-1]],'method')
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
        if code==0:verify_controls(summary,details,device,runtime,n)
        else:verify_failure(summary,details,device,runtime,n)
        verdict=1 if code==0 else 2
        prove(dict(item,xc=verdict),n)
        item['xc']=verdict
    except Exception:item['reason']=4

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
    tag='ControlsNeutral-'+str(uuid.uuid4())
    device=str(uuid.UUID(sim('create',tag,kind,runtime))).upper()
    need(not any(x['udid'].upper()==device for group in before['devices'].values() for x in group),'existing simulator')
    check_created(sim,device,tag,kind,runtime)
    try:
        phase(doc,4)
        build=invocation(device,scratch)
        build[1]='build-for-testing'
        build.remove('-only-testing:'+TARGET+'/IndependentControls9')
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
            # Share the window between the requested methods and re-evaluate unused time after every selector.
            weights=(10,14,12,14,11,10,9)
            remaining=sum(weights[id-1] for id in doc['selected'][index:])
            limit=min(1640,(end-time.monotonic()-110)*weights[n-1]/remaining)
            if limit<20:item['reason']=5
            else:
                try:one(doc,n,item,project,device,tag,kind,runtime,registered,limit)
                except Exception:item.update(xc=0,reason=6)
            print('R9METHOD',ORDINALS[n-1],item['durationMS'],item['code'],len(item['markers']),
                  item['xc'],item['reason'],flush=True)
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
    end=start+1940
    e=os.environ
    mode=guard(e)
    need(Path(e['CM_BUILD_DIR']).resolve(strict=True)==ROOT and not OUTPUT.exists() and not OUTPUT.is_symlink(),'fresh checkout')
    proj,cfg,driver=inventory(ROOT)
    identity=context(mode,e['CM_COMMIT'],e['CM_BUILD_ID'],cfg,driver)
    doc=dict(identity,state=0,model='',runtime='',rows=[row(n) for n in SEGMENTS[mode]],plan='',
             clean=False,timeline=[],platform=[],buildCode=-1,buildLines=[])
    phase(doc,0)
    try:
        with tempfile.TemporaryDirectory(prefix='r9-') as tmp:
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
            doc['state']=1 if all(r['xc']==1 for r in doc['rows']) else 4
            accept(doc,identity)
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

