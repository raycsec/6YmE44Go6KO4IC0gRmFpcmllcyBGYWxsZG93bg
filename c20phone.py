"""One neutral Apple Silicon build, one bilingual historical route per family."""
from __future__ import annotations
import hashlib,os,json,platform,subprocess,sys,re,time,uuid,tempfile,plistlib,io,contextlib
from pathlib import Path
from collections import Counter
VERSION='1.3.13'
BUILD=18
APP='2de4e0850289e5e34ed70666d04cae56c1e652bf'
BRANCH='ci/engine-c20phone-final-1313'
FLOW='.github/workflows/c20phone-final-1313.yml'
TITLE='Branch history iPhone ARM final 1.3.13'
NAME='testGenericSecondChoiceHistoryAndTitle'
FAMILIES=('iPhone',)
TARGETS={'iPhone': [20]}
TARGET='FairiesUITests'
ROOT_ID='0866420d06b860fe035fb508a478b29d58fb20ba5e2cf670d9f55e8b91b2444c'
CONFIG_ID='b8d11072e69bd413426159edc93914a02a8cfaea004afbb727ce4cca36ee671d'
HEAD="Test Case '-[FairiesUITests.GenericBranchEight testGenericSecondChoiceHistoryAndTitle]' "
ONLY='-only-testing:FairiesUITests/GenericBranchEight/testGenericSecondChoiceHistoryAndTitle'
MODELS={'iPhone': ('iPhone 17 Pro',)}
TESTS=('testR8Archive', 'testR8KeepTitle', 'testR8ConfirmedExitAndRelaunch', 'testR8Recall', 'testR8Opacity', 'testR8Expand', 'testR8Silent', 'testR8IntroChrome', 'testR8IntroInspect', 'testR8IntroRetry', 'testR8IntroLast', 'testR8IntroSkip', 'testR8StaffChrome', 'testR8StaffInspect', 'testR8StaffRetry', 'testR8StaffLast', 'testR8StaffSkip', 'testR8HomeAndActivate', 'testGenericTitleSpeakerGainPersistsAndReturnsOneLevel', 'testGenericSecondChoiceHistoryAndTitle')
NT1_SUITE='r8session'
NT1_ORDERS={1: [101], 4: [401, 403], 6: [601]}
NT1_HELD=()
NT1_GROUPS=('IndependentSessionRoutes8', 'IndependentSessionRoutes8', 'IndependentSessionRoutes8', 'IndependentSessionRoutes8', 'IndependentSessionRoutes8', 'IndependentSessionRoutes8', 'IndependentSessionRoutes8', 'IndependentSessionRoutes8', 'IndependentSessionRoutes8', 'IndependentSessionRoutes8', 'IndependentSessionRoutes8', 'IndependentSessionRoutes8', 'IndependentSessionRoutes8', 'IndependentSessionRoutes8', 'IndependentSessionRoutes8', 'IndependentSessionRoutes8', 'IndependentSessionRoutes8', 'IndependentSessionRoutes8', 'IndependentGeneric8', 'GenericBranchEight')
NT1_UI='28d4a5b6a97559e01f7f3ee9163dbf8e18f54c99f0487413311a8989624dc5e3'
NT1_PHASES={'before': 1, 'action': 2, 'result': 3, 'held': 4}
NT1_RAW=re.compile(r"NT1 ([1-9][0-9]{15}) ([1-9][0-9]{0,3}) (begin|before|action|result|held|end)")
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

