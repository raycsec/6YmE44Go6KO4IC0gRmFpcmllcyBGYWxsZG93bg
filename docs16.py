"""Serial documents and settings simulator controls. No device build, export, uploads or credentials."""
from __future__ import annotations

from collections import Counter
import hashlib
import json
import os
from pathlib import Path
import platform
import re
import subprocess
import sys
from tempfile import TemporaryDirectory
import uuid

ROOT=Path(__file__).resolve().parent
import contextlib,io,time,plistlib,signal,tempfile
BRANCH='ci/engine-docs-speed-1316'
FLOW='.github/workflows/docs-speed-1316.yml'
VERSION='1.3.16'
ENGINE='14d03122da88e7902b9a7cb5963c6ffc19ec2dd6'
NEUTRAL='e5a32cf76d880887cc6b2c59b4d53a7616b33a7e4bd4e6f7de9f497ffda6ae46'
INPUTS='60c10ece1a3c2157205c34f2341a454be2adfde37767416ee9b2e97546fca239'
CONFIG='3cdf4aed8f504f381f32cd910c479d66dfc905fe0ff9c324022b3e690366eec6'
TARGETS={'iPhone': [6, 3, 5], 'iPad': [1, 3, 5]}
PRIOR='66dbceea066a9457dd70d4504f45c7e96363b4ffce68b72b676fbf4e46d98a43'
ORDINALS=(1, 2, 3, 4, 5, 6)
FAMILIES=('iPhone', 'iPad')
FLOW_TITLE='Documents and speed ARM 1.3.16'
GLOBAL_BUDGET=12600
TESTS=('testManagementExportGoesToTemporaryProfile', 'testManagementImportOpensCancelsAndReopens', 'testSettingsSlotsOnlyCancelResetsOnReturn', 'testFontCatalogAndDefault12', 'testGaugesPreviewReload12', 'testInsertRetryAndReturn12')
CLASSES=('DocumentCancel137', 'DocumentCancel137', 'DocumentCancel137', 'Speed137', 'Speed137', 'Speed137')
RULES='1ef7c3614207dda9ca017f42be65bf38935b630e07b4409bed8df143f5202083'
UILINES=839
MODELS={"iPhone": ("iPhone 17 Pro",),
        "iPad": ("iPad Pro 11-inch (M5)","iPad Pro 11-inch (M4)",
                 "iPad Pro 13-inch (M5)","iPad Pro 13-inch (M4)")}
TARGET="FairiesUITests"
UI_FILE="Tests/FairiesUITests.swift"


def need(value,message):
    if not value:
        raise ValueError(message)


def digest(data):
    return hashlib.sha256(data).hexdigest()


METHODS=TESTS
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
            "-destination-timeout","180","-parallel-testing-enabled","NO",
            "-disableAutomaticPackageResolution","-skipPackageUpdates",
            "-derivedDataPath",str(scratch/"DerivedData"),"-resultBundlePath",str(result),
            "-jobs","3","COPY_PHASE_STRIP=NO","STRIP_INSTALLED_PRODUCT=NO"]


def matches_device(machine,device,runtime):
    expected=runtime.split(".iOS-",1)[1].replace("-",".")
    return (machine["platform"]=="iOS Simulator" and machine["deviceId"].upper()==device
            and (machine["osVersion"]==expected or machine["osVersion"].startswith(expected+".")))


def verify_result(summary,details,device,runtime,selected):
    TESTS=[METHODS[i-1]for i in selected]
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


from collections import namedtuple
Event=namedtuple("Event","method step phase text")
LIMIT=96*1024*1024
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
    runner=raw.pop('docs16.py');cfg=raw.pop(FLOW)
    token=digest(runner).encode()
    need(cfg.count(token)==1 and digest(cfg.replace(token,b'@@DRIVER@@'))==CONFIG,'configuration changed')
    need(digest(pack({k:digest(v) for k,v in raw.items()}))==INPUTS,'engine inputs')
    meta=json.loads(raw.pop('docs16.json'))
    proj={k[8:]:v for k,v in raw.items() if k.startswith('neutral/')}
    need(meta['branch']==BRANCH and meta['files']=={k:digest(v) for k,v in proj.items()} and len(proj)==115 and
         meta['engine']==ENGINE and meta['neutral']==NEUTRAL and meta['version']==VERSION and
         meta['build']=='21' and meta['targets']==TARGETS and meta['previous']==PRIOR and meta['methods']==list(METHODS) and meta['ordinals']==list(ORDINALS) and
         meta['families']==list(FAMILIES) and meta['classes']==list(CLASSES) and
         len(meta['product'])==114 and meta['actions']==RULES and meta['admitted']==0,'plan identity')
    return proj,digest(cfg),digest(runner)
