import hashlib,json,os,platform,plistlib,re,subprocess,sys,tempfile,time,uuid
from pathlib import Path
from collections import Counter
ROOT=Path(__file__).resolve().parent
ACTIVE_FAMILY='iPad'
ACTIVE=None
BRANCH='ci/engine-reader2-1311'
FLOW='.github/workflows/reader2-1311.yml'
APP='49b1e2c9c3034f95f48d65c06a921e33b3af2175'
VERSION='1.3.11'
BUILD=16
SCHEMA='reader2-arm.1'
ROOT_ID='3d475e1ec53c95d4ff6fd244317bc0deb1741cd7a7f19e5770d3a8d4c6b241f8'
CONFIG_ID='7e330aaf67843508b4f2b129603376060a86b96e7c9a5449daa55b658e293a9e'
META={'markers': {'6': [598, 599, 600, 776, 777, 781, 784, 787, 791, 794, 797, 801, 804, 807, 808, 809, 810, 811], '8': [598, 599, 600, 859, 860, 863, 868, 872, 876, 879, 884, 887, 890, 895, 900, 904, 905, 672, 675, 677, 906, 907, 910, 915, 920, 925, 929, 934, 938, 941, 946, 952, 957]}, 'held': [602, 603, 604, 605, 606, 607, 608, 609, 610, 802, 803, 810, 813, 814, 824, 825, 835, 839, 840], 'steps': {'6': [602, 603, 604, 605, 606, 607, 608, 609, 610], '8': [802, 803, 805, 807, 809, 810, 812, 813, 814, 816, 819, 824, 825, 827, 830, 833, 835, 837, 839, 840, 842, 846]}, 'methods': {'6': 'testThirdColdSettingsPagesAndExitCancellation', '8': 'testThirdFeatureGatesPersistAndQuickPromptsStayIndependent'}, 'plan': 'dd68fc2be99b5ad0c684128299babb88ab14c44ab9f5af6be3a5d528a7e72c51', 'ui': '78c92a2f7171b49dee4d423a4fe6e2ea0dbb9f1db84fd355dd17c2dd48db2e16'}
TARGETS={'iPad': [6, 8]}
IDS=(6, 8)
FAMILIES=('iPad',)
METHODS={int(k):v for k,v in META['methods'].items()}
def need(ok,why='record'):
    if not ok:raise ValueError(why)
def pack(v):return json.dumps(v,sort_keys=True,separators=(',',':'),allow_nan=False).encode()
def digest(data):return hashlib.sha256(data).hexdigest()
sha=digest
MODELS={"iPhone": ("iPhone 17 Pro",),
        "iPad": ("iPad Pro 11-inch (M5)","iPad Pro 11-inch (M4)",
                 "iPad Pro 13-inch (M5)","iPad Pro 13-inch (M4)")}
