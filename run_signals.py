"""Synthetic iOS signal checks. No device build, export, uploads or credentials."""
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
BRANCH="refs/heads/ci/engine-signals-auto-137"
WORKFLOW=".github/workflows/signals.yml"
MANIFEST="signals.json"
MODELS={"iPhone": ("iPhone 17 Pro",),
        "iPad": ("iPad Pro 11-inch (M5)","iPad Pro 11-inch (M4)",
                 "iPad Pro 13-inch (M5)","iPad Pro 13-inch (M4)")}
FULL_TESTS=('testAutomaticPlaybackAndPitch', 'testFilmMomentAndPNG', 'testOriginalCanvasAndPNG', 'testReaderTapAndMeasuredVoice', 'testStereoScoreAndVoice')
TARGET="FairiesUITests"
TESTS=('testAutomaticPlaybackAndPitch',)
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
    pinned={k:v for k,v in found.items() if k!='run_signals.py'}
    need(digest(json.dumps(pinned,sort_keys=True,separators=(",",":")).encode())=='27a453e8661ef092e782f301d860bdd92badbe6699ae38f0df9806a208926c8f',"unreviewed inputs")
    listed=json.loads((root/MANIFEST).read_bytes())
    need(found==listed["files"] and listed["tests"]==list(TESTS),"stale simulator inventory")
    names=[p for p in found if p.startswith(".github/")]
    need(names==[WORKFLOW],"unexpected second workflow")
    need([p for p in found if p.startswith("Tests/")]==[UI_FILE],"unexpected test target")
    need([p for p in found if p.startswith("Content/")]==["Content/README.txt"],"unexpected content")
    need(found.get("Sources/HalfRows.h")=="707d712b80f3fcd7539aa5c6ebc5db9717c42d9faabc6316902590579e6311e2","native header changed")
    need(all(found.get(path)==pin for path,pin in LOCALE_HASHES.items()),"changed or missing language resources")
    need(all(name in LOCALE_HASHES or name in {"Sources/HalfRows.h","run_signals.py","Info.plist",WORKFLOW,UI_FILE,"Content/README.txt",
                      "Assets.xcassets/Contents.json","Assets.xcassets/AppIcon.appiconset/Contents.json",
                      "Assets.xcassets/AppIcon.appiconset/Icon.png","Settings.bundle/Root.plist",
                      "Fairies.xcodeproj/project.pbxproj","Fairies.xcodeproj/xcshareddata/xcschemes/Fairies.xcscheme",
                      "Fairies.xcodeproj/xcshareddata/xcschemes/FairiesChecks.xcscheme"}
             or re.fullmatch(r"Sources/[A-Za-z0-9_]+\.(?:swift|metal)",name) for name in found),"unexpected file")

    pins={
        ".github/workflows/signals.yml": "4511cd49972cf69cd23f7d089d8c9ae12c4cffa5e877ca99398b8862b512768d",
        "Sources/AudioRack.swift": "a013d2e4f9c7a47b07f5fb4c236fea1db952a03866e0adeb0c07229bff2d20da",
        "Sources/Demo.swift": "034f44744d4eeba44a2471e5648e7c6a18392d54af48205f9f175d21b698f941",
        "Sources/FairiesApp.swift": "2f6cf9d5071337031e4e61059b3b0de31fb506e9984004faae9d6dd839b003d7",
        "Sources/LiveVoiceOutput.swift": "e7eb49b695fe826abfab5a48ab50177d5525d5ab7f6d53dbbd279d96439b7752",
        "Sources/Shelf.swift": "42f1dbbceda1c45adfd4925d0cb826fa1297c4059e034b9d1bf138b6aba81aeb",
        "Sources/SimulatorChecks.swift": "2748ae73bf6161d10d0f519772cd0971b28256a51ff84adb509440512655863b",
        "Sources/Stage.swift": "1cd85077fe9250d83048c1af66824981c0a5c528f9bfba64c370d854a1537bcf",
        "Tests/FairiesUITests.swift": "172ee8b2c1d4793901a68c2a3cb82163c8288fce8e314220d72d8aceb0576c20"
}
    need(all(found.get(name)==value for name,value in pins.items()),"unreviewed fixture or app harness")
    ui=(root/UI_FILE).read_text("utf8")
    need(tuple(re.findall(r"\bfunc\s+(test\w+)\s*\(",ui))==FULL_TESTS and TESTS==FULL_TESTS[:1],"test inventory mismatch")
    need('"-SpeechLocalMandarin","NO"' in ui and '"FAIRIES_SIMULATOR_PROFILE"' in ui and
         '["-ToneProbe","-VoiceProof"]' in ui and '["-PixelProbe"]' in ui and '["-FilmProbe"]' in ui and
         'tone-v2 silent=1 live=11 auto=5 replay=4 handoff=1 pitch=5 duration=5 pairs=2' in ui and
         ui.count('"-ReadTones"')==1 and '"-ToneProbe","-VoiceProof","-ReadTones"' in ui and
         'tap("history-replay-1",minimum:44)' in ui and 'meter(9,"ja-three",fast:true)' in ui and
         ui.count('"-StereoCheck"')==1 and 'readAndMeasure(stereo:true)' in ui and
         'readAndMeasure(stereo:false)' in ui and 'trail.components(separatedBy:":score-lr").count-1,9' in ui and
         ui.count('"-RendererFrameCounter"')==1 and 'XCTAssertFalse(app.launchArguments.contains("-RendererFrameCounter"))' in ui and
         not re.search(r"XCTSkip|\b(?:Process|URLSession|PHPhotoLibrary)\s*\(",ui),
         "probe isolation changed")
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
            "-only-testing:"+TARGET+"/"+TARGET+"/"+TESTS[0],
            "-derivedDataPath",str(scratch/"DerivedData"),"-resultBundlePath",str(result),
            "-jobs","3","COPY_PHASE_STRIP=NO","STRIP_INSTALLED_PRODUCT=NO"]