def integer(n,lo=0,hi=10**9):return type(n) is int and lo<=n<=hi
def check(v):need(v,'product identity')
def phase(doc,n):
    mark=[n,int((time.monotonic()-start)*1000)]
    doc['timeline'].append(mark)
    print('DSSTEP',*mark,flush=True)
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


def guard(e):
    branch='refs/heads/'+BRANCH
    need(e['GITHUB_EVENT_NAME']=='push' and e['GITHUB_REF']==branch and
         e['GITHUB_REF_TYPE']=='branch' and e['GITHUB_ACTIONS']=='true' and e['GITHUB_RUN_ATTEMPT']=='1' and
         e['GITHUB_JOB']=='docs16' and e['RUNNER_ARCH']=='ARM64' and e['RUNNER_OS']=='macOS' and
         e['GITHUB_WORKFLOW']==FLOW_TITLE and e['GITHUB_WORKFLOW_REF']==e['GITHUB_REPOSITORY']+'/'+FLOW+'@'+branch and
         e['GITHUB_WORKFLOW_SHA']==e['GITHUB_SHA'] and re.fullmatch('[0-9a-f]{40}',e['GITHUB_SHA']) and
         re.fullmatch('[1-9][0-9]{4,19}',e['GITHUB_RUN_ID']) and e['DOCS16_EVENT_CREATED']=='true' and
         e['DOCS16_GROUP']=='both' and Path(e['GITHUB_WORKSPACE']).resolve(strict=True)==ROOT,'scope')
    event=json.loads(Path(e['GITHUB_EVENT_PATH']).read_bytes())
    need(event['created'] is True and event['before']=='0'*40 and event['after']==e['GITHUB_SHA'] and
         event['ref']==branch and event['deleted'] is False and event['forced'] is False and
         event['repository']['full_name']==e['GITHUB_REPOSITORY'],'not a first creation')
    return e['DOCS16_GROUP']

def report(doc,final=False):
    data=pack(dict(receipt=doc,digest=digest(pack(doc))))+b'\n'
    need(len(data)<65536,'oversize')
    tmp=OUTPUT.with_name(OUTPUT.name+'.'+str(os.getpid()))
    with tmp.open('xb') as f:f.write(data)
    tmp.replace(OUTPUT)
    if final:print('ARMRECEIPT '+data.decode('ascii').strip(),flush=True)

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

def developer():
    choices=[]
    for p in Path('/Applications').iterdir():
        match=re.fullmatch(r'Xcode[_-](26(?:\.\d+){0,2})\.app',p.name)
        if not match or not (p/'Contents/Developer').is_dir():continue
        choices.append((tuple(map(int,match[1].split('.'))),p.name,str(p/'Contents/Developer')))
    need(choices,'stable Xcode 26 missing')
    return max(choices)[2]

def product(shared):
    """Only this job's controlled simulator products may be reused."""
    check(shared.is_dir() and shared.resolve()==shared)
    p=shared/'Build/Products'
    artifacts=sorted(p.glob('*.xctestrun'))
    check(len(artifacts)>0)
    folder=p/'Debug-iphonesimulator'
    app=folder/'Fairies.app'
    plugin=folder/'FairiesUITests-Runner.app'/'PlugIns'/'FairiesUITests.xctest'
    artifacts.extend([app/'Info.plist',app/'Fairies',plugin/'Info.plist',plugin/'FairiesUITests'])
    import plistlib
    digests={}
    for f in artifacts:
        check(f.is_file() and f.resolve()==f and f.is_relative_to(shared) and f.stat().st_size>0)
        h=hashlib.sha256()
        with f.open('rb') as stream:
            for chunk in iter(lambda:stream.read(1024*1024),b''):h.update(chunk)
        digests[f.relative_to(shared).as_posix()]=h.hexdigest()
    plist=plistlib.loads((app/'Info.plist').read_bytes())
    check(plist.get('CFBundleSupportedPlatforms')==['iPhoneSimulator'] and
         plist.get('CFBundleIdentifier')=='local.fairies.reader')
    return digest(pack(digests))