TESTS=('testReader10RateAndHideReturnToPrompt', 'testReader10GenericFirstChoiceAndDirectory', 'testReader10HelpTextZoomAndFreshVisit', 'testColdSettingsFirstHit', 'testColdSettingsStable', 'testThirdColdSettingsPagesAndExitCancellation', 'testThirdTwentyPresetsRestoreWithoutCrossTalk', 'testThirdFeatureGatesPersistAndQuickPromptsStayIndependent', 'testCutinAndTextPlacementResetOnlyCurrentLayer', 'testFontScrollThumbSelectionAndDefault')
TARGET="FairiesUITests"
UI_FILE="Tests/FairiesUITests.swift"
SCOPES={'iPad': ['testThirdColdSettingsPagesAndExitCancellation', 'testThirdFeatureGatesPersistAndQuickPromptsStayIndependent']}
ORDINAL=None
NT1_SUITE='r10reader'
NT1_ORDERS={1: [106, 110, 112, 113, 114], 2: [202, 206, 208, 210, 211, 212], 7: [703, 704, 705, 706, 707, 708, 709, 710, 711, 712, 713, 714, 715, 716, 717, 718, 719, 720, 721, 722, 723, 725, 726]}
NT1_HELD=(703, 704, 705, 706, 707, 708, 709, 710, 711, 712, 713, 714, 715, 716, 717, 718, 719, 720, 721, 722, 723, 725, 726)
NT1_GROUPS=('IndependentReader10', 'IndependentReader10', 'IndependentReader10', 'IndependentSettings10', 'IndependentSettings10', 'IndependentSettings10', 'IndependentSettings10', 'IndependentSettings10', 'IndependentSettings10', 'IndependentSettings10')
NT1_UI='78c92a2f7171b49dee4d423a4fe6e2ea0dbb9f1db84fd355dd17c2dd48db2e16'
NT1_PHASES={"before":1,"action":2,"result":3,"held":4}
NT1_RAW=re.compile(r"NT1 ([1-9][0-9]{15}) ([1-9][0-9]{0,3}) (begin|before|action|result|held|end)")
SM1_PLAN='dd68fc2be99b5ad0c684128299babb88ab14c44ab9f5af6be3a5d528a7e72c51'
SM1_HELD=[602, 603, 604, 605, 606, 607, 608, 609, 610, 802, 803, 810, 813, 814, 824, 825, 835, 839, 840]
SM1_ORDER={6: [602, 603, 604, 605, 606, 607, 608, 609, 610], 8: [802, 803, 805, 807, 809, 810, 812, 813, 814, 816, 819, 824, 825, 827, 830, 833, 835, 837, 839, 840, 842, 846]}
SM1_JOINED={6: [602, 603, 604, 605, 606, 607, 608, 609, 610], 8: [802, 803, 805, 807, 809, 810, 812, 813, 814, 816, 819, 824, 825, 827, 830, 833, 835, 837, 839, 840, 842, 846]}
def chosen():
    methods=SCOPES[ACTIVE_FAMILY]
    need(0<len(methods)==len(set(methods)) and set(methods)<=set(TESTS),"invalid focused test selection")
    if ORDINAL is not None:
        need(type(ORDINAL) is int and ORDINAL in (6,8) and TESTS[ORDINAL-1] in methods,"unexpected ordinal")
        return [TESTS[ORDINAL-1]]
    return methods
