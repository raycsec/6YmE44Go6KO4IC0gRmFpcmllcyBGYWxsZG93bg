"""Text-only iOS simulator regression. No device build, export, uploads or credentials."""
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
BRANCH="refs/heads/ci/engine-ipad-reader-136"
WORKFLOW=".github/workflows/simcheck.yml"
MANIFEST="simcheck-files.json"
MODELS={"iPhone": ("iPhone 17 Pro",),
        "iPad": ("iPad Pro 11-inch (M5)","iPad Pro 11-inch (M4)",
                 "iPad Pro 13-inch (M5)","iPad Pro 13-inch (M4)")}
TESTS=(
    "testParentMenuAndDirectButtons",
    "testLandscapeOnPortraitLaunchAndRotation",
    "testTapSwipesAndAutomaticStopsAtChoice",
    "testFocusedChoiceDoesNotOverrideTouch",
    "testRouteReplayRestoresCatalogueAndOriginalLine",
    "testNormalAndQuickSaveIsolation",
    "testResumeAndRestartBothArchiveProgress",
    "testReplayHistoryAndAutomaticRequestMissingClips",
    "testDialogueLayoutHideRestoreAndReset",
    "testTimingLevelsAndRestart",
    "testSettingsOptionsPersistAndFeedPreview",
)
TARGET="FairiesUITests"
UI_FILE="Tests/FairiesUITests.swift"


def need(value,message):
    if not value:
        raise ValueError(message)


def digest(data):
    return hashlib.sha256(data).hexdigest()


def inventory(root):
    """Compare every tracked input, ignoring only the checkout's metadata."""
    found={}
    for item in root.iterdir():
        if item.name==".git":
            continue
        for path in (item,*item.rglob("*")):
            need(not path.is_symlink() and path.resolve()==path.absolute(),"linked fixture")
            if path.is_dir():
                continue
            need(path.is_file(),"unexpected non-file fixture")
            name=path.relative_to(root).as_posix()
            if name!=MANIFEST:
                found[name]=digest(path.read_bytes())
    return found


LOCALE_HASHES={
    "Settings.bundle/Root.plist": "d23d7e9a3b7b24f76889ff6c24d844382933116d6d9e0817a5293198f170167d",
    "Settings.bundle/ja.lproj/Root.strings": "b0b90035be2e906122ebee98cd3c9b240b7224b42244e31e9a5e660b791296df",
    "Settings.bundle/zh-Hans.lproj/Root.strings": "4da26aa623a6e5ac91b2700264d69b1a01e059d2fc14e63b323cb993cef0a53f",
    "ja.lproj/AppShortcuts.strings": "bfaa408c61a7bf2bb0232ce9a6e94758990b786f6233c096027fbd24b098de60",
    "ja.lproj/InfoPlist.strings": "2943cbd0c1975727fb62a507a7092fb676244b721f7d84ad11407e1fd8b44410",
    "ja.lproj/Localizable.strings": "6aca0c295f76565a91a2af014e7211d4b57d76512b8f1e639077fc5ebb1841e6",
    "zh-Hans.lproj/AppShortcuts.strings": "2c1fd67c528f57b426e23757d127c822b41104803c38246c34d3a99d1de33a3c",
    "zh-Hans.lproj/InfoPlist.strings": "c94881c2584ce570a39a6059dd4c39a9ddee388b68bf8a45d35a7136f544dbe2",
    "zh-Hans.lproj/Localizable.strings": "4c10988f19fb8802e203b50e5a57c3546c16fbe2858b7b87f011e4ddc1b3c19d"
}


def verify(root):
    found=inventory(root)
    listed=json.loads((root/MANIFEST).read_bytes())
    need(found==listed["files"] and listed["tests"]==list(TESTS),"stale simulator inventory")
    names=[p for p in found if p.startswith(".github/")]
    need(names==[WORKFLOW],"unexpected second workflow")
    need([p for p in found if p.startswith("Tests/")]==[UI_FILE],"unexpected test target")
    need([p for p in found if p.startswith("Content/")]==["Content/README.txt"],"unexpected content")
    need(found.get("Sources/HalfRows.h")=="707d712b80f3fcd7539aa5c6ebc5db9717c42d9faabc6316902590579e6311e2","native header changed")
    need(all(found.get(path)==pin for path,pin in LOCALE_HASHES.items()),"changed or missing language resources")
    need(all(name in LOCALE_HASHES or name in {"Sources/HalfRows.h","run_simcheck.py","Info.plist",WORKFLOW,UI_FILE,"Content/README.txt",
                      "Assets.xcassets/Contents.json","Assets.xcassets/AppIcon.appiconset/Contents.json",
                      "Assets.xcassets/AppIcon.appiconset/Icon.png","Settings.bundle/Root.plist",
                      "Fairies.xcodeproj/project.pbxproj","Fairies.xcodeproj/xcshareddata/xcschemes/Fairies.xcscheme",
                      "Fairies.xcodeproj/xcshareddata/xcschemes/FairiesChecks.xcscheme"}
             or re.fullmatch(r"Sources/[A-Za-z0-9_]+\.(?:swift|metal)",name) for name in found),"unexpected file")
    sample=(root/"Sources/Demo.swift").read_text("utf8")
    demo=(root/"Sources/SimulatorChecks.swift").read_text("utf8")
    ui=(root/UI_FILE).read_text("utf8")
    need(tuple(re.findall(r"\bfunc\s+(test\w+)\s*\(",ui))==TESTS,"test inventory mismatch")
    need(not re.search(r"(?i)\btone\s*\(|\bpitchProof\s*\(|\bUIGraphics|AVAudio|AVAssetWriter|-VoiceProof|"
                       r"-LaunchVoiceProof|-RenderProof|-PhotoProof|-MediaDemo|\.mlmodel|\.m4a|\.aiff|\.mp3|\.wav|\.png",
                       sample+demo+ui),"non-text test source")
    need('"-SessionCheck"' in ui and '"-SpeechLocalMandarin","NO"' in ui and
         '"FAIRIES_SIMULATOR_PROFILE"' in ui and UI_FILE in found,"session not isolated")
    return digest((root/MANIFEST).read_bytes())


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