def matches_device(machine,device,runtime):
    expected=runtime.split(".iOS-",1)[1].replace("-",".")
    return (machine["platform"]=="iOS Simulator" and machine["deviceId"].upper()==device
            and (machine["osVersion"]==expected or machine["osVersion"].startswith(expected+".")))


def verify_result(summary,details,device,runtime):
    need(summary.get("result")=="Passed" and summary.get("totalTestCount")==len(TESTS) and
         summary.get("passedTests")==len(TESTS) and summary.get("failedTests")==0 and
         summary.get("skippedTests")==0 and summary.get("expectedFailures",0)==0 and
         not summary.get("testFailures"),"tests did not pass exactly once each")
    reports=summary["devicesAndConfigurations"]
    need(len(reports)==1 and reports[0]["passedTests"]==len(TESTS) and reports[0]["failedTests"]==0
         and reports[0]["skippedTests"]==0 and reports[0]["expectedFailures"]==0,"incomplete target")
    for row in (summary,reports[0]):
        need(all(type(row.get(k)) is int for k in ("passedTests","failedTests","skippedTests"))
             and type(row.get("expectedFailures",0)) is int,
             "missing or invalid counter")
    need(type(summary.get("totalTestCount")) is int,"invalid total")
    machine=reports[0]["device"]
    if "devices" in details:
        actual,=details["devices"]
        need(matches_device(actual,device,runtime) and actual["osVersion"]==machine["osVersion"],
             "another simulator in test details")
    for row in (summary,reports[0],details):
        need(not any(row.get(k) for k in ("errors","failures","crashes","testFailures","testErrors")),
             "extra failure")
    # The XCResult display name is the generated simulator's tag. Compare
    # the actual device ID, not the user-visible name or a model substring.
    need(matches_device(machine,device,runtime),"result belongs to a different runtime or simulator")
    executed=[]
    def walk(node):
        if node.get("nodeType")=="Test Case":
            label=node.get("name","").rsplit("/",1)[-1].split("(",1)[0]
            need(node.get("result")=="Passed","test not passed")
            executed.append(label)
        need(node.get("nodeType")!="Failure Message" and node.get("result") not in
             ("Failed","Skipped","Expected Failure"),"failed signal subtree")
        for child in node.get("children",[]):
            walk(child)
    for node in details["testNodes"]:
        walk(node)
    need(Counter(executed)==Counter(TESTS),"unexpected, duplicate or missing test")
    return executed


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