def verify_result(summary,details,device,runtime):
    need(summary.get("result")=="Passed" and summary.get("totalTestCount")==len(chosen()) and
         summary.get("passedTests")==len(chosen()) and summary.get("failedTests")==0 and
         summary.get("skippedTests")==0 and summary.get("expectedFailures",0)==0 and
         not summary.get("testFailures"),"tests did not pass exactly once each")
    reports=summary["devicesAndConfigurations"]
    need(len(reports)==1 and reports[0]["passedTests"]==len(chosen()) and reports[0]["failedTests"]==0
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
    need(Counter(executed)==Counter(chosen()),"unexpected, duplicate or missing test")
    return executed

def session_markers(raw,prior):
    # Preserve original XCTest boundaries omitted by the 65-line tail. Do not
    # manufacture a case from the summary, a diagnostic, a retry or a marker.
    names=('testR8ConfirmedExitAndRelaunch', 'testR8HomeAndActivate', 'testGenericTitleSpeakerGainPersistsAndReturnsOneLevel', 'testGenericSecondChoiceHistoryAndTitle')
    selectors=('', 'start', 'exit', 'confirm', 'settings', 'third-settings-page-1', 'settings-tab-1', 'sheet-back', 'panel-done', 'title-settings', 'settings-voices', 'inspector-gain', 'inspector-gain-min', 'inspector-gain-max', 'reader-menu', 'menu-settings', 'choice-1', 'ending-history', 'ending-title', 'language-selector', 'demo-speaker', 'next-line', 'choice-prompt-primary', 'ending-scene-title')
    valid=set(((1, 1, 0, 325), (1, 2, 0, 329), (1, 10, 2, 331), (1, 10, 3, 337), (1, 13, 2, 333), (1, 13, 3, 339), (1, 21, 0, 344), (1, 22, 0, 353), (1, 23, 0, 361), (2, 1, 0, 553), (2, 2, 0, 557), (2, 10, 4, 559), (2, 10, 5, 565), (2, 10, 8, 598), (2, 13, 4, 561), (2, 13, 5, 567), (2, 13, 8, 600), (2, 24, 0, 571), (2, 25, 0, 584), (2, 26, 0, 584), (2, 27, 0, 590), (2, 28, 0, 596), (2, 29, 0, 604), (3, 1, 0, 645), (3, 2, 0, 646), (3, 10, 1, 648), (3, 10, 7, 677), (3, 10, 7, 680), (3, 10, 8, 683), (3, 10, 9, 660), (3, 10, 9, 684), (3, 10, 10, 662), (3, 10, 10, 681), (3, 10, 11, 664), (3, 10, 11, 669), (3, 10, 12, 666), (3, 10, 12, 698), (3, 10, 13, 666), (3, 10, 13, 704), (3, 10, 20, 663), (3, 11, 1, 648), (3, 11, 7, 677), (3, 11, 7, 680), (3, 11, 8, 683), (3, 11, 9, 660), (3, 11, 9, 684), (3, 11, 10, 662), (3, 11, 10, 681), (3, 11, 11, 664), (3, 11, 11, 669), (3, 11, 12, 666), (3, 11, 12, 698), (3, 11, 13, 666), (3, 11, 13, 704), (3, 12, 1, 648), (3, 12, 7, 677), (3, 12, 7, 680), (3, 12, 8, 683), (3, 12, 9, 660), (3, 12, 9, 684), (3, 12, 10, 662), (3, 12, 10, 681), (3, 12, 11, 664), (3, 12, 11, 669), (3, 12, 12, 666), (3, 12, 12, 698), (3, 12, 13, 666), (3, 12, 13, 704), (3, 13, 7, 677), (3, 13, 7, 680), (3, 13, 8, 683), (3, 13, 9, 660), (3, 13, 10, 662), (3, 13, 12, 698), (3, 13, 13, 704), (3, 13, 20, 663), (3, 21, 0, 691), (3, 24, 0, 688), (4, 1, 0, 723), (4, 2, 0, 724), (4, 9, 1, 790), (4, 9, 7, 767), (4, 9, 8, 769), (4, 9, 8, 782), (4, 9, 14, 758), (4, 9, 15, 759), (4, 9, 16, 774), (4, 9, 17, 781), (4, 9, 18, 789), (4, 10, 1, 790), (4, 10, 7, 767), (4, 10, 8, 769), (4, 10, 8, 782), (4, 10, 14, 758), (4, 10, 15, 759), (4, 10, 16, 774), (4, 10, 17, 781), (4, 10, 18, 789), (4, 10, 19, 763), (4, 11, 1, 790), (4, 11, 7, 767), (4, 11, 8, 769), (4, 11, 8, 782), (4, 11, 14, 758), (4, 11, 15, 759), (4, 11, 16, 774), (4, 11, 17, 781), (4, 11, 18, 789), (4, 12, 1, 790), (4, 12, 7, 767), (4, 12, 8, 769), (4, 12, 8, 782), (4, 12, 14, 758), (4, 12, 15, 759), (4, 12, 16, 774), (4, 12, 17, 781), (4, 12, 18, 789), (4, 13, 7, 767), (4, 13, 8, 769), (4, 13, 8, 784), (4, 13, 14, 758), (4, 13, 15, 759), (4, 13, 16, 776), (4, 13, 17, 781), (4, 13, 18, 789), (4, 13, 19, 766), (4, 13, 21, 754), (4, 14, 22, 770), (4, 14, 23, 777), (4, 15, 22, 770), (4, 15, 23, 777)))
    event=re.compile(r"^Test Case '-\[([A-Za-z0-9_.]+) ([A-Za-z0-9_]+)\]' (started|passed|failed)(?: \(([0-9]{1,5}\.[0-9]{1,6}) seconds\))?\.$")
    groups=dict(zip(TESTS,NT1_GROUPS))
    def read(row):
        m=event.fullmatch(row)
        if m and m[2] in groups and m[1]==TARGET+"."+groups[m[2]] and ((m[3]=="started")==(m[4] is None)):
            return m
    for row in prior:
        found=read(row.strip())
        if found:
            print("Test output Test Case",found[2],found[3]+(" ("+found[4]+" seconds)" if found[4] else ""),flush=True)
    pattern=re.compile(r"S20 ([1-4]) ([1-9][0-9]?) (0|[1-9][0-9]?) ([1-9][0-9]{0,3})")
    reasons=("ambiguous control","scroll host lost","no scroll area","horizontal clipping","unsafe scroll","unreachable after")
    report=re.compile(r"\b("+"|".join(re.escape(v) for v in reasons)+r")(?: ([0-9]{1,2}) drags)? line=([1-9][0-9]{0,3}) ([a-z0-9-]{1,35}) matches=([0-9]{1,3}) keyboard=([0-9]{1,2})\b")
    route=serial=0
    seen=set()
    for line in raw.splitlines():
        line=line.strip()
        if line.startswith("Test Case "):
            route=serial=0
            match=read(line)
            if match and match[3]=="started" and match[2] in names and match[2] not in seen:
                seen.add(match[2])
                route=names.index(match[2])+1
            continue
        if not route:continue
        if line.startswith("S20"):
            match=pattern.fullmatch(line)
            if not match:
                route=0
                continue
            owner,phase,key,site=map(int,match.groups())
            if owner!=route or (route,phase,key,site) not in valid or serial>=384:
                route=0
                continue
            serial+=1
            print("Session step",route,serial,phase,key,site,flush=True)
        elif "error:" in line:
            fault=report.search(line)
            if fault and fault[4] in selectors and (route,10,selectors.index(fault[4]),int(fault[3])) in valid:
                print("Session cause",route,serial,reasons.index(fault[1])+1,int(fault[2] or 0),
                      int(fault[3]),selectors.index(fault[4]),int(fault[5]),int(fault[6]),flush=True)
            route=0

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

def nt1_json(item):
    return json.dumps(item,sort_keys=True,separators=(",",":"),ensure_ascii=True,allow_nan=False)

def nt1_hash(item):
    return digest(nt1_json(item).encode("ascii"))

def nt1_parse(raw):
    # Xcode serial output for a single invocation. Never join two invocations.
    need(len(NT1_GROUPS)==len(TESTS),"NT1 method membership")
    native={f"Test Case '-[{TARGET}.{group} {test}]' ":i for i,(group,test)in
            enumerate(zip(NT1_GROUPS,TESTS),1)}
    need(len(native)==len(TESTS),"NT1 duplicate method")
    active=0;begun=set();seen=set();sessions=set();events=[];done=set();out=[]
    for index,row in enumerate(raw.splitlines(),1):
        line=row.strip()
        if line.startswith("Test Case "):
            match=re.fullmatch(r"(Test Case '-\[[A-Za-z0-9_.]+ [A-Za-z0-9_]+\]' )(started\.|passed \([0-9]+(?:\.[0-9]+)? seconds?\)\.)",line)
            need(match and match[1]in native,"NT1 unknown XCTest invocation")
            method=native[match[1]]
            if match[2]=="started.":
                need(not active and method not in seen,"NT1 repeated or nested case")
                seen.add(method);active=method;start=index;events=[]
            else:
                need(active==method,"NT1 wrong case")
                if active in NT1_ORDERS:
                    need(active in done,"NT1 missing terminal")
                    out.append([method,start,begin,events,finish,index,nt1_hash(session)])
                active=0
            continue
        if not line.startswith("NT1 "):continue
        match=NT1_RAW.fullmatch(line)
        need(match and active in NT1_ORDERS and active not in done,"NT1 misplaced marker")
        number=int(match[2]);stage=match[3]
        if stage=="begin":
            need(number==active and active not in begun and match[1]not in sessions,"NT1 reused method challenge")
            session=match[1];sessions.add(session);begun.add(active);begin=index
            continue
        need(active in begun and session==match[1],"NT1 mixed method challenge")
        order=NT1_ORDERS[active]
        if stage=="end":
            need(number==active and len(events)==3*len(order),"NT1 incomplete method")
            finish=index;done.add(active)
            continue
        k=len(events)
        need(k<3*len(order) and number==order[k//3],"NT1 wrong action")
        code=NT1_PHASES[stage]
        need(code==k%3+1 or (k%3==0 and code==4 and number in NT1_HELD),"NT1 wrong phase")
        events.append([index,number,code])
    need(not active and seen==ordinals() and done==(set(NT1_ORDERS) & ordinals()) and
         len(out)==len(done),"NT1 missing method")
    return out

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
    return args+['-showBuildTimingSummary','COMPILER_INDEX_STORE_ENABLE=NO']
def validate_title(out):
    rows=out["title"]
    steps=out["steps"]
    need(type(rows)is list and len(rows)<=96,"title sample count")
    ready=[11,18,789]; accepted=[12,18,789]
    need(steps.count(ready)<=1 and steps.count(accepted)<=1)
    if ready not in steps:
        need(not rows and accepted not in steps,"no samples outside ending-title")
        return
    n=steps.index(ready)+1
    stable=False
    prev=duration=0
    for index,row in enumerate(rows,1):
        need(not stable and type(row)is list and len(row)==6 and all(type(a)is int for a in row))
        site,i,mask,ms,x,y=row
        need(i==index and site==n and mask in (0,1,3,7,15) and duration<=ms<=1980000)
        need(duration<30000 and (i<=3 or duration<10000),"late sample")
        if mask==prev==15:
            need(0<=x<=16000000 and 0<=y<=16000000)
            stable=x<1024 and y<1024
        else:need(x==y==-1)
        duration=ms
        prev=mask
    if len(steps)>n:need(steps[n]==accepted and stable,"stable pair before unique")
    if out['events']==[0,1]:need(stable and accepted in steps,"missing title sequence")

def observe(ns,raw,out):
    # Numeric events only. Never release XCTest messages, labels, paths or attachments.
    out.update(title=[],stdout=sha(raw.encode()),events=[],steps=[],prompts=[],faults=[])
    for row in raw.splitlines():
        t=row.strip()
        if t.startswith("Test Case "):
            need(t.startswith(HEAD))
            hit=re.fullmatch(r"(started|passed|failed)(?: \([0-9.]+ seconds?\))?\.",t[len(HEAD):])
            need(hit and len(out["events"])<2)
            out["events"].append({"started":0,"passed":1,"failed":2}[hit[1]])
        elif t.startswith("CT20"):
            need(out["events"]==[0] and out["steps"][-1:]==[[11,18,789]] and len(out["title"])<96)
            need(re.fullmatch(r"CT20 [1-9][0-9]? [0-9]{1,2} [0-9]{1,7}(?: (?:-1|[0-9]{1,8})){2}",t))
            out["title"].append([len(out["steps"]),*map(int,t.split()[1:])])
        elif t.startswith("S20 "):
            need(out["events"]==[0] and re.fullmatch(r"S20 4(?: [0-9]{1,4}){3}",t) and len(out["steps"])<128)
            out["steps"].append(list(map(int,t.split()[2:])))
        elif t.startswith("RECHECK p134 "):
            need(out["events"]==[0] and re.fullmatch(r"RECHECK p134 [12] [012] (?:[0-9]{1,2} ){6}[0-9]{1,5}",t) and len(out["prompts"])<4)
            out["prompts"].append(list(map(int,t.split()[2:])))
        elif ("error:" in t or "timed out" in t.lower()) and len(out["faults"])<6:
            loc=re.search(r"\.swift:([1-9][0-9]{0,3})",t)
            # Keep process timeouts separate from control assertions.
            flags=[i for i,p in enumerate(("timeout|timed out","snapshot","query","assert|xctfail","hittable|unreachable|not stable","runner|disconnected|crashed"),1) if re.search(p,t,re.I)]
            out["faults"].append([int(loc[1]) if loc else 0,flags])
def validate_trace(ns,raw,out):
    nsbuf=io.StringIO()
    with contextlib.redirect_stdout(nsbuf):ns["session_markers"](raw,[])
    checked=["Session step 4 "+str(i)+" "+" ".join(map(str,x)) for i,x in enumerate(out["steps"],1)]
    need(checked==nsbuf.getvalue().splitlines() and ns["nt1_parse"](raw)==[])
    check_order(out)
def check_order(out):
    need(out["events"]==[0,1] and not out["faults"])
    # Require every original operation. The offscreen selector can use the original scroll path.
    need(len(out["prompts"])==2)
    for route,row in enumerate(out["prompts"],1):
        r,state,n,seen,hit,enabled,taps,changed,bits=row
        need((r,state,bits)==(route,1,0) and 1<=n<=18 and n>=seen>=hit>=enabled>=taps and changed<=max(0,taps-1))
    expected=[[1,0,723],[2,0,724]]
    def show(key,site,tap=None):
        expected.extend([[phase,key,site] for phase in (9,10,11,12)])
        if tap:expected.append([13,key,tap])
    def advance(key,line,count):
        expected.append([14,key,line])
        expected.extend([[13,21,754]]*count)
        expected.append([15,key,line])
    show(14,758,758);show(15,759,759)
    if [10,19,763] in out["steps"]:expected.append([10,19,763])
    expected.append([13,19,766])
    show(7,767,767);show(8,769,769)
    advance(22,770,out["prompts"][0][6])
    show(16,774,776)
    advance(23,777,out["prompts"][1][6])
    show(17,781,781);show(8,782,784);show(18,789,789);show(1,790)
    need(out["steps"]==expected)

def need(ok,why='record'):
    if not ok:raise ValueError(why)
def pack(v):return json.dumps(v,sort_keys=True,separators=(',',':'),allow_nan=False).encode()
def digest(data):return hashlib.sha256(data).hexdigest()
sha=digest
def chosen():return [NAME]
def ordinals():return {20}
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
    data=(repo/'c20phone.json').read_bytes()
    meta=json.loads(data)
    need(pack(meta)+b'\n'==data and digest(pack(meta))==ROOT_ID)
    targets={k:[NAME] for k in FAMILIES}
    need(meta['version']==VERSION and meta['build']==BUILD and meta['app']==APP and meta['branch']==BRANCH and
         meta['targets']==TARGETS and meta['selected']==targets and len(meta['production'])==114 and
         meta['ui']==meta['files']['Tests/FairiesUITests.swift']==NT1_UI and len(meta['files'])==115)
    entries={'neutral/'+k:v for k,v in meta['files'].items()}
    need(set(found)==set(entries)|{FLOW,'c20phone.py','c20phone.json'} and all(found[k]==v for k,v in entries.items()))
    yaml=(repo/FLOW).read_bytes();pin=found['c20phone.py'].encode()
    need(digest(yaml)==found[FLOW] and yaml.count(pin)==1 and digest(yaml.replace(pin,b'@@DRIVER@@'))==CONFIG_ID)
    return digest(pack(found))
def scope(e,ev):
    need(e['GITHUB_ACTIONS']=='true' and e['GITHUB_EVENT_NAME']=='push' and e['GITHUB_JOB']=='c20phone' and
         e['GITHUB_REF']=='refs/heads/'+BRANCH and e['GITHUB_RUN_ATTEMPT']=='1' and
         e['CHOICE20_CREATED']=='true' and e['RUNNER_ARCH']=='ARM64' and e['RUNNER_OS']=='macOS')
    run=e['GITHUB_RUN_ID'];commit=e['GITHUB_SHA']
    need(re.fullmatch('[1-9][0-9]{0,17}',run) and re.fullmatch('[a-f0-9]{40}',commit) and
         len(set(commit))>1 and commit!=APP and ev['created'] is True and ev['deleted'] is False and ev['forced'] is False
         and ev['after']==commit and ev['ref']==e['GITHUB_REF'] and ev['before']=='0'*40,'initial push')
    return int(run),commit
def identity(run,commit,tree):
    return dict(schema='c20phone-arm.1',workflow=FLOW,branch=BRANCH,version=VERSION,build=BUILD,engine=APP,
                input=tree,manifest=ROOT_ID,ui=NT1_UI,sha=commit,run=run,attempt=1,job='c20phone',admitted=0)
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
    devices=available_devices(sim)
    which={f:select_hardware(devices,f) for f in FAMILIES}
    need(tuple(which)==FAMILIES,'runtime')
    doc['runtime']=which['iPhone'][2]
    return which
def build(doc,root,tmp,device,end):
    doc['stage']='compile'
    args=build_request(device,tmp)
    proc=subprocess.run(args,cwd=root,stdin=subprocess.DEVNULL,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,
                        timeout=limit(end,840))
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
        sim('bootstatus',device,'-b',timeout=650)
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

def new(f):
    return dict(family=f,title=[],ready=[0,0,0,0,0],planKey="",method=20,stage='pending',status='incomplete',model='',runtime='',plan='',
                milliseconds=0,clean=False,exit=-1,events=[],prompts=[],steps=[],faults=[],stdout='',native='',summary=[],
                boundary=0)
def history(out):
    steps=out['steps']
    if [13,8,784] in steps:return 3
    if [12,8,782] in steps:return 2
    if [13,17,781] in steps:return 1
    return 0
def scan(raw,row):
    try:observe(globals(),raw,row)
    finally:row['boundary']=history(row)
def checknative(row,raw,summary,details,device):
    runtime=row['runtime']
    names=['passedTests','failedTests','skippedTests','totalTestCount']
    counts=[summary[k] for k in names]
    need(all(type(x)is int and x in (0,1) for x in counts))
    if 'devices' in details:
        need(len(details['devices'])==1 and matches_device(details['devices'][0],device,runtime))
    if row['exit']==0:
        need(verify_result(summary,details,device,runtime)==[NAME] and counts==[1,0,0,1])
    else:
        need(row['exit']==65 and row['events']==[0,2] and counts==[0,1,0,1] and summary['result']=='Failed')
        one,=summary['devicesAndConfigurations']
        need(matches_device(one['device'],device,runtime) and [one[k] for k in names[:3]]==[0,1,0])
        cases=[]
        def walk(n):
            if n.get('nodeType')=='Test Case':
                cases.append([n['name'].rsplit('/',1)[-1].split('(',1)[0],n['result']])
            for sub in n.get('children',[]):walk(sub)
        for node in details['testNodes']:walk(node)
        need(cases==[[NAME,'Failed']])
    row.update(native=digest(pack([summary,details])),summary=[row['exit'],*counts])
    validate_title(row)
    if row['exit']==0:
        validate_trace(globals(),raw,row)
        need(history(row)==3)
        row['status']='passed'
    else:row['status']='failed'
def lane(doc,row,root,tmp,registered,identity,stop,first_file):
    family=row['family']
    row['plan']=registered[1]
    device=identity[0]
    read,sim=readers(root,stop)
    need(row['ready'][0]==row['ready'][3]==1 and row['planKey']==plan_stamp(doc))
    cmd=test_request(device,tmp,registered,family)
    need(checked_file(tmp,registered)==first_file,'changed plan before XCTest')
    row['stage']='test'
    try:
        proc=subprocess.run(cmd,stdin=subprocess.DEVNULL,cwd=root,stdout=subprocess.PIPE,
                   stderr=subprocess.STDOUT,timeout=limit(stop-95,760))
    except subprocess.TimeoutExpired as ex:
        row['stage']='timeout'
        scan((ex.output or b'').decode('utf-8','replace'),row)
        return
    row['exit']=proc.returncode
    row['stage']='observe'
    raw=proc.stdout.decode('utf-8','replace')
    scan(raw,row)
    row['stage']='native'
    def result(what):
        return json.loads(read('xcrun','xcresulttool','get','test-results',what,'--path',cmd[-1],timeout=45))
    checknative(row,raw,result('summary'),result('tests'),device)
    need(checked_file(tmp,registered)==first_file,'changed plan after XCTest')
    row['stage']='done'
def pair(doc,root,tmp,start):
    stop=start+1930
    which=setup(doc,root,stop-260)
    registered=None
    for idx,row in enumerate(doc['lanes']):
        family=row['family']
        title,kind,runtime=which[family]
        row.update(model=title,runtime=runtime,stage='create')
        began=time.monotonic()
        read,sim=readers(root,stop-100)
        tag='Choice20-'+str(uuid.uuid4())
        owned=None
        try:
            before=available_devices(sim)
            device=str(uuid.UUID(sim('create',tag,kind,runtime))).upper()
            need(all(x['udid'].upper()!=device for a in before['devices'].values() for x in a))
            owned=(device,tag,kind,runtime)
            check_created(sim,*owned)
            end=stop-100
            row['stage']='boot'
            _,boot_sim=readers(root,end-48)
            with ThreadPoolExecutor(max_workers=1) as queue:
                boot=queue.submit(boot_once,row,boot_sim,device)
                if not idx:
                    registered,first_file=compile_owned(doc,root,tmp,device,end-48)
                ready=boot.result()
            row.update(plan=registered[1],planKey=plan_stamp(doc))
            if not ready or not boot_identity(row,boot_sim,owned):continue
            lane(doc,row,root,tmp,registered,owned,end,first_file)
        except Exception:
            if registered is None:raise
            row['status']='incomplete'
        finally:
            if owned is not None:
                _,clean=readers(root,min(stop,time.monotonic()+92))
                check_created(clean,*owned)
                try:
                    if row['stage']!='create':clean('shutdown',device,timeout=36)
                finally:
                    check_created(clean,*owned)
                    clean('delete',device,timeout=36)
                row['clean']=True
            row['milliseconds']=max(0,int((time.monotonic()-began)*1000))
    need(registered and checked_file(tmp,registered)==first_file)
    doc['stage']='done'
    doc['status']='passed' if all(r['status']=='passed' for r in doc['lanes']) else 'failed'
def save(doc,folder):
    payload=pack(dict(receipt=doc,digest=digest(pack(doc))))
    need(len(payload)<62000)
    dest=folder/'c20phone-arm.json'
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
        with tempfile.TemporaryDirectory(prefix='c20phone-arm-',dir=output) as temp:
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