# Family-independent, local helpers. No screenshots, private files, device IDs or raw logs leave the runner.

def schedule(keys,family):
    need(family in ('iPhone','iPad') and type(keys)is list and all(type(x)is int for x in keys),'types')
    count=keys.count(411)
    need(1<=count<=64,'font drag count')
    prefix=[410]+[411]*count+[412]*3+[410,313,313,314,410,312,410,314]
    if family=='iPhone':
        for key in [428,429,430]:
            repeats=keys.count(key)
            need(repeats in (4,5),'gauge drag count')
            prefix.extend([key]*repeats)
    prefix.extend([433,432,309,308,410,314])
    need(keys==prefix+[541,541,311,310,311,310],'unexpected action or device')
    return len(prefix)

# Keep only line numbers, numeric phases, test method ordinals, and session digests.
FINGER=r'[a-f0-9]{64}'
D_PHASES=((10,11,12,13,14,15,16,17,18,21,23,22,24),
          (10,11,12,13,14,15,16,17,18,30,31,33,35,32,34,36),
          (10,11,12,13,14,15,41,43,45,47,49,42,44,46,48,50))
TAPS={10,11,12,13,14,16,17,21,22,31,32,45,46}
TOKEN=re.compile(r"SP137 ([A-F0-9]{8}(?:-[A-F0-9]{4}){3}-[A-F0-9]{12}) (iPhone|iPad) (0|[1-9][0-9]{0,2}) (0|[1-9][0-9]{0,2}) (begin|before|action|result|reloaded|end)")
BOUND=re.compile(r"Test Case '-\[(?:FairiesUITests\.)?(DocumentCancel137|Speed137) (test[A-Za-z0-9]+)\]' (started|passed|failed)(?: \(([0-9]{1,6}(?:\.[0-9]{1,9})?) seconds?\))?\.")
def identity(mode,commit,run,cfg,driver):
    return dict(schema=1,branch=BRANCH,version=VERSION,number=21,engine=ENGINE,neutral=NEUTRAL,
                inputs=INPUTS,origin='github',workflow=FLOW,mode=mode,selected=TARGETS,previous=PRIOR,
                commit=commit,run=run,attempt=1,config=cfg,driver=driver,admitted=0,actions=RULES)
def blank(family,ordinal):
    return dict(family=family,ordinals=[ordinal],model='',runtime='',clean=False,reason=0,
                code=-1,counts=[],events=[],cases=[],markers=[],gates=[],sessions=[],elapsed=0,
                notes=[],log='',proof=[],product='',invalid=False)
def decode_output(row,raw):
    need(type(raw)is bytes and 0<len(raw)<=LIMIT,'no output')
    row['log']=digest(raw)
    live=0
    for i,line in enumerate(raw.decode('utf8','strict').splitlines(),1):
        t=line.strip()
        if t.startswith('Test Case '):
            hit=BOUND.fullmatch(t)
            if not hit or hit[2] not in METHODS or len(row['events'])>=12:
                row['invalid']=True;continue
            n=1+METHODS.index(hit[2])
            s=('started','passed','failed').index(hit[3])
            if hit[1]!=CLASSES[n-1] or (live!=n if s else live!=0) or bool(hit[4])!=bool(s):
                row['invalid']=True;continue
            row['events'].append([i,n,s])
            live=0 if s else n
        elif t.startswith('RP13 '):
            probe=re.fullmatch(r'RP13 ([0-9]{1,2}) ([0-9]{1,2}) ([0-9]{1,4}) ([0-9]{1,4}) ([0-9]{1,4})',t)
            if not probe or not live:row['invalid']=True;continue
            notes=row['notes']
            if len(notes)>=8 and notes[-8][1]==live:notes.pop(-8)
            notes.append([i,live,*map(int,probe.groups())])
        elif t.startswith(('DX12 ','SP137 ','DG137 ','SG137 ')):
            if not live or len(row['markers'])>=450 or len(row['gates'])>=6:
                row['invalid']=True;continue
            if live<=3:
                if (v:=re.fullmatch(r'DX12 ([1-5][0-9]) ([01])',t)):
                    row['markers'].append([i,live,int(v[1]),int(v[2])])
                elif (g:=re.fullmatch(r'DG137 ([1-4][0-9]) ([0-9]{1,3}) ([012]) ([012])',t)):
                    row['gates'].append([i,live,*map(int,g.groups())])
                else:row['invalid']=True
            else:
                if (m:=TOKEN.fullmatch(t)):
                    h=digest(m[1].encode())
                    if not any(v[0]==live for v in row['sessions']):row['sessions'].append([live,h])
                    if [live,h]not in row['sessions'] or m[2]!=row['family']:row['invalid']=True
                    phase=('begin','before','action','result','reloaded','end').index(m[5])
                    row['markers'].append([i,live,int(m[3]),int(m[4]),phase])
                elif (g:=re.fullmatch(r'SG137 ([0-9]{1,3}) ([0-9]{1,3})',t)):
                    row['gates'].append([i,live,*map(int,g.groups())])
                else:row['invalid']=True