def ordinals():
    return {TESTS.index(name)+1 for name in chosen()}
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
            *["-only-testing:"+TARGET+"/"+NT1_GROUPS[i-1]+"/"+TESTS[i-1] for i in sorted(ordinals())],
            "-derivedDataPath",str(scratch/"DerivedData"),"-resultBundlePath",str(result),
            "-jobs","3","COPY_PHASE_STRIP=NO","STRIP_INSTALLED_PRODUCT=NO"]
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
def sm1_decode(raw,records,proof):
    # The enclosing runner has already accepted the entire XCTest result.
    lines=raw.splitlines()
    need(proof['records']==nt1_hash(records) and proof['n']==len(records) and
         proof['lines']==len(lines) and digest(raw.encode('utf8'))==proof['stdout'],'SM1 parent')
    requested={i for i in ordinals()}
    need(requested=={ORDINAL} and ORDINAL in (6,8) and set(SM1_ORDER)=={6,8},'SM1 scope')
    anchors={f"Test Case '-[{TARGET}.{NT1_GROUPS[i-1]} {TESTS[i-1]}]' ":i for i in requested}
    nt={row[0]:row for row in records}
    need(set(nt)==requested.intersection(NT1_ORDERS) and len(nt)==len(records),'SM1 NT1 mix')
    rows=[];seen=set();tokens=set();active=None
    for index,line in enumerate(lines,1):
        t=line.strip()
        if t.startswith('Test Case '):
            hit=re.fullmatch(r"(Test Case '-\[[A-Za-z0-9_.]+ [A-Za-z0-9_]+\]' )(started\.|passed \([0-9]+(?:\.[0-9]+)? seconds?\)\.)",t)
            need(hit and hit[1] in anchors,'SM1 invocation')
            code=anchors[hit[1]]
            if hit[2]=='started.':
                need(not active and code not in seen,'SM1 repeated')
                active=code;seen.add(code);opened=index;start=finish=0;stream=[];token=None
            else:
                need(active==code and finish and opened<start<finish<index,'SM1 unfinished')
                if code in nt:
                    _,outer,left,markers,right,bound,_=nt[code]
                    need((opened,index)==(outer,bound) and left<start<finish<right,'SM1 separate invocation')
                    joined=sorted(stream+markers)
                    need([k for _,k,_ in joined]==[k for k in SM1_JOINED[active] for _ in range(3)],'SM1 crossed NT1')
                rows.append([code,opened,start,stream,finish,index,nt1_hash(token)])
                active=None
            continue
        if not t.startswith('SM1'):continue
        h=re.fullmatch(r'SM1 ([1-9][0-9]{15}) ([1-9]) (0|[1-9][0-9]{2,4}) (begin|before|held|action|result|end)',t)
        need(h and int(h[2])==active and not finish,'SM1 misplaced')
        k=int(h[3]);phase=h[4]
        if phase=='begin':
            need(not start and not k and h[1] not in tokens,'SM1 reused')
            start=index;token=h[1];tokens.add(token)
            continue
        need(start and token==h[1],'SM1 mixed')
        order=SM1_ORDER[active]
        j=len(stream)
        if phase=='end':
            need(not k and j==3*len(order),'SM1 incomplete')
            finish=index
            continue
        stage=NT1_PHASES[phase]
        need(j<3*len(order) and k==order[j//3] and
             (stage==j%3+1 or (not j%3 and stage==4 and k in SM1_HELD)),'SM1 order')
        stream.append([index,k,stage])
    need(not active and seen==requested and len(rows)==len(seen),'SM1 missing method')
    header=dict(version=1,plan=SM1_PLAN,ui=NT1_UI,parent=nt1_hash(proof),records=nt1_hash(rows),n=len(rows))
    return header,rows
def require_metal(execute):
    probe=("xcrun","--no-cache","--sdk","iphonesimulator","metal","--version")
    code,_=execute(*probe,timeout=90)
    if code==0:
        metal_trace([0])
        return False
    # A nonzero install status is inconclusive. Only the exact second simulator probe settles readiness.
    install,_=execute("xcodebuild","-downloadComponent","metalToolchain",timeout=600)
    again,_=execute(*probe,timeout=90)
    metal_trace([code,install,again])
    need(again==0,"Metal compiler still missing after component setup")
    return True
def nt1_record(raw,summary,details,family,attempt,device,device_type,runtime):
    # The original verify_result has already validated every method, this
    # simulator's actual device identifier and OS. Require exact family as well.
    need(family in MODELS and re.fullmatch(r"com\.apple\.CoreSimulator\.SimDeviceType\."+family+r"-[A-Za-z0-9.-]+",device_type),
         "NT1 wrong device family")
    need(type(attempt)is int and attempt in ((1,2)if family=="iPhone"else (1,)),"NT1 attempt")
    need(matches_device(summary["devicesAndConfigurations"][0]["device"],device,runtime),"NT1 simulator changed")
    if "devices"in details:
        need(len(details["devices"])==1 and matches_device(details["devices"][0],device,runtime),"NT1 inconsistent result devices")
    run,commit=ACTIVE
    run=str(run)
    retry='1'
    manifest=digest((ROOT/'reader2.json').read_bytes())
    need(digest((ROOT/'neutral'/UI_FILE).read_bytes())==NT1_UI and manifest==digest(pack(json.loads((ROOT/'reader2.json').read_bytes()))+b'\n'))
    records=nt1_parse(raw)
    proof=dict(v=1,n=len(records),lines=len(raw.splitlines()),attempt=attempt,
               key=nt1_hash([SCHEMA,FLOW,'both',ORDINAL,NT1_SUITE,run,int(retry),commit,family,runtime,manifest,NT1_UI]),
               stdout=digest(raw.encode("utf8")),native=nt1_hash([summary,details]),records=nt1_hash(records))
    return proof,records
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
    return plan,sha(payload)
def group(n):return ('IndependentReader10' if n in (1,3) else 'IndependentSettings10')
def selector(n):return '-only-testing:'+TARGET+'/'+group(n)+'/'+METHODS[n]
def build_cmd(ns,device,scratch):
    ns['ORDINAL']=None
    cmd=ns['invocation'](device,scratch)
    need([x for x in cmd if x.startswith(('-only-testing','-skip-testing'))]==[selector(i) for i in IDS])
    cmd=[x for x in cmd if not x.startswith('-only-testing:')]
    cmd[1]='build-for-testing'
    cmd[cmd.index('-resultBundlePath')+1]=str(scratch/'build.xcresult')
    need(not (scratch/'build.xcresult').exists())
    return cmd+['COMPILER_INDEX_STORE_ENABLE=NO']
def test_cmd(ns,device,scratch,n,attempt,registered):
    need(type(n)is int and n in IDS and type(attempt)is int and attempt in (1,2))
    need(_test_plan(scratch)==registered)
    ns['ORDINAL']=n
    original=ns['invocation'](device,scratch,attempt)
    need([x for x in original if x.startswith(('-only-testing','-skip-testing'))]==[selector(n)])
    path=scratch/('ipad-%d-%d.xcresult'%(n,attempt))
    need(not path.exists() and not path.is_symlink())
    return ['xcodebuild','test-without-building','-xctestrun',str(registered[0]),
            '-destination',original[original.index('-destination')+1],'-destination-timeout','180',
            '-parallel-testing-enabled','NO',selector(n),'-resultBundlePath',str(path)]
def marks(n,raw,summary):
    points=[];sites=[];issues=[]
    terms=('SM1 tab','selected page','SM1 wrong target','SM1 absent action','cold settings target',
           'timed out','failed -','XCTAssert','precondition','test crashed','signal','runner exited',
           'not hittable','no matches','missing','failed to launch','application under test','SM1',
           'not reachable','not running','background','snapshot','SpringBoard')
    def issue(s):
        flags=[i+1 for i,x in enumerate(terms) if x.lower() in s.lower()]
        m=re.search(r'(?:FairiesUITests\.swift:|\bline=)(\d{1,4})\b',s)
        row=[int(m[1]) if m else 0,flags]
        if (m or flags) and row not in issues and len(issues)<10:issues.append(row)
    invalid=False
    for i,line in enumerate(raw.splitlines(),1):
        line=line.strip()
        if line.startswith('RP10 '):
            m=re.fullmatch(r'RP10 ([68]) (\d{3})',line)
            if m and int(m[1])==n and len(points)<60:points.append([i,int(m[2])])
            else:invalid=True
        elif line.startswith('SM1 '):
            m=re.fullmatch(r'SM1 [1-9]\d{15} ([68]) (0|\d{3}) (begin|before|action|result|held|end)',line)
            if m and int(m[1])==n and len(sites)<80:
                sites.append([i,int(m[2]),('begin','before','action','result','held','end').index(m[3])])
            else:invalid=True
        elif any(x in line for x in ('error:', 'XCTAssert','XCTFail','timed out','Precondition failed','runner exited')):
            issue(line[:4096])
    for item in (summary.get('testFailures') or [])[:8]:
        if isinstance(item,dict):issue(str(item.get('failureText',''))[:4096])
    return dict(points=points,sites=sites,issues=issues,invalid=invalid)
def verify_points(n,trace,row):
    tag,begin,opened,steps,closed,finish,token=row
    need(tag==n and begin<opened<closed<finish and not trace['invalid'])
    pts=trace['points']
    need([v for _,v in pts]==META['markers'][str(n)])
    need(all(opened<i<closed for i,v in pts))
    need(trace['sites']==[[opened,0,0],*steps,[closed,0,5]])
    armIds=META['markers']['6'][4:13] if n==6 else [860,863,868,872,876,879,884,887,890,895,900,907,910,915,920,925,929,934,938,941,946,952]
    for k,arm in enumerate([p for p,v in pts if v in armIds]):
        need(arm<steps[k*3][0] and (not k or steps[k*3-1][0]<arm))
def build_hints(raw):
    rows=[]
    names=sorted(p for p in json.loads((ROOT/'reader2.json').read_bytes())['files'] if p.endswith('.swift'))
    for s in raw.decode('utf-8','replace').splitlines():
        m=re.search(r'(\w+\.swift):([0-9]{1,5}):([0-9]{1,4}): error: (.*)',s)
        if not m:continue
        file=next((i+1 for i,v in enumerate(names) if v.endswith('/'+m[1])),0)
        terms=('cannot find','cannot infer','has no member','type of expression','missing argument',
               'does not conform','main actor','unavailable','cannot convert','ambiguous')
        row=[file,int(m[2]),int(m[3]),next((i+1 for i,k in enumerate(terms) if k in m[4].lower()),0)]
        if row not in rows:rows.append(row)
        if len(rows)==10:break
    return rows
def classify(ns,n,attempt,device,kind,runtime,raw,code,summary,details):
    need(type(code)is int and code in (0,65) and ns['ordinals']()=={n})
    passed=code==0
    state='passed' if passed else 'failed'
    wanted=[1,0,0,1] if passed else [0,1,0,1]
    keys=('passedTests','failedTests','skippedTests','totalTestCount')
    counts=[summary[k] for k in keys]
    need(all(type(v)is int for v in counts) and counts==wanted and summary['result']==state.title())
    target,=summary['devicesAndConfigurations']
    for part in (summary,target):
        need(all(type(part[k])is int and part[k]==v for k,v in zip(keys[:3],wanted[:3])))
        need(type(part.get('expectedFailures',0))is int and part.get('expectedFailures',0)==0)
        need(not any(part.get(k) for k in ('errors','crashes','testErrors')))
    need(ns['matches_device'](target['device'],device,runtime))
    if 'devices' in details:
        machine,=details['devices']
        need(ns['matches_device'](machine,device,runtime) and machine['osVersion']==target['device']['osVersion'])
    tests=[]
    def walk(node):
        if node.get('nodeType')=='Test Case':
            tests.append([node['name'].rsplit('/',1)[-1].split('(',1)[0],node['result']])
        for child in node.get('children',[]):walk(child)
    for node in details['testNodes']:walk(node)
    need(tests==[[METHODS[n],state.title()]])
    prefix="Test Case '-["+TARGET+"."+group(n)+" "+METHODS[n]+"]' "
    events=[]
    for index,line in enumerate(raw.splitlines(),1):
        line=line.strip()
        if not line.startswith('Test Case '):continue
        hit=re.fullmatch(re.escape(prefix)+r'(started|passed|failed)(?: \([0-9]+(?:\.[0-9]+)? seconds?\))?\.',line)
        need(hit)
        events.append([index,n,hit[1]])
    need([v[2]for v in events]==['started',state])
    proof,records=None,[]
    if passed:
        need(ns['verify_result'](summary,details,device,runtime)==[METHODS[n]])
        proof,records=ns['nt1_record'](raw,summary,details,'iPad',attempt,device,kind,runtime)
    sm=None;actions=[]
    if passed:
        need(records==[] and not summary.get('testFailures') and not details.get('testFailures'))
        sm,actions=ns['sm1_decode'](raw,records,proof)
        need(len(actions)==1 and actions[0][0]==n)
        trace=marks(n,raw,summary)
        verify_points(n,trace,actions[0])
    return dict(sm=sm,actions=actions,code=code,counts=counts,events=events,stdout=sha(raw.encode()),native=nt1_hash([summary,details]),
                status=state,proof=proof,records=records)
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
    data=(repo/'reader2.json').read_bytes()
    meta=json.loads(data)
    need(pack(meta)+b'\n'==data and digest(pack(meta))==ROOT_ID)
    targets={'iPad':[METHODS[n] for n in IDS]}
    need(meta['version']==VERSION and meta['build']==BUILD and meta['app']==APP and meta['branch']==BRANCH and
         meta['targets']==TARGETS and meta['selected']==targets and len(meta['production'])==114 and
         meta['ui']==meta['files']['Tests/FairiesUITests.swift']==NT1_UI and len(meta['files'])==115)
    entries={'neutral/'+k:v for k,v in meta['files'].items()}
    need(set(found)==set(entries)|{FLOW,'reader2.py','reader2.json'} and all(found[k]==v for k,v in entries.items()))
    yaml=(repo/FLOW).read_bytes();pin=found['reader2.py'].encode()
    need(digest(yaml)==found[FLOW] and yaml.count(pin)==1 and digest(yaml.replace(pin,b'@@DRIVER@@'))==CONFIG_ID)
    return digest(pack(found))
def scope(e,ev):
    need(e['GITHUB_ACTIONS']=='true' and e['GITHUB_EVENT_NAME']=='push' and e['GITHUB_JOB']=='reader2' and
         e['GITHUB_REF']=='refs/heads/'+BRANCH and e['GITHUB_RUN_ATTEMPT']=='1' and
         e['READER2_CREATED']=='true' and e['RUNNER_ARCH']=='ARM64' and e['RUNNER_OS']=='macOS')
    run=e['GITHUB_RUN_ID'];commit=e['GITHUB_SHA']
    need(re.fullmatch('[1-9][0-9]{0,17}',run) and re.fullmatch('[a-f0-9]{40}',commit) and
         len(set(commit))>1 and commit!=APP and ev['created'] is True and ev['deleted'] is False and ev['forced'] is False
         and ev['after']==commit and ev['ref']==e['GITHUB_REF'] and ev['before']=='0'*40,'initial push')
    return int(run),commit
def identity(run,commit,tree):
    return dict(schema='reader2-arm.1',workflow=FLOW,branch=BRANCH,version=VERSION,build=BUILD,engine=APP,
                input=tree,manifest=ROOT_ID,ui=NT1_UI,sha=commit,run=run,attempt=1,job='reader2',admitted=0)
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
def save(doc,folder):
    payload=pack(dict(receipt=doc,digest=digest(pack(doc))))
    need(len(payload)<62000)
    dest=folder/'reader2-arm.json'
    with dest.open('xb') as f:f.write(payload+b'\n')
    print('ARMRECEIPT '+payload.decode(),flush=True)

def metal_trace(codes):
    need(codes==[0] or len(codes)==3)
def setup(doc,root,end):
    need(platform.system()=='Darwin' and platform.machine()=='arm64')
    os.environ['DEVELOPER_DIR']=developer()
    read,sim=readers(root,end)
    version=re.fullmatch(r'Xcode (26(?:\.\d+){0,2})',read('xcodebuild','-version').splitlines()[0])
    sdk=read('xcrun','--sdk','iphonesimulator','--show-sdk-version')
    need(version and re.fullmatch(r'26(?:\.\d+){0,2}',sdk))
    doc.update(xcode=version[1],sdk=sdk,stage='metal')
    def component(*cmd,timeout):
        try:answer=0,read(*cmd,timeout=min(timeout,150))
        except subprocess.CalledProcessError as exc:answer=exc.returncode,exc.stdout
        except subprocess.TimeoutExpired:
            doc['metal'].append(-900)
            raise
        doc['metal'].append(answer[0])
        return answer
    require_metal(component)
    doc['stage']='model'
    return available_devices(sim)

def current():
    return scope(os.environ,json.loads(Path(os.environ['GITHUB_EVENT_PATH']).read_bytes()))
def one_test(root,scratch,plan,owned,n,end):
    read,sim=readers(root,end)
    device,tag,kind,runtime=owned
    row=dict(ordinal=n,status='incomplete',invalid=True,ms=0,attempt=0,trace=marks(n,'',{}))
    try:
        check_created(sim,*owned,booted=True)
        cmd=test_cmd(globals(),device,scratch,n,1,plan)
        need(current()==ACTIVE)
        start=time.monotonic()
        row['attempt']=1
        try:
            out=subprocess.run(cmd,cwd=root,stdin=subprocess.DEVNULL,stderr=subprocess.STDOUT,stdout=subprocess.PIPE,
                               text=True,errors='replace',timeout=limit(end-25,700))
        except subprocess.TimeoutExpired as exc:
            if exc.stdout:row['trace']=marks(n,exc.stdout.decode('utf8','replace'),{})
            raise
        finally:
            row['ms']=int((time.monotonic()-start)*1000)
        row['trace']=marks(n,out.stdout,{})
        def get(part):
            return json.loads(read('xcrun','xcresulttool','get','test-results',part,'--path',cmd[-1]))
        summary=get('summary')
        details=get('tests')
        row['trace']=marks(n,out.stdout,summary)
        check_created(sim,*owned,booted=True)
        result=classify(globals(),n,1,device,kind,runtime,out.stdout,out.returncode,summary,details)
        need(_test_plan(scratch)==plan and current()==ACTIVE)
        del row['invalid']
        row.update(result)
    except (ValueError,KeyError,TypeError,IndexError,AssertionError,subprocess.SubprocessError,OSError):
        pass
    return row
def pair(doc,root,scratch,start):
    stop=start+1400
    end=stop-65
    before=setup(doc,root,end-390)
    model,kind,runtime=select_hardware(before,'iPad')
    doc.update(model=model,runtime=runtime,stage='create')
    read,sim=readers(root,end)
    tag='Reader2-'+str(uuid.uuid4())
    device=str(uuid.UUID(sim('create',tag,kind,runtime))).upper()
    need(all(x['udid'].upper()!=device for a in before['devices'].values() for x in a))
    owned=(device,tag,kind,runtime)
    check_created(sim,*owned)
    try:
        doc['stage']='boot'
        sim('boot',device)
        doc['stage']='compile'
        cmd=build_cmd(globals(),device,scratch)
        build=subprocess.run(cmd,cwd=root,stdin=subprocess.DEVNULL,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,
                             timeout=limit(end-295,800))
        doc['compile']=build.returncode
        doc['errors']=build_hints(build.stdout)
        build.check_returncode()
        doc['stage']='plan'
        plan=_test_plan(scratch)
        doc['plan']=plan[1]
        sim('bootstatus',device,timeout=180)
        check_created(sim,*owned,booted=True)
        doc['stage']='ready'
        for idx,n in enumerate(IDS):
            now=time.monotonic()
            deadline=now+(end-now)/(2-idx)
            doc['rows'].append(one_test(root,scratch,plan,owned,n,deadline))
        need(_test_plan(scratch)==plan)
    finally:
        _,clean=readers(root,stop)
        check_created(clean,*owned)
        try:
            clean('shutdown',device,timeout=20)
        finally:
            check_created(clean,*owned)
            clean('delete',device,timeout=20)
            doc['clean']=True
    doc['stage']='complete'
    doc['status']='passed' if all(r['status']=='passed' for r in doc['rows']) else 'failed'
def main():
    global ACTIVE
    start=time.monotonic()
    need(sys.platform=='darwin' and sys.flags.isolated and sys.dont_write_bytecode and len(sys.argv)==1)
    need(Path(os.environ['GITHUB_WORKSPACE']).resolve(strict=True)==ROOT)
    output=Path(os.environ['RUNNER_TEMP']).resolve(strict=True)
    need(not output.is_relative_to(ROOT))
    ACTIVE=current()
    run,commit=ACTIVE
    need(readers(ROOT,start+20)[0]('/usr/bin/git','rev-parse','HEAD')==commit)
    tree=inventory(ROOT)
    doc=dict(identity(run,commit,tree),status='incomplete',stage='xcode',runtime='',xcode='',sdk='',
             metal=[],compile=-1,plan='',errors=[],rows=[],model='',clean=False)
    try:
        with tempfile.TemporaryDirectory(prefix='reader2-arm-',dir=output) as temp:
            scratch=Path(temp).resolve()
            root=scratch/'project'
            for k,pin in json.loads((ROOT/'reader2.json').read_bytes())['files'].items():
                data=(ROOT/'neutral'/k).read_bytes()
                need(digest(data)==pin)
                dst=root/k
                dst.parent.mkdir(parents=True,exist_ok=True)
                with dst.open('xb') as f:f.write(data)
            pair(doc,root,scratch,start)
    except Exception:
        doc['status']='incomplete'
    need(inventory(ROOT)==tree and current()==ACTIVE)
    save(doc,output)
    return 0 if doc['status']=='passed' else 1
if __name__=='__main__':
    try:rc=main()
    except Exception:rc=2
    raise SystemExit(rc)