def explain(record, code):
    """Only emit XCTest identifiers, counters and bounded diagnostic text for this neutral fixture."""
    counts={k:record.get(k) for k in ("result","passedTests","failedTests","skippedTests","totalTestCount")}
    print("Result",code,json.dumps(counts,sort_keys=True),flush=True)
    # Avoid dumping test logs or device identifiers when Xcode changes schema.
    for report in record.get("devicesAndConfigurations",[])[:2]:
        keys=("passedTests","failedTests","skippedTests","expectedFailures")
        machine=report.get("device",{})
        print("Result target",json.dumps({key:report.get(key) for key in keys},sort_keys=True),
              clean(str(machine.get("platform"))),clean(str(machine.get("osVersion"))),flush=True)
    for issue in record.get("testFailures",[])[:14]:
        line=str(issue.get("testName",""))+" "+str(issue.get("failureText",""))
        print("Test issue",clean(line),flush=True)

def clean(line):
    if re.search(r'(?i)token|authorization|extraheader|secret|password|keychain|bearer',line):
        return "[redacted]"
    text=re.sub(r"[\x00-\x1f\x7f]"," ",line)
    return re.sub(r"(?:https?\S+|[a-zA-Z0-9+/=_-]{70,}|/\S+/([A-Za-z0-9_-]+\.(?:swift|m))(?=:))",
                  lambda m:m[1] or "…",text).replace("::","·")[:420]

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


AX_FAILURE=("The test runner failed to initialize for UI testing. "
            "(Underlying Error: Timed out waiting for AX loaded notification)")
AX_COUNTS=dict(passedTests=0,failedTests=1,skippedTests=0,expectedFailures=0)


def startup_failure(summary,details,raw,device,runtime):
    """Fail closed unless the sole failure is XCTest's pre-test AX handshake."""
    def counts(item):
        return all(type(item.get(k)) is int and item[k]==v for k,v in AX_COUNTS.items())
    try:
        if (summary["result"]!="Failed" or type(summary["totalTestCount"]) is not int or
                summary["totalTestCount"]!=1 or not counts(summary) or not raw.strip()):
            return False
        report,=summary["devicesAndConfigurations"]
        issue,=summary["testFailures"]
        if (not counts(report) or not matches_device(report["device"],device,runtime)
                or not re.fullmatch(r"26(?:\.\d+){1,2}",report["device"]["osVersion"])):
            return False
        if (report.get("testFailures") or details.get("testFailures") or
                any(block.get(k) for block in (summary,report,details) for k in
                    ("errors","issues","failures","otherFailures","buildErrors","testErrors","crashes"))):
            return False
        match=re.fullmatch(r"("+re.escape(TARGET)+r"-Runner \([1-9][0-9]*\) encountered an error) "
                           +re.escape(AX_FAILURE),issue["testName"]+" "+issue["failureText"])
        if not match or issue.get("targetName",TARGET)!=TARGET:
            return False
        name=match[1]
        # Xcode may count the runner itself as one failed synthetic case.
        # Never retry an application case, a second branch or an unknown node.
        if "devices" in details:
            machine,=details["devices"]
            if not matches_device(machine,device,runtime):
                return False
        nodes=details["testNodes"]
        if not isinstance(nodes,list):
            return False
        seen=set()
        while nodes:
            node,=nodes
            kind=node["nodeType"]
            if kind in seen or node.get("result","Failed")!="Failed":
                return False
            seen.add(kind)
            if kind=="Test Case":
                if node.get("name")!=name or node.get("result")!="Failed":
                    return False
            elif kind=="Failure Message":
                if node.get("name")!=AX_FAILURE or node.get("children"):
                    return False
            elif kind not in ("Test Plan","Unit test bundle","UI test bundle","Test Suite","Test Bundle"):
                return False
            nodes=node.get("children",[])
            if not isinstance(nodes,list):
                return False
        evidence=json.dumps([issue,details])
        if (any(method in evidence or method in raw for method in TESTS)
                or re.search(r"XCTAssert|XCTFail|XCTSkip|SIGNAL-RESULT",evidence)):
            return False
        # Inspect the complete, untruncated process output before printing excerpts.
        for line in raw.splitlines():
            if re.search(r"(?i)\btest (?:case|suite)\b|XCTAssert|XCTFail|XCTSkip|SIGNAL-RESULT|"
                         r"\b(?:launch(?:ed|ing)?|open)\s+(?:app(?:lication)?\b|com\.|.*Fairies\.app)|"
                         r"exception|crash(?:ed)?\b|runner exited|never finished|unable to",line):
                return False
            if re.fullmatch(r"\s*(?:Testing failed:|Failed tests:|\*\* TEST FAILED \*\*)\s*",line):
                continue
            other=line.replace(name+" ("+AX_FAILURE+")","").replace(name+" "+AX_FAILURE,"")
            if re.search(r"(?i)\b(?:failed|failure|error|timed out)\b",other):
                return False
        return True
    except (AttributeError,KeyError,TypeError,ValueError):
        return False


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