def diagnostics(row):
    need(type(row)is dict and set(row)==set(blank(row['family'],0)) and row['family'] in FAMILIES and
         type(row['ordinals'])is list and len(row['ordinals'])==1 and integer(row['ordinals'][0]) and row['ordinals'][0] in TARGETS[row['family']] and type(row['clean'])is bool and type(row['invalid'])is bool and
         integer(row['code'],-255,255) and integer(row['elapsed'],0,GLOBAL_BUDGET*1000) and integer(row['reason'],0,5),'header')
    need(row['model'] in ('',*MODELS[row['family']]) and (row['runtime']=='' or
         re.fullmatch(r'com\.apple\.CoreSimulator\.SimRuntime\.iOS-26(?:-\d+)+',row['runtime'])),'target')
    need(all(x=='' or re.fullmatch(FINGER,x)for x in (row['product'],row['log'])),'digests')
    for key,limit in [('events',12),('markers',450),('gates',6)]:
        need(type(row[key])is list and len(row[key])<=limit,'array')
        prev=0
        for v in row[key]:
            need(type(v)is list and 3<=len(v)<=6 and integer(v[0],prev+1) and integer(v[1],1,6) and
                 all(integer(x,0,999)for x in v[2:]),'ordinal')
            prev,n=v[:2]
            if key=='events':need(len(v)==3 and v[2]<=2,'status')
            elif key=='markers':
                if n<=3:need(len(v)==4 and v[2] in D_PHASES[n-1] and v[3]<=1,'document phase')
                else:need(len(v)==5 and v[2]<=80 and v[3] in (0,308,309,310,311,312,313,314,410,411,412,428,429,430,432,433,541)
                          and v[4]<=5,'speed phase')
            elif n<=3:need(len(v)==6 and v[2]in TAPS and v[3]<=255 and max(v[4:])<=2,'doc gate')
            else:need(len(v)==4 and 0<v[2]<=UILINES and v[3]<=UILINES,'speed gate')
    notes=row['notes']
    need(type(notes)is list and len(notes)<=8*len(row['ordinals']),'notes')
    prev=0
    for entry in notes:
        need(type(entry)is list and len(entry)==7 and integer(entry[0],prev+1) and all(integer(x,0,9999)for x in entry[1:]),'note type')
        prev,n,key,action,a,b,c=entry
        need(n in row['ordinals'] and sum(e[1]==n for e in notes)<=8,'note owner')
        if n==1:
            need(action==10 and ((key==6 and a==b==c==0) or
                 (key in (7,8) and a<=255 and b<=2 and c<=2 and (key!=8 or (a,b,c)==(255,1,0)))),'startup')
        elif n==3 and key in (6,7):
            need(action in (47,48) and max(a,b,c)<=3,'inert picker ownership')
        elif n==3:need(action in (47,48) and ((key==5 and (a,b)==(127,1) and c<=1) or
                        (key==4 and a<=127 and b<=3 and c<=63)),'picker')
        elif n==5 and key in (34,35,36,38):
            need(action==7 and a in (0,100) and c==0 and (b==0 if key==34 else
                 (b<=100 or b==999) if key==35 else 38<=b<=62),'endpoint readback')
        elif n==5 and key==37:
            need(action in (4,5,6,7) and max(a,b)<=100 and c>=44,'drag readiness')
        else:need(n>=4 and key in (10,11,12,20,21,22,30,31,32,33) and action<=17,'gesture')
    seeds=row['sessions']
    need(type(seeds)is list and len(seeds)<=3 and all(type(v)is list and len(v)==2 and integer(v[0],4,6)
         and type(v[1])is str and re.fullmatch(FINGER,v[1]) for v in seeds) and
         len(seeds)==len({v[0]for v in seeds})==len({v[1]for v in seeds}),'sessions')