def excerpts(raw):
    keep = re.compile(r"(?i)SIGNAL-RESULT|Test (Case|Suite)|failed to|timed out|XCTAssert|XCTFail|Error Domain|"
                      r"error:|Exception|Unable to|crashed|was not|runner exited|never finished|"
                      r"^Reader phase test[A-Za-z0-9_]+(?:\(\))? (?:initial|settings restart|settings option readback|resume prompt relaunch) "
                      r"(?:launch|foreground|window query|geometry checked) [0-9]+s$")
    lines=[line for line in raw.splitlines() if keep.search(line)]
    for line in lines[-65:]:
        print("Test output",clean(line),flush=True)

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
        if (any(method in evidence or method in raw for method in FULL_TESTS)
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



def live_test(command, *, cwd, timeout, interval=45):
    import queue
    import threading
    import time

    start=time.monotonic()
    limit=start+timeout
    heartbeat=start+interval
    output=bytearray()
    pending=queue.SimpleQueue()
    process=subprocess.Popen(command,cwd=cwd,stdin=subprocess.DEVNULL,stdout=subprocess.PIPE,
                             stderr=subprocess.STDOUT)
    def collect():
        try:
            with process.stdout as pipe:
                for line in pipe:
                    pending.put(line)
        except Exception as failure:
            pending.put(failure)
        finally:
            pending.put(None)

    thread=threading.Thread(target=collect,name="signal-xcode",daemon=True)
    thread.start()
    stage="build"
    seen=set()
    count=0
    current_case=None
    test_line=re.compile(r"^Test Case .{0,200}?\b("+"|".join(map(re.escape,TESTS))+r")\b.{0,10}?\b(started|passed|failed)\b")
    receipt=re.compile(r"^SIGNAL-RESULT (tone-v2|film-v1|canvas-v1|reader-v1|stereo-v1)\b")
    failure_code=re.compile(
        r"\b(?:controls-(?:direct|mute|restore|ja|mix|actor|rate|bus|reset|zero|zh|independent)-"
        r"(?:inactive|path|voice|music|rate|pitch|restarted|indicator|offset)|"
        r"clock-(?:case|owner|(?:route|time|ticket|stalled|backward)-(?:[5-7]|1[01]))|"
        r"(?:timeout-)?pairs-(?:files|short|long|setup|caption|terminal|page|choice)|"
        r"timeout-meter-(?:[1-9]|1[01])-phase-[01]{4}-observed-(?:[0-9]|1[01]))"
        r"(?=[\s\"')\],.]|$|-q[0-9]{1,3}[-DP]-n[0-9]{1,3}-b[0-9]{1,6}-x[0-9a-f]{1,4}-c)")
    film_code=re.compile(
        r"\bfilm-writer-[ab]-(?:(?:stalled|deadline)-(?:[0-9]|1[0-9]|2[0-3])|"
        r"state-(?:[0-9]|1[0-9]|2[0-3])-[0-4]--?[0-9]{1,10})(?=[\s\"')\],.]|$)")
    film_export=re.compile(
        r"\bfilm-(?:plain-(?:[0-9]|1[0-9]|2[0-3])|(?:source-)?mask-(?:0|7|14|23)|clock)-code-?[0-9]{1,10}"
        r"(?:-(?:mix-(?:srgb|p3|709|unnamed|other)-(?:srgb|p3|709|unnamed|other)|"
        r"open-layer|open-film|film-changed|layer-changed|grd-header|png-header|png-start|png-encode|"
        r"png-readback|precision|color-absent|color-model|color-invalid|grd-space|grd-mix|layer-profile|"
        r"film-grid|layer-stale|layer-size|layer-grid|raster|bitmap|resolve|stamp|limit|bytes|descriptor|"
        r"after-read|decode|empty|denied|render|budget|cancel|av|file|os|system))?(?=[\s\"')\],.]|$)")
    print("Signal live build started",flush=True)
    try:
        while True:
            now=time.monotonic()
            if now>=limit:
                raise subprocess.TimeoutExpired(command,timeout,output=bytes(output))
            if now>=heartbeat:
                print("Signal heartbeat",stage,"elapsed",int(now-start),"lines",count,flush=True)
                heartbeat=now+interval
            try:
                chunk=pending.get(timeout=max(0,min(limit,heartbeat)-now))
            except queue.Empty:
                continue
            if chunk is None:
                break
            if isinstance(chunk,Exception):
                raise chunk
            count+=1
            output.extend(chunk)
            # Never forward general compiler output, host paths, arguments,
            # test messages, credentials or device identifiers in live logs.
            line=chunk[:400].decode("utf8","replace").lstrip()
            event=None
            if line.startswith(("SwiftCompile ","SwiftDriver ","CompileSwift ")):
                event="compiling"
            elif line.startswith(("Ld ","LinkStoryboards ")):
                event="linking"
            elif line.startswith(("Testing started","Test Suite ")):
                event="testing"
            elif line.startswith("Test Case "):
                match=test_line.match(line)
                if match:
                    current_case=match[1]
                    event=current_case+" "+match[2]
            elif line.startswith("SIGNAL-RESULT "):
                match=receipt.match(line)
                if match:
                    event="receipt "+match[1]
            elif "error:" in line or "XCTAssert" in line or "XCTFail" in line:
                event="diagnostic "+(current_case or stage.split()[0])
                if current_case in ("testAutomaticPlaybackAndPitch","testStereoScoreAndVoice"):
                    code=failure_code.search(line)
                    if code:
                        event+=" "+code[0]
                elif current_case=="testFilmMomentAndPNG":
                    code=film_code.search(line) or film_export.search(line)
                    if code:
                        event+=" "+code[0]
            if event and event not in seen:
                seen.add(event)
                stage=event
                print("Signal live",event,"elapsed",int(now-start),flush=True)
        try:
            code=process.wait(timeout=max(0,limit-time.monotonic()))
        except subprocess.TimeoutExpired:
            raise subprocess.TimeoutExpired(command,timeout,output=bytes(output)) from None
        print("Signal live xcodebuild exit",code,"elapsed",int(time.monotonic()-start),flush=True)
        return subprocess.CompletedProcess(command,code,output.decode("utf8","replace"))
    finally:
        if process.poll() is None:
            process.kill()
            process.wait()
        thread.join(timeout=2)


def execute_tests(family,device,tag,device_type,runtime,scratch,read,sim):
    for attempt in (1,2):
        command=invocation(device,scratch,attempt)
        bundle=command[command.index("-resultBundlePath")+1]
        need(not Path(bundle).exists(),"result bundle already exists")
        try:
            outcome=live_test(command,cwd=ROOT,timeout=5400)
        except subprocess.TimeoutExpired as failure:
            excerpts((failure.stdout or b"").decode("utf8","replace"))
            raise
        excerpts(outcome.stdout)
        def report(kind):
            return json.loads(read("xcrun","xcresulttool","get","test-results",kind,"--path",bundle))
        summary=report("summary")
        if family=="iPhone" and attempt==1 and outcome.returncode==65:
            try:
                retry=startup_failure(summary,report("tests"),outcome.stdout,device,runtime)
            except (subprocess.SubprocessError,ValueError,OSError):
                retry=False
            if retry:
                print("XCTest startup failure",json.dumps(dict(attempt=attempt,exitCode=outcome.returncode,
                      runner=TARGET+"-Runner",failure=AX_FAILURE,totalTestCount=1,**AX_COUNTS),sort_keys=True),
                      flush=True)
                check_created(sim,device,tag,device_type,runtime,booted=True)
                sim("shutdown",device)
                sim("bootstatus",device,"-b",timeout=600)
                check_created(sim,device,tag,device_type,runtime,booted=True)
                continue
        explain(summary,outcome.returncode)
        outcome.check_returncode()
        return verify_result(summary,report("tests"),device,runtime)
    raise AssertionError("unexpected simulator attempt")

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
    need(family in MODELS and platform.system()=="Darwin" and os.environ.get("GITHUB_ACTIONS")=="true"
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
    print("Signal live Metal preparation",flush=True)
    installed=require_metal(component)
    print("Metal compiler ready", "after setup" if installed else "preinstalled", flush=True)
    print("Signal live simulator discovery",flush=True)
    before=available_devices(sim)
    title,device_type,runtime=select_hardware(before,family)
    print("Using",title,runtime,flush=True)
    tag="Neutral-"+str(uuid.uuid4())
    print("Signal live simulator creation",flush=True)
    device=str(uuid.UUID(sim("create",tag,device_type,runtime))).upper()
    need(all(row["udid"].upper()!=device for rows in before["devices"].values() for row in rows),
         "simulator was already present")
    check_created(sim,device,tag,device_type,runtime)
    try:
        print("Signal live simulator boot",flush=True)
        sim("bootstatus",device,"-b",timeout=600)
        with TemporaryDirectory(prefix="neutral-xc-") as temp:
            scratch=Path(temp)
            print("Running neutral XCTest on",title,flush=True)
            executed=execute_tests(family,device,tag,device_type,runtime,scratch,read,sim)
            print(json.dumps({"family":family,"model":title,"runtime":runtime,
                              "fixtureSHA256":stamp,"tests":executed},sort_keys=True),flush=True)
    finally:
        try:
            sim("shutdown",device)
        finally:
            sim("delete",device)


if __name__=="__main__":
    need(len(sys.argv)==2,"supply iPhone or iPad")
    run(sys.argv[1])