import time


def build_metrics(raw,stage,group,attempt,elapsed):
    # Observations, not proof of an installed app or a successful command.
    if isinstance(raw,bytes): raw=raw.decode("utf8","replace")
    heads=("SwiftDriver","SwiftCompile","SwiftEmitModule","CompileC","CompileMetalFile",
           "Ld","CodeSign","Validate","Touch","ProcessInfoPlistFile")
    counts=[0]*len(heads)
    timings=[[-1,-1]for _ in heads]
    signals=[0]*8
    summary=False
    row=re.compile(r"^([A-Za-z]+)\s+\(([0-9]{1,6}) tasks?\)\s*\|\s*"
                   r"([0-9]{1,5})(?:\.([0-9]{1,6}))? seconds?$")
    for line in (raw or "").splitlines():
        text=line.strip()
        if not text: continue
        head=text.split(None,1)[0]
        if text=="Build Timing Summary": summary=True; continue
        if summary and (match:=row.fullmatch(text)) and match[1] in heads:
            timings[heads.index(match[1])]=[int(match[2]),int(match[3])*1000000+
                                           int((match[4] or "").ljust(6,"0"))]
            continue
        if head in heads: counts[heads.index(head)]+=1
        if text=="COMPILER_INDEX_STORE_ENABLE = NO": signals[0]+=1
        if "-index-store-path " in text and ("swiftc " in text or "swift-frontend " in text):
            signals[1]+=1
        if text in ("** BUILD SUCCEEDED **","** TEST BUILD SUCCEEDED **"): signals[2]+=1
        if text in ("** BUILD FAILED **","** TEST BUILD FAILED **"): signals[3]+=1
        if text.startswith("Testing started"): signals[4]+=1
        if text.startswith("Test Suite ") and " started at " in text: signals[5]+=1
        if "Installing " in text and ".app" in text: signals[6]+=1
        if text.startswith("Test Case '-["): signals[7]+=1
    data=[stage,group,attempt,elapsed,os.cpu_count() or 0,3,counts,timings,signals]
    print("Build profile-v1",json.dumps(data,separators=(",",":")),flush=True)


def reader_groups():
    # Each batch owns exactly one cold-relaunch scenario. All restarts inside
    # a scenario keep the same test runner, simulator and profile.
    indexes=((10,2,3,7),(9,8,0),(6,4,1,5))
    need(len(TESTS)==len(set(TESTS))==11 and
         sorted(i for group in indexes for i in group)==list(range(len(TESTS))),
         "unreviewed reader partition")
    return tuple(tuple(TESTS[i] for i in group) for group in indexes)


GROUPS=reader_groups()

# A long, successful early group must not borrow the last group's time.
# Build while the newly-created iPad is still off. The UI suite has its own deadline.
READER_GROUP_SECONDS=2400
READER_SUITE_SECONDS=8100


# iPad one-shot. Never infer method outcomes from these runner diagnostics.
import plistlib

def ipad_stage(group,phase,status,elapsed=0,extra=None):
    print("Reader lifecycle-v2",json.dumps([group,phase,status,elapsed,extra or []],separators=(",",":")),flush=True)

def _milestones(raw):
    """Only positive evidence; an unobserved token may simply be buffered."""
    if isinstance(raw,bytes):
        raw=raw.decode("utf8","replace")
    counts=[0]*8
    for line in (raw or "").splitlines():
        s=line.strip()
        if s.startswith(("SwiftCompile ","SwiftDriver ","CompileMetalFile ")):counts[0]+=1
        if s.startswith(("Ld ","CodeSign ","Validate ")):counts[1]+=1
        if s in ("** TEST BUILD SUCCEEDED **","** BUILD SUCCEEDED **"):counts[2]+=1
        if "Installing " in s and ".app" in s:counts[3]+=1
        if s.startswith("Testing started"):counts[4]+=1
        if s.startswith("Test Suite ") and " started at " in s:counts[5]+=1
        if s.startswith("Test Case '-["+TARGET+"."+TARGET+" test") and s.endswith(" started."):counts[6]+=1
        if s.startswith("Reader phase test") and " initial launch " in s:counts[7]+=1
    return counts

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