def pattern(n,keys,family):
    if n==4:
        size=keys.count(411)
        need(1<=size<=64,'font count')
        target=[410]+[411]*size+[412]*3+[410,313,313,314,410,312,410,314]
    elif n==5:
        target=[]
        if family=='iPhone':
            for key in [428,429,430]:
                reps=keys.count(key)
                need(reps in (4,5),'opacity')
                target+=[key]*reps
        target+=[433,432,309,308,410,314]
    else:target=[541,541,311,310,311,310]
    need(keys==target,'action order')
    result=[[0,0,0]]
    for i,key in enumerate(keys,1):result.extend([[i,key,j]for j in (1,2,3)])
    if n==5:result.append([len(keys),0,4])
    result.append([len(keys),0,5])
    return result

def steps_ok(row):
    lines=[(r[0],k,r[1:])for k in ('events','markers','gates','notes')for r in row[k]]
    need(len(set(i for i,_,_ in lines))==len(lines) and not row['invalid'],'ambiguous line')
    methods=[];live=0;seq={};finished=set();seeded={};proof=[];keys={}
    for i,k,v in sorted(lines):
        n=v[0]
        if k=='events':
            if v[1]==0:
                need(live==0 and n not in seq,'start')
                live=n;seq[n]=[]
            else:
                need(live==n,'terminal')
                methods.append([n,v[1]])
                live=0
                if v[1]==1:
                    need(n not in finished,'diagnostic in successful case')
                    if n<=3:
                        need(seq[n]==[[p,s]for p in D_PHASES[n-1]for s in (0,1)],'document transitions')
                    else:
                        keys[n]=[e[1] for e in seq[n] if e[2]==2]
                        need(pattern(n,keys[n],row['family'])==seq[n],'speed transitions')
            proof.append(i)
        else:
            need(n==live and n not in finished,'unowned line')
            if k=='notes':
                if n==1:need(seq[n] and seq[n][-1] in ([10,0],[10,1]),'startup wait')
                if n==3:
                    need(seq[n] and seq[n][-1][0]==v[2] and
                         (seq[n][-1][1]==1 if v[1]==5 else seq[n][-1][1] in (0,1)),'picker scope')
                continue
            if k=='markers':
                if n>3:seeded[n]=True
                seq[n].append(v[1:]);proof.append(i)
            else:
                if n<=3:need(seq[n] and seq[n][-1]==[v[1],0],'different wait')
                finished.add(n)
    need(live==0 and sorted(seq)==row['ordinals'] and len(methods)==len(row['ordinals']) and
         sorted(seeded)==sorted(s[0]for s in row['sessions']),'incomplete')
    need(pack(sorted(row['cases']))==pack(sorted(methods)),'native discrepancy')
    p=sum(x==1 for _,x in methods)
    limit=len(row['ordinals'])
    need(pack(row['counts'])==pack([p,limit-p,0,limit]) and row['code']==(0 if p==limit else 65),'counts')
    # Also require the frozen combined schedule whenever all three parts completed.
    if len(keys)==3:
        need(schedule(keys[4]+keys[5]+keys[6],row['family'])==len(keys[4]+keys[5]),'legacy split')
    if any(n==3 and status==1 for n,status in methods):
        need([(v[2],v[3])for v in row['notes']]==[(5,47),(5,48)],'picker readiness')
    need(pack(row['proof'])==pack(proof if p==limit else []),'proof')
    return p==limit
def prove(row):
    diagnostics(row)
    if row['reason']:
        need(all(row[k]==[]for k in ('counts','proof','cases')),'incomplete family')
        return False
    need(row['clean'] and row['log'] and row['model'] and row['runtime'] and row['product'] and row['elapsed']>0,'target proof')
    return steps_ok(row)
def parse_test(row,raw,summary,details,device,runtime):
    counts,cases=native_result(row,summary,details,device,runtime)
    proof=[]
    if not counts[1]:
        verify_result(summary,details,device,runtime,row['ordinals'])
        proof=sorted(r[0]for r in row['events']+row['markers'])
    update=dict(counts=counts,cases=cases,proof=proof)
    steps_ok(dict(row,**update))
    row.update(update)


def run_target(doc,project,family,index,registered):
    row=device_header(family)
    doc['devices'].append(row)
    t=time.monotonic()
    step=10*index
    phase(doc,step)
    device=None
    try:
        before=available_devices(sim)
        model,kind,runtime=select_hardware(before,family)
        row.update(model=model,runtime=runtime)
        tag='DocumentsNeutral-'+str(uuid.uuid4())
        serial=str(uuid.UUID(sim('create',tag,kind,runtime))).upper()
        need(not any(x['udid'].upper()==serial for rows in before['devices'].values() for x in rows),'preexisting simulator')
        check_created(sim,serial,tag,kind,runtime)
        device=serial
        phase(doc,step+1)
        if index==1:
            need(registered is None and doc['buildCode']==-1,'second build')
            base=invocation(device,scratch)
            build=[x for x in base if not x.startswith('-only-testing:')]
            build[1]='build-for-testing'
            build[build.index('-resultBundlePath')+1]=str(scratch/'Prebuild.xcresult')
            build.append('COMPILER_INDEX_STORE_ENABLE=NO')
            phase(doc,step+2)
            reply=subprocess.run(build,cwd=project,timeout=budget(1600,7300),stdin=subprocess.DEVNULL,
                                 stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
            doc['buildCode']=reply.returncode
            need(reply.returncode==0,'compile')
            registered=_test_plan(scratch)
            doc['plan']=registered[1]
            doc['product']=product(scratch/'DerivedData')
        need(registered is not None and _test_plan(scratch)==registered and
             product(scratch/'DerivedData')==doc['product'],'changed prebuilt')
        row['product']=doc['product']
        phase(doc,step+3)
        sim('bootstatus',device,'-b',timeout=550)
        check_created(sim,device,tag,kind,runtime,booted=True)
        dest='platform=iOS Simulator,id='+device
        phase(doc,step+4)
        for ordinal in TARGETS[family]:
            need(_test_plan(scratch)==registered and product(scratch/'DerivedData')==doc['product'],'preflight')
            case=blank(family,ordinal)
            case.update(model=model,runtime=runtime,product=doc['product'])
            row['groups'].append(case)
            ts=time.monotonic()
            try:
                bundle=scratch/(family+'-'+str(ordinal)+'.xcresult')
                need(not bundle.exists(),'old bundle')
                selector=TARGET+'/'+CLASSES[ordinal-1]+'/'+METHODS[ordinal-1]
                cmd=['xcodebuild','test-without-building','-xctestrun',str(registered[0]),
                     '-destination',dest,'-destination-timeout','180','-parallel-testing-enabled','NO',
                     '-only-testing:'+selector,'-resultBundlePath',str(bundle)]
                limit=budget({6:1200,1:900,3:1000,5:2550}[ordinal],4800 if index==1 else 240)
                try:
                    case['code'],raw=execute_test(cmd,project,limit)
                except subprocess.TimeoutExpired as exc:
                    if exc.output:
                        with contextlib.suppress(Exception):decode_output(case,exc.output)
                    raise
                decode_output(case,raw)
                def result(k):
                    return json.loads(read('xcrun','xcresulttool','get','test-results',k,'--path',str(bundle)))
                parse_test(case,raw,result('summary'),result('tests'),device,runtime)
            except subprocess.TimeoutExpired:case['reason']=1
            except Exception:case['reason']=2
            finally:
                if case['reason']:case.update(counts=[],cases=[],proof=[])
                case['elapsed']=int((time.monotonic()-ts)*1000)
                # Foreign or malformed diagnostics cannot spoil the receipt of another selector.
                try:check_case(case)
                except Exception:
                    clean=blank(family,ordinal)
                    clean.update(model=model,runtime=runtime,product=doc['product'],invalid=True,reason=2,
                        elapsed=case['elapsed'],log=case['log'])
                    case.clear()
                    case.update(clean)
                print('DSCASE',index,ordinal,case['code'],case['reason'],case['elapsed'],flush=True)
                report(doc)
            need(_test_plan(scratch)==registered and product(scratch/'DerivedData')==doc['product'],'changed product')
        phase(doc,step+5)
    except subprocess.TimeoutExpired:row['reason']=1
    except Exception:row['reason']=2
    finally:
        if device:
            try:
                check_created(sim,device,tag,kind,runtime)
                with contextlib.suppress(subprocess.CalledProcessError):sim('shutdown',device,timeout=60)
                check_created(sim,device,tag,kind,runtime)
                sim('delete',device,timeout=60)
                row['clean']=True
            except Exception:row['reason']=3
        for case in row['groups']:
            case['clean']=row['clean']
            if not row['clean']:
                case.update(reason=3,counts=[],cases=[],proof=[])
        row['elapsed']=int((time.monotonic()-t)*1000)
        phase(doc,step+6)
    return registered

def device_header(family):
    return dict(family=family,model='',runtime='',product='',clean=False,elapsed=0,reason=0,groups=[])

def check_case(case):
    diagnostics(case)
    n,=case['ordinals']
    need(all(v[1]==n for k in ('events','markers','notes','gates') for v in case[k]) and
         all(v[0]==n for v in case['sessions']),'foreign selector')
    if not case['reason']:
        need(case['elapsed'] and case['log'] and len(case['events'])==2,'test scope')
        steps_ok(case)

def newdoc(bound):
    return dict(bound,state=0,xcode='',sdk='',plan='',product='',timeline=[],devices=[],buildCode=-1,sealed=False)

STAGES=(0,1,2,3,10,11,12,13,14,15,16,20,21,23,24,25,26,30)
def accept(doc,bound):
    need(type(doc)is dict and set(doc)==set(newdoc(bound)) and pack({k:doc[k]for k in bound})==pack(bound) and
         integer(doc['state'],1,4) and integer(doc['buildCode'],-255,255) and type(doc['sealed'])is bool,'header')
    for n in ('xcode','sdk'):
        need(doc[n]=='' or re.fullmatch(r'26(?:\.\d+){0,2}',doc[n]),'toolchain')
    for n in ('product','plan'):need(doc[n]=='' or re.fullmatch(FINGER,doc[n]),'product')
    timeline=doc['timeline']
    need(type(timeline)is list and 0<len(timeline)<=len(STAGES),'timeline')
    older=-1
    previous=-1
    for step,ms in timeline:
        need(integer(step) and step in STAGES and step>previous and integer(ms,max(0,older),GLOBAL_BUDGET*1000+30000),'time')
        older,previous=ms,step
    stages=[p[0]for p in timeline]
    need(stages[0]==0,'origin')
    devices=doc['devices']
    need(type(devices)is list and len(devices)<=2,'families')
    rows=[]
    incomplete=len(devices)!=2
    for i,r in enumerate(devices):
        f=FAMILIES[i]
        seq=TARGETS[f]
        step=10*(i+1)
        need(set(r)==set(device_header(f)) and r['family']==f and type(r['groups']) is list and
             integer(r['reason'],0,3) and type(r['clean']) is bool and integer(r['elapsed'],0,GLOBAL_BUDGET*1000+30000) and
             (r['model'] in MODELS[f] or r['model']=='') and (not r['runtime'] and r['runtime']=='' or
             re.fullmatch(r'com\.apple\.CoreSimulator\.SimRuntime\.iOS-26(?:-\d+)+',r['runtime'])) and
             r['product'] in ('',doc['product']) and step in stages and step+6 in stages,'device')
        groups=r['groups']
        need(len(groups)<=len(seq) and sum(c['elapsed']for c in groups)<=r['elapsed'],'durations')
        if not r['reason']:
            need(r['clean'] and r['elapsed'] and len(groups)==len(seq) and step+5 in stages,'missing selector')
        if groups:
            need(r['product'] and r['model'] and r['runtime'] and all(t in stages for t in (step+1,step+3,step+4)),'boot')
        for c,n in zip(groups,seq):
            need(pack(c['ordinals'])==pack([n]) and all(c[k]==r[k] for k in ('family','model','runtime','product','clean')),'link')
            check_case(c)
            if c['reason']:need(c['cases']==c['counts']==c['proof']==[],'partial')
            rows.append(c)
        incomplete=incomplete or r['reason']!=0 or any(c['reason'] for c in groups)
    logs=[r['log']for r in rows if r['log']]
    seeds=[s for r in rows for _,s in r['sessions']]
    need(len(seeds)==len(set(seeds)) and len(logs)==len(set(logs)),'repeated profile or output')
    if doc['sealed']:
        need(doc['product'] and doc['plan'] and doc['xcode'] and doc['sdk'] and doc['buildCode']==0 and
             stages[:7]==[0,1,2,3,10,11,12] and stages[-1]==30 and len(devices)==2,'build provenance')
        if not incomplete:need(tuple(stages)==STAGES,'complete timeline')
        passed=[prove(c) for c in rows]
        need(doc['state']==(2 if incomplete else 1 if all(passed) else 4),'verdict')
        return passed
    need(doc['state'] in (2,3),'unsealed result')
    return [False]*len(rows)

def run_pair(doc,project):
    need(platform.system()=='Darwin' and platform.machine()=='arm64','host')
    phase(doc,1)
    os.environ['DEVELOPER_DIR']=developer()
    xcode=read('xcodebuild','-version').splitlines()[0]
    sdk=read('xcrun','--sdk','iphonesimulator','--show-sdk-version')
    need(re.fullmatch(r'Xcode 26(?:\.\d+){0,2}',xcode) and re.fullmatch(r'26(?:\.\d+){0,2}',sdk),'toolchain')
    doc.update(xcode=xcode[6:],sdk=sdk)
    phase(doc,2)
    require_metal(component)
    phase(doc,3)
    registered=run_target(doc,project,'iPhone',1,None)
    need(registered and doc['product'] and doc['buildCode']==0,'missing prebuild')
    again=run_target(doc,project,'iPad',2,registered)
    need(_test_plan(scratch)==registered==again and product(scratch/'DerivedData')==doc['product'],'prebuild changed')
    phase(doc,30)
def main():
    global OUTPUT,start,end,scratch
    start=time.monotonic();end=start+GLOBAL_BUDGET
    e=os.environ;mode=guard(e)
    OUTPUT=Path(e['RUNNER_TEMP']).resolve(strict=True)/'docs16-arm.json'
    need(not OUTPUT.exists() and not OUTPUT.is_symlink(),'fresh output')
    proj,cfg,driver=inventory(ROOT)
    bound=identity(mode,e['GITHUB_SHA'],int(e['GITHUB_RUN_ID']),cfg,driver)
    doc=newdoc(bound)
    phase(doc,0)
    try:
        with tempfile.TemporaryDirectory(prefix='docs16-') as tmp:
            scratch=Path(tmp).resolve()
            project=scratch/'Project'
            need(read('/usr/bin/git','-C',str(ROOT),'rev-parse','HEAD')==bound['commit'],'wrong checkout')
            for k,v in proj.items():
                p=project/k
                need(p.resolve()==p and p.is_relative_to(project),'project path')
                p.parent.mkdir(parents=True,exist_ok=True)
                with p.open('xb') as f:f.write(v)
            run_pair(doc,project)
            need(inventory(ROOT)==(proj,cfg,driver),'changed checkout')
            rows=[c for r in doc['devices'] for c in r['groups']]
            incomplete=any(r['reason']for r in doc['devices']) or any(c['reason']for c in rows)
            doc['state']=2 if incomplete else 1 if all(prove(c)for c in rows) else 4
            doc['sealed']=True
            accept(doc,bound)
    except subprocess.TimeoutExpired:doc['state']=3
    except Exception:doc['state']=2
    report(doc,True)
    return 0 if doc['state']==1 else 1
if __name__=='__main__':
    try:rc=main()
    except Exception:
        print('DSSTEP 99 0',flush=True)
        rc=2
    raise SystemExit(rc)