def _build_progress(scratch,started,status,raw):
    # Phase 9 is diagnostic only. The build return code and plan gate remain authoritative.
    data=raw.decode("utf8","replace") if isinstance(raw,bytes) else (raw or "")
    prefixes=("SwiftDriver ","SwiftCompile ","CompileMetalFile ","Ld ","CodeSign ","Validate ")
    counts=[0]*len(prefixes)
    for line in data.splitlines():
        line=line.lstrip()
        for i,prefix in enumerate(prefixes):
            if line.startswith(prefix):
                counts[i]+=1
                break
    tree=scratch/"DerivedData"/"Build"/"Intermediates.noindex"/"Fairies.build"/"Debug-iphonesimulator"
    for target in ("Fairies",TARGET):
        try:
            objects=(tree/(target+".build")/"Objects-normal").glob("*/*.o")
            counts.append(sum(1 for p in objects if p.is_file() and not p.is_symlink()))
        except OSError:
            counts.append(-1)
    ipad_stage(0,9,status,(time.monotonic_ns()-started)//1_000_000,counts)

def _build_with_progress(argv,scratch,started,limit):
    # communicate() drains both streams, including when Xcode emits very long
    # command lines. Only cumulative, anonymous counts are ever printed.
    with subprocess.Popen(argv,cwd=ROOT,stdin=subprocess.DEVNULL,stdout=subprocess.PIPE,
                          stderr=subprocess.STDOUT) as proc:
        raw=b""
        try:
            while True:
                left=limit-(time.monotonic_ns()-started)/1e9
                if left<=0:
                    _build_progress(scratch,started,-1,raw)
                    raise subprocess.TimeoutExpired(argv,limit,output=raw)
                try:
                    raw,_=proc.communicate(timeout=min(90,left))
                except subprocess.TimeoutExpired as err:
                    raw=err.stdout or raw
                    if left<=90:
                        _build_progress(scratch,started,-1,raw)
                        raise subprocess.TimeoutExpired(argv,limit,output=raw) from None
                    _build_progress(scratch,started,0,raw)
                else:
                    _build_progress(scratch,started,1 if proc.returncode==0 else -2,raw)
                    return subprocess.CompletedProcess(argv,proc.returncode,raw)
        except BaseException:
            if proc.poll() is None:
                proc.kill()
            proc.wait()
            raise


def build_once(device,scratch):
    bundle=scratch/"build.xcresult"
    need(not bundle.exists() and not (scratch/"DerivedData").exists(),"fresh build required")
    argv=invocation(device,scratch)
    only="-only-testing:"+TARGET+"/"+TARGET
    need(argv[:2]==["xcodebuild","test"] and argv.count(only)==1,"unexpected scheme")
    argv[1]="build-for-testing"
    argv.remove(only)
    argv[argv.index("-resultBundlePath")+1]=str(bundle)
    argv.extend(["-showBuildTimingSummary","COMPILER_INDEX_STORE_ENABLE=NO"])
    workers=argv.index("-jobs")+1
    need(argv[workers]=="3","unexpected build parallelism")
    argv[workers]="2"
    limit=1800
    ipad_stage(0,2,0,extra=[limit])
    started=time.monotonic_ns()
    try:
        build=_build_with_progress(argv,scratch,started,limit)
    except subprocess.TimeoutExpired as err:
        ipad_stage(0,2,-1,(time.monotonic_ns()-started)//1_000_000,_milestones(err.stdout))
        raise RuntimeError("reader build timed out") from None
    ipad_stage(0,2,1 if build.returncode==0 else -2,(time.monotonic_ns()-started)//1_000_000,
               _milestones(build.stdout))
    need(build.returncode==0,"reader build failed")
    ipad_stage(0,3,0)
    registered=_test_plan(scratch)
    ipad_stage(0,3,1)
    return registered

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

def timeout_probe(bundle,group,read):
    # An unfinished bundle can be absent or unreadable. Never grant credit
    # from this probe or use it to replace regular method verification.
    if not Path(bundle).is_dir() or Path(bundle).is_symlink():
        ipad_stage(group,8,-3)
        return
    ipad_stage(group,8,0)
    started=time.monotonic_ns()
    try:
        obj=json.loads(read("xcrun","xcresulttool","get","test-results","summary","--path",bundle,timeout=30))
        observed=[obj[k] for k in ("totalTestCount","passedTests","failedTests","skippedTests")]
        need(all(type(n) is int and 0<=n<=11 for n in observed),"partial result")
    except (OSError,subprocess.SubprocessError,KeyError,ValueError,TypeError):
        ipad_stage(group,8,-2,(time.monotonic_ns()-started)//1_000_000)
        return
    ipad_stage(group,8,1,(time.monotonic_ns()-started)//1_000_000,observed)

def inventory_once(group,sim,device,tag,device_type,runtime):
    ipad_stage(group,1,0)
    before=time.monotonic_ns()
    check_created(sim,device,tag,device_type,runtime,booted=True)
    ipad_stage(group,1,1,(time.monotonic_ns()-before)//1_000_000)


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


def reader_fault(raw,summary,group,attempt,code,elapsed,summary_state=1):
    """Counts only. Never retry, award method/interaction credit or print a raw diagnostic here."""
    summary=summary if isinstance(summary,dict) else {}
    def count(key):
        value=summary.get(key)
        return value if type(value) is int and 0<=value<=100000 else -1
    payload=dict(group=group,attempt=attempt,exit=code,elapsedMS=elapsed,summary=summary_state,
                 total=count("totalTestCount"),passed=count("passedTests"),
                 failed=count("failedTests"),skipped=count("skippedTests"),starts=0,
                 stages=[0]*8,signals=[0]*19,domainCodes=[],structured=[0]*6)
    domains=("FBSOpenApplicationServiceErrorDomain","IXUserPresentableErrorDomain",
             "MIInstallerErrorDomain","NSPOSIXErrorDomain","NSCocoaErrorDomain",
             "IDETestOperationsObserverErrorDomain","XCTDaemonErrorDomain",
             "com.apple.CoreSimulator.SimError","RBSRequestErrorDomain","XCTRunnerErrorDomain",
             "DVTCoreSimulatorAdditionsErrorDomain","IDELaunchErrorDomain")
    domain=re.compile(r"(?<![\w.])("+"|".join(re.escape(d) for d in domains)+
                      r")\s+Code=(-?[0-9]{1,5})(?![0-9])")
    case=re.compile(r"^Test Case '-\["+re.escape(TARGET+"."+TARGET)+r" (test[A-Za-z0-9_]+)\]' started\.$")
    stages=tuple(re.compile(r) for r in (
        r"^(?:CompileSwift|SwiftCompile|SwiftDriver|CompileC|CompileMetalFile|Ld|CodeSign|CompileAssetCatalog)\b",
        r"^\*\* (?:TEST )?BUILD SUCCEEDED \*\*$",r"^Testing started(?:$| on )",r"^Test Suite .{1,180} started at ",
        r"^Reader phase test[A-Za-z0-9_]+\(\) initial launch [0-9]+s$",
        r"^Reader phase test[A-Za-z0-9_]+\(\) initial foreground [0-9]+s$",
        r"^Reader phase test[A-Za-z0-9_]+\(\) initial first frame [0-9]+s$",
        r"^\*\* TEST FAILED \*\*$"))
    signs=tuple(re.compile(r,re.I) for r in (
        r"^\*\* (?:TEST )?BUILD FAILED \*\*$|testing cancell?ed because the build failed|build failed due to",
        r"\.swift:[0-9]+(?::[0-9]+)?: (?:fatal )?error:|(?:command )?(?:SwiftCompile|SwiftDriver|CompileSwift)\b.{0,48} failed",
        r"\bld: (?:error:|library not found|framework not found)|undefined symbols for architecture|linker command failed",
        r"\b(?:no such module|missing required module|could not build module|module .*? not found)\b",
        r"\b(?:metal toolchain|metal compiler|metal tool).{0,70}(?:missing|not found|unavailable)|\.metal:[0-9]+:[0-9]+: error:|cannot execute tool 'metal'",
        r"(?:CodeSign|code signing|signing certificate|provisioning profile).{0,80}(?:failed|missing|invalid|not found|requires)",
        r"no space left on device|not enough (?:free )?(?:storage|disk) space|disk (?:is )?full",
        r"out of memory|memory pressure|jetsam|killed due to memory",
        r"unable to find a destination|timed out waiting for (?:all )?destinations|ineligible destinations",
        r"runtime (?:is )?(?:not available|unavailable|not installed)|failed to boot|unable to boot|CoreSimulatorService.{0,80}(?:invalid|lost)",
        r"(?:failed|unable) to install|application installation failed|install failed|MIInstallerErrorDomain|IXUserPresentableErrorDomain",
        r"(?:failed|unable) to launch|FBSOpenApplicationServiceErrorDomain|RBSRequestErrorDomain|application launch failed",
        r"SpringBoard.{0,80}(?:crashed|not responding|terminated)",
        r"accessibility.{0,72}(?:failed|timed out|timeout|handshake)|(?:failed|timed out).{0,80}accessibility",
        r"test runner.{0,72}(?:exited|crashed|disconnected|failed)|runner exited|lost connection to testmanagerd|early unexpected exit",
        r"could not load (?:the )?test bundle|test bundle.{0,100}(?:failed|could not be loaded)|failed to load (?:the )?test bundle",
        r"no tests (?:were )?(?:found|executed|selected)|test plan.{0,72}does not contain|test target.{0,72}not part",
        r"\b(?:timeout|timed out|watchdog)\b",
        r"(?:^|\s)(?:fatal )?error:|^testing failed:|^the following build commands failed:"))
    def visit(line,console):
        text=line.strip()[:4096]
        if not text: return
        if console:
            match=case.fullmatch(text)
            if match and match[1] in GROUPS[group-1]:
                payload["starts"]+=1
            for i,pattern in enumerate(stages):
                if pattern.search(text): payload["stages"][i]+=1
        for value in domain.finditer(text):
            pair=[domains.index(value[1])+1,int(value[2])]
            if len(payload["domainCodes"])<12 and pair not in payload["domainCodes"]:
                payload["domainCodes"].append(pair)
        for i,pattern in enumerate(signs):
            if pattern.search(text): payload["signals"][i]+=1
    for line in raw.splitlines(): visit(line,True)
    for i,key in enumerate(("testFailures","errors","issues","buildErrors","testErrors","crashes")):
        items=summary.get(key,[])
        if not isinstance(items,list):
            payload["structured"][i]=-1
            continue
        payload["structured"][i]=len(items)
        for item in items[:64]:
            if isinstance(item,str): visit(item,False)
            elif isinstance(item,dict):
                for name in ("failureText","message","description","errorText"):
                    if isinstance(item.get(name),str): visit(item[name],False)
    print("Reader fault-v1",json.dumps(payload,sort_keys=True,separators=(",",":")),flush=True)


def reader_trace(raw):
    """Preserve every method and launch phase even if Xcode never writes a result."""
    event=re.compile(r"^Test Case .{0,180}?\b("+"|".join(TESTS)+r")\b.{0,12}?\b(started|failed|passed)\b")
    stage=re.compile(r"^Reader phase (test\w+)\(\) "
                     r"(initial|settings restart|settings option readback|resume prompt relaunch) "
                     r"(launch|foreground|window query|first frame|geometry checked|interactive) \d+s$")
    frame=re.compile(r"^Reader viewport (test\w+)\(\) window=\d+x\d+ pixels=\d+x\d+ spread=\d+$")
    # Keep case/phase/diagnostic lines unchanged. Extra timings are informational.
    elapsed=re.compile(r" \(([0-9]{1,5})(?:\.([0-9]{1,6}))? seconds?\)\.?")
    step=re.compile(r"AX_STEP_V1 (test[A-Za-z0-9_]+)\(\) (pages|menu|under-panel|preset|row) "
                    r"samples=([0-9]{1,4}) drags=([0-9]{1,4}) waits=([0-9]{1,4}) elapsed_us=([0-9]{1,11})")
    chapter=re.compile(r"AX_TOUCH_V1 menu-library chapter-search (observed|timeout|stale) "
                       r"tap_ms=([0-9]{1,8}\.[0-9]{3}) wait_ms=([0-9]{1,8}\.[0-9]{3}) total_ms=([0-9]{1,8}\.[0-9]{3})")
    active=None
    chapter_seen=False
    diagnostics=[]
    case_started=False
    for line in raw.splitlines():
        line=line.strip()
        found=event.match(line)
        if found:
            print("Reader case",found[1],found[2],flush=True)
            if found[2]=="started":
                active=found[1]
                case_started=True
                chapter_seen=False
            else:
                duration=elapsed.fullmatch(line[found.end():])
                if found[1]==active and duration:
                    usec=int(duration[1])*1_000_000+int((duration[2] or "").ljust(6,"0"))
                    print("Reader duration",found[1],found[2],"elapsedUS",usec,flush=True)
                active=None
        elif active=="testLandscapeOnPortraitLaunchAndRotation" and line.startswith("READER_AXIS_V2 "):
            m=re.fullmatch(r"READER_AXIS_V2 testLandscapeOnPortraitLaunchAndRotation\(\) ([0-5]) ([0-7]) "
                           r"([1-4]) ([0-6]) ([0-9]{1,8})"+r" (-1|[0-9]{1,8})"*6,line)
            if m:
                row=list(map(int,m.groups()))
                if row[2]==(1,1,3,2,4,1)[row[0]]:
                    print("Reader axis",active,*row,flush=True)
        elif active and (m:=re.fullmatch(
            r"READER_PROBE_V1 (test[A-Za-z0-9_]+)\(\) "
            r"(prior|before|after|waiting|timeout|first|ready|blocked|dispatch|returned|observed) "
            r"(process|home|start|settings|resume-auto|restart-new|panel-done|next-line) "
            r"([0-9]|1[0-5]) ([0-9]{1,5}) ([0-9]{1,8}) ((?:x|-?[0-9]{1,8})(?:,(?:x|-?[0-9]{1,8})){3})",line)) and m[1]==active:
            operation,key,state=m[2],m[3],int(m[4])
            valid=((operation=="prior" and key=="process" and state<=4) or
                   (operation in ("before","after","waiting","timeout") and key=="home" and state<=4) or
                   (operation in ("first","ready","blocked","dispatch","returned") and
                       key in ("start","settings","resume-auto","restart-new","panel-done")) or
                   (operation in ("dispatch","returned") and key=="next-line" and state==0) or
                   (operation=="observed" and key=="next-line"))
            if valid:print("Reader probe",active,*m.groups()[1:],flush=True)
        elif (m:=step.fullmatch(line)) and m[1]==active:
            print("Reader step",active,*m.groups()[1:],flush=True)
        elif (active=="testParentMenuAndDirectButtons" and line.startswith("AX_TOUCH_V1 menu-library chapter-search ")
              and not re.search(r"XCTAssert|XCTFail|\.swift:\d+: error:|runner exited|never finished",line)):
            matched=chapter.fullmatch(line)
            if chapter_seen:
                print("Reader chapter",active,"duplicate",flush=True)
            elif matched:
                tap,wait,total=(int(v.replace(".","")) for v in matched.groups()[1:])
                if abs(tap+wait-total)<=1:
                    print("Reader chapter",active,matched[1],"tapUS",tap,"waitUS",wait,"totalUS",total,flush=True)
                else:
                    print("Reader chapter",active,"invalid",flush=True)
            else:
                print("Reader chapter",active,"invalid",flush=True)
            chapter_seen=True
        elif (match:=stage.fullmatch(line) or frame.fullmatch(line)) and match[1] in TESTS:
            print("Test output",line,flush=True)
        elif "FBSOpenApplicationServiceErrorDomain" in line and "Code=5" in line:
            print("Reader system launch error FBSOpenApplicationServiceErrorDomain 5",flush=True)
        elif "SpringBoard" in line and "probably crashed" in line:
            print("Reader system shell reported possible SpringBoard crash",flush=True)
        elif re.search(r"XCTAssert|XCTFail|\.swift:\d+: error:|^error:|runner exited|never finished",line):
            diagnostics.append(line)
    for line in diagnostics[-18:] if case_started else ():
        print("Test output",clean(re.sub(r"\b[0-9A-Fa-f]{8}(?:-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}\b",
                                          "device",line)),flush=True)


def run_reader_batch(family,device,tag,device_type,runtime,scratch,read,sim,group,deadline,registered):
    for attempt in (1,):
        command=ipad_test(device,scratch,group,registered)
        bundle=command[command.index("-resultBundlePath")+1]
        need(not Path(bundle).exists(),"reader bundle already exists")
        budget=min(READER_GROUP_SECONDS,int(deadline-time.monotonic()))
        if budget<=0:
            print("Reader deadline before request",group,"attempt",attempt,flush=True)
            return None
        print("Requesting reader group",group,"of",len(GROUPS),"attempt",attempt,
              "limitSeconds",budget,flush=True)
        ipad_stage(group,4,0,extra=[budget])
        started=time.monotonic_ns()
        try:
            outcome=subprocess.run(command,cwd=ROOT,stdin=subprocess.DEVNULL,stdout=subprocess.PIPE,
                                   stderr=subprocess.STDOUT,text=True,errors="replace",timeout=budget)
        except subprocess.TimeoutExpired as timeout:
            elapsed=(time.monotonic_ns()-started)//1_000_000
            raw=timeout.stdout or b""
            raw=raw.decode("utf8","replace") if isinstance(raw,bytes) else raw
            markers=_milestones(raw)
            ipad_stage(group,4,-1,elapsed,markers)
            reader_trace(raw)
            build_metrics(raw,1,group,attempt,elapsed)
            reader_fault(raw,{},group,attempt,-1,elapsed,0)
            print("Reader batch timeout",group,"attempt",attempt,"limitSeconds",budget,
                  "elapsedMS",elapsed,flush=True)
            timeout_probe(bundle,group,read)
            if not any(markers[4:]):
                # Avoid two more 40-minute waits. Deliberately no case verdict.
                raise RuntimeError("no test start observed before timeout")
            return None
        elapsed=(time.monotonic_ns()-started)//1_000_000
        print("Reader command finished",group,"attempt",attempt,"exitCode",outcome.returncode,
              "elapsedMS",elapsed,flush=True)
        ipad_stage(group,4,1 if not outcome.returncode else -2,elapsed,_milestones(outcome.stdout))
        build_metrics(outcome.stdout,1,group,attempt,elapsed)
        reader_trace(outcome.stdout)
        def report(kind):
            phase={"summary":5,"tests":6}[kind]
            ipad_stage(group,phase,0)
            started=time.monotonic_ns()
            result=json.loads(read("xcrun","xcresulttool","get","test-results",kind,"--path",bundle))
            ipad_stage(group,phase,1,(time.monotonic_ns()-started)//1_000_000)
            return result
        try:
            summary=report("summary")
            need(isinstance(summary,dict),"reader summary shape")
        except (subprocess.SubprocessError,ValueError,KeyError,TypeError,OSError):
            reader_fault(outcome.stdout,{},group,attempt,outcome.returncode,elapsed,-1)
            raise
        if outcome.returncode or summary.get("totalTestCount")==0:
            reader_fault(outcome.stdout,summary,group,attempt,outcome.returncode,elapsed)
        if type(summary.get("totalTestCount")) is int and summary["totalTestCount"]>0:
            explain(summary,outcome.returncode)
        else:
            # An empty result cannot establish a case, let alone a touch. Do not leak free text.
            counts={k:(summary[k] if type(summary.get(k)) is int and 0<=summary[k]<=100000 else None)
                    for k in ("passedTests","failedTests","skippedTests","totalTestCount")}
            counts["result"]=summary.get("result") if summary.get("result") in ("Failed","Passed") else "Unknown"
            print("Result",outcome.returncode,json.dumps(counts,sort_keys=True),flush=True)
        if outcome.returncode:
            return None
        details=report("tests")
        ipad_stage(group,7,0)
        verified=verify_reader(summary,details,device,runtime,group)
        ipad_stage(group,7,1)
        return verified
    raise AssertionError("unexpected reader attempt")


def execute_tests(family,device,tag,device_type,runtime,scratch,read,sim,registered):
    need(family=="iPad","isolated iPad only")
    deadline=time.monotonic()+READER_SUITE_SECONDS
    inventory_once(0,sim,device,tag,device_type,runtime)
    completed=[]
    failed=[]
    versions=set()
    for group in range(1,len(GROUPS)+1):
        if time.monotonic()>=deadline:
            print("Reader deadline before device check",group,flush=True)
            failed.extend(range(group,len(GROUPS)+1))
            break
        print("Reader verifying device for group",group,flush=True)
        inventory_once(group,sim,device,tag,device_type,runtime)
        try:
            result=run_reader_batch(family,device,tag,device_type,runtime,scratch,read,sim,group,deadline,registered)
        except (subprocess.SubprocessError,ValueError,KeyError,TypeError,OSError) as error:
            print("Reader batch verification failed",group,type(error).__name__,flush=True)
            result=None
        if result is None:
            failed.append(group)
            continue
        methods,version=result
        versions.add(version)
        print("Reader batch",json.dumps(dict(group=group,tests=methods),sort_keys=True),flush=True)
        completed.extend(methods)
    need(not failed and len(versions)==1 and Counter(completed)==Counter(TESTS),
         "reader failed or incomplete, failed groups "+str(failed))
    return completed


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


def run(family):
    need(family=="iPad" and platform.system()=="Darwin" and os.environ.get("GITHUB_ACTIONS")=="true"
         and os.environ.get("GITHUB_EVENT_NAME")=="push" and os.environ.get("GITHUB_REF")==BRANCH,
         "only the isolated macOS simulator branch may execute")
    stamp=verify(ROOT)
    xcodes=[(tuple(map(int,re.findall(r"\d+",p.name))),p/"Contents/Developer")
            for p in Path("/Applications").glob("Xcode_26*.app")
            if "beta" not in p.name.lower() and (p/"Contents/Developer").is_dir()]
    need(xcodes,"stable Xcode 26 unavailable")
    os.environ["DEVELOPER_DIR"]=str(max(xcodes)[1])
    def read(*args,timeout=125):
        return subprocess.check_output(args,cwd=ROOT,text=True,timeout=timeout).strip()
    def sim(*args,timeout=125):
        return read("xcrun","simctl",*args,timeout=timeout)
    print("Fixture",stamp,read("xcodebuild","-version"),flush=True)
    def component(*args,timeout):
        reply=subprocess.run(args,cwd=ROOT,stdin=subprocess.DEVNULL,stdout=subprocess.PIPE,
                             stderr=subprocess.STDOUT,text=True,errors="replace",timeout=timeout)
        return reply.returncode,reply.stdout
    installed=require_metal(component)
    print("Metal compiler ready", "after setup" if installed else "preinstalled", flush=True)
    before=available_devices(sim)
    title,device_type,runtime=select_hardware(before,family)
    print("Using",title,runtime,flush=True)
    tag="Neutral-"+str(uuid.uuid4())
    device=str(uuid.UUID(sim("create",tag,device_type,runtime))).upper()
    need(all(row["udid"].upper()!=device for rows in before["devices"].values() for row in rows),
         "simulator was already present")
    check_created(sim,device,tag,device_type,runtime)
    requested=False
    try:
        with TemporaryDirectory(prefix="neutral-xc-") as temp:
            scratch=Path(temp)
            registered=build_once(device,scratch)
            check_created(sim,device,tag,device_type,runtime)
            ipad_stage(0,0,0)
            started=time.monotonic_ns()
            requested=True
            sim("bootstatus",device,"-b",timeout=600)
            ipad_stage(0,0,1,(time.monotonic_ns()-started)//1_000_000)
            print("Running neutral XCTest on",title,flush=True)
            executed=execute_tests(family,device,tag,device_type,runtime,scratch,read,sim,registered)
            print(json.dumps({"family":family,"model":title,"runtime":runtime,
                              "fixtureSHA256":stamp,"tests":executed},sort_keys=True),flush=True)
    finally:
        try:
            if requested:sim("shutdown",device)
        finally:
            sim("delete",device)


if __name__=="__main__":
    need(len(sys.argv)==2,"supply iPhone or iPad")
    run(sys.argv[1])
