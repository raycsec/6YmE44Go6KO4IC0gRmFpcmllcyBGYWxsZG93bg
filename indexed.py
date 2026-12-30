"""Serial neutral portrait simulator controls. No device build, export, uploads or credentials."""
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
BRANCH='ci/engine-indexed-1312'
FLOW='.github/workflows/indexed-1312.yml'
VERSION='1.3.12'
ENGINE='7be1ba7ecb464de2cae4dca19eb134c6b5e8f7e0'
NEUTRAL='0f9020447b2e6e7f13deb521ce80e0ced3fff8eff124cdeaad907d1ac61e8a9a'
INPUTS='e8e4d856369d586b272359823df074197beb39170079a67149dc3c7b029f12a1'
CONFIG='79e04ea72dcd686246d0485f9bda11ab7e20cbd9eff90068298595076a3477a0'
ORDINALS=(2, 4, 5)
ORDER=(4, 5, 3)
STEPS=(10, 9, 22)
FAMILIES=('iPhone', 'iPad')
FLOW_TITLE='Indexed portraits 1.3.12'
GLOBAL_BUDGET=5520
MODELS={"iPhone": ("iPhone 17 Pro",),
        "iPad": ("iPad Pro 11-inch (M5)","iPad Pro 11-inch (M4)",
                 "iPad Pro 13-inch (M5)","iPad Pro 13-inch (M4)")}
TESTS=('testIndexedHidden', 'testIndexedRetry', 'testIndexedThreeSlots')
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
    need(attempt in (1,2),"unexpected simulator attempt")
    result=scratch/("UI.xcresult" if attempt==1 else "UI-retry.xcresult")
    return ["xcodebuild","test","-project","Fairies.xcodeproj","-scheme","FairiesChecks",
            "-configuration","Debug","-sdk","iphonesimulator","-destination","platform=iOS Simulator,id="+udid,
            "-destination-timeout","180","-parallel-testing-enabled","NO",
            "-disableAutomaticPackageResolution","-skipPackageUpdates",
            "-only-testing:"+TARGET+"/IndexedPortraitTests/testIndexedHidden","-only-testing:"+TARGET+"/IndexedPortraitTests/testIndexedRetry","-only-testing:"+TARGET+"/IndexedPortraitTests/testIndexedThreeSlots",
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
class Rejected(ValueError):
    def __init__(self,code):
        self.code=code
        super().__init__(code)
_NATIVE=re.compile(r"(.+ passed) \([0-9]{1,7}(?:\.[0-9]{1,9})? seconds?\)\.")
_SENSITIVE=re.compile(r"(?<![A-Za-z0-9_])IP1|Test Case ")
_FAILURE=re.compile(r"(?:\*\* TEST FAILED \*\*|Test Suite .+ failed at |error: -\[FairiesUITests\.IndexedPortraitTests )")
class Cursor:
    """A single-use state machine. Any bad line makes the invocation unusable."""
    def __init__(self,program):
        self.program=program
        self.lines=0;self.positions=[];self.closed=False;self.error=None
    def reject(self,reason):
        self.error=reason
        raise Rejected(reason)
    def feed(self,raw):
        if self.closed or self.error:self.reject("closed-stream")
        self.lines+=1
        if type(raw)is not str or "\r"in raw or "\n"in raw or "\0"in raw:self.reject("bad-line")
        line=raw.strip(" \t")
        if _FAILURE.search(line):self.reject("native-failure")
        if not _SENSITIVE.search(line):return
        n=len(self.positions)
        if n>=len(self.program):self.reject("after-terminal")
        token=self.program[n]
        if len(line)>256:self.reject("oversized-marker")
        if token.phase==6:
            match=_NATIVE.fullmatch(line)
            if not match or match[1]!=token.text:self.reject("missing-native-pass")
        elif token.text!=line:
            if token.phase==-1:self.reject("native-start-or-order")
            self.reject("wrong-method-step-or-phase")
        self.positions.append(self.lines)
    def state(self):
        n=len(self.positions)
        token=self.program[n-1] if n else None
        return dict(complete=self.closed and self.error is None,reason=self.error,
            methods=sum(e.phase==6 for e in self.program[:n]),seen=n,
            last=None if not token else [token.method,token.step,token.phase],formalEvents=0)
    def finish(self):
        if self.closed or self.error:self.reject("closed-stream")
        if len(self.positions)!=len(self.program):self.reject("truncated")
        self.closed=True
        out=[];step=[]
        for e,line in zip(self.program,self.positions):
            if e.phase==-1:start=line;rows=[]
            elif e.phase==0:opened=line
            elif e.phase==1:ready=line
            elif e.phase in (2,3):step.append(line)
            elif e.phase==4:
                rows.append(step+[line]);step=[]
            elif e.phase==5:end=line
            else:out.append([e.method,start,opened,ready,rows,end,line])
        return out

def _feed(cursor,raw):
    if type(raw)is not bytes or not 0<len(raw)<=LIMIT:cursor.reject("invalid-stream")
    try:text=raw.decode("utf-8-sig","strict")
    except UnicodeDecodeError:cursor.reject("invalid-encoding")
    for chunk in text.splitlines(keepends=True):
        if not chunk.endswith("\n"):cursor.reject("truncated-line")
        cursor.feed(chunk.removesuffix("\n").removesuffix("\r"))
IP1_EXPECTED=tuple(Event(*row) for row in ((1, 0, -1, "Test Case '-[FairiesUITests.IndexedPortraitTests testIndexedGroups]' started."), (1, 0, 0, 'IP1 1 0 0'), (1, 0, 1, 'IP1 1 0 1'), (1, 1, 2, 'IP1 1 1 2'), (1, 1, 3, 'IP1 1 1 3'), (1, 1, 4, 'IP1 1 1 4'), (1, 2, 2, 'IP1 1 2 2'), (1, 2, 3, 'IP1 1 2 3'), (1, 2, 4, 'IP1 1 2 4'), (1, 3, 2, 'IP1 1 3 2'), (1, 3, 3, 'IP1 1 3 3'), (1, 3, 4, 'IP1 1 3 4'), (1, 4, 2, 'IP1 1 4 2'), (1, 4, 3, 'IP1 1 4 3'), (1, 4, 4, 'IP1 1 4 4'), (1, 5, 2, 'IP1 1 5 2'), (1, 5, 3, 'IP1 1 5 3'), (1, 5, 4, 'IP1 1 5 4'), (1, 6, 2, 'IP1 1 6 2'), (1, 6, 3, 'IP1 1 6 3'), (1, 6, 4, 'IP1 1 6 4'), (1, 7, 2, 'IP1 1 7 2'), (1, 7, 3, 'IP1 1 7 3'), (1, 7, 4, 'IP1 1 7 4'), (1, 8, 2, 'IP1 1 8 2'), (1, 8, 3, 'IP1 1 8 3'), (1, 8, 4, 'IP1 1 8 4'), (1, 9, 2, 'IP1 1 9 2'), (1, 9, 3, 'IP1 1 9 3'), (1, 9, 4, 'IP1 1 9 4'), (1, 10, 2, 'IP1 1 10 2'), (1, 10, 3, 'IP1 1 10 3'), (1, 10, 4, 'IP1 1 10 4'), (1, 11, 2, 'IP1 1 11 2'), (1, 11, 3, 'IP1 1 11 3'), (1, 11, 4, 'IP1 1 11 4'), (1, 12, 2, 'IP1 1 12 2'), (1, 12, 3, 'IP1 1 12 3'), (1, 12, 4, 'IP1 1 12 4'), (1, 13, 2, 'IP1 1 13 2'), (1, 13, 3, 'IP1 1 13 3'), (1, 13, 4, 'IP1 1 13 4'), (1, 14, 2, 'IP1 1 14 2'), (1, 14, 3, 'IP1 1 14 3'), (1, 14, 4, 'IP1 1 14 4'), (1, 15, 2, 'IP1 1 15 2'), (1, 15, 3, 'IP1 1 15 3'), (1, 15, 4, 'IP1 1 15 4'), (1, 16, 2, 'IP1 1 16 2'), (1, 16, 3, 'IP1 1 16 3'), (1, 16, 4, 'IP1 1 16 4'), (1, 17, 2, 'IP1 1 17 2'), (1, 17, 3, 'IP1 1 17 3'), (1, 17, 4, 'IP1 1 17 4'), (1, 17, 5, 'IP1 1 17 5'), (1, 17, 6, "Test Case '-[FairiesUITests.IndexedPortraitTests testIndexedGroups]' passed"), (4, 0, -1, "Test Case '-[FairiesUITests.IndexedPortraitTests testIndexedHidden]' started."), (4, 0, 0, 'IP1 4 0 0'), (4, 0, 1, 'IP1 4 0 1'), (4, 1, 2, 'IP1 4 1 2'), (4, 1, 3, 'IP1 4 1 3'), (4, 1, 4, 'IP1 4 1 4'), (4, 2, 2, 'IP1 4 2 2'), (4, 2, 3, 'IP1 4 2 3'), (4, 2, 4, 'IP1 4 2 4'), (4, 3, 2, 'IP1 4 3 2'), (4, 3, 3, 'IP1 4 3 3'), (4, 3, 4, 'IP1 4 3 4'), (4, 4, 2, 'IP1 4 4 2'), (4, 4, 3, 'IP1 4 4 3'), (4, 4, 4, 'IP1 4 4 4'), (4, 5, 2, 'IP1 4 5 2'), (4, 5, 3, 'IP1 4 5 3'), (4, 5, 4, 'IP1 4 5 4'), (4, 6, 2, 'IP1 4 6 2'), (4, 6, 3, 'IP1 4 6 3'), (4, 6, 4, 'IP1 4 6 4'), (4, 7, 2, 'IP1 4 7 2'), (4, 7, 3, 'IP1 4 7 3'), (4, 7, 4, 'IP1 4 7 4'), (4, 8, 2, 'IP1 4 8 2'), (4, 8, 3, 'IP1 4 8 3'), (4, 8, 4, 'IP1 4 8 4'), (4, 9, 2, 'IP1 4 9 2'), (4, 9, 3, 'IP1 4 9 3'), (4, 9, 4, 'IP1 4 9 4'), (4, 10, 2, 'IP1 4 10 2'), (4, 10, 3, 'IP1 4 10 3'), (4, 10, 4, 'IP1 4 10 4'), (4, 10, 5, 'IP1 4 10 5'), (4, 10, 6, "Test Case '-[FairiesUITests.IndexedPortraitTests testIndexedHidden]' passed"), (6, 0, -1, "Test Case '-[FairiesUITests.IndexedPortraitTests testIndexedPageReturn]' started."), (6, 0, 0, 'IP1 6 0 0'), (6, 0, 1, 'IP1 6 0 1'), (6, 1, 2, 'IP1 6 1 2'), (6, 1, 3, 'IP1 6 1 3'), (6, 1, 4, 'IP1 6 1 4'), (6, 2, 2, 'IP1 6 2 2'), (6, 2, 3, 'IP1 6 2 3'), (6, 2, 4, 'IP1 6 2 4'), (6, 3, 2, 'IP1 6 3 2'), (6, 3, 3, 'IP1 6 3 3'), (6, 3, 4, 'IP1 6 3 4'), (6, 4, 2, 'IP1 6 4 2'), (6, 4, 3, 'IP1 6 4 3'), (6, 4, 4, 'IP1 6 4 4'), (6, 5, 2, 'IP1 6 5 2'), (6, 5, 3, 'IP1 6 5 3'), (6, 5, 4, 'IP1 6 5 4'), (6, 6, 2, 'IP1 6 6 2'), (6, 6, 3, 'IP1 6 6 3'), (6, 6, 4, 'IP1 6 6 4'), (6, 7, 2, 'IP1 6 7 2'), (6, 7, 3, 'IP1 6 7 3'), (6, 7, 4, 'IP1 6 7 4'), (6, 8, 2, 'IP1 6 8 2'), (6, 8, 3, 'IP1 6 8 3'), (6, 8, 4, 'IP1 6 8 4'), (6, 9, 2, 'IP1 6 9 2'), (6, 9, 3, 'IP1 6 9 3'), (6, 9, 4, 'IP1 6 9 4'), (6, 10, 2, 'IP1 6 10 2'), (6, 10, 3, 'IP1 6 10 3'), (6, 10, 4, 'IP1 6 10 4'), (6, 11, 2, 'IP1 6 11 2'), (6, 11, 3, 'IP1 6 11 3'), (6, 11, 4, 'IP1 6 11 4'), (6, 11, 5, 'IP1 6 11 5'), (6, 11, 6, "Test Case '-[FairiesUITests.IndexedPortraitTests testIndexedPageReturn]' passed"), (5, 0, -1, "Test Case '-[FairiesUITests.IndexedPortraitTests testIndexedRetry]' started."), (5, 0, 0, 'IP1 5 0 0'), (5, 0, 1, 'IP1 5 0 1'), (5, 1, 2, 'IP1 5 1 2'), (5, 1, 3, 'IP1 5 1 3'), (5, 1, 4, 'IP1 5 1 4'), (5, 2, 2, 'IP1 5 2 2'), (5, 2, 3, 'IP1 5 2 3'), (5, 2, 4, 'IP1 5 2 4'), (5, 3, 2, 'IP1 5 3 2'), (5, 3, 3, 'IP1 5 3 3'), (5, 3, 4, 'IP1 5 3 4'), (5, 4, 2, 'IP1 5 4 2'), (5, 4, 3, 'IP1 5 4 3'), (5, 4, 4, 'IP1 5 4 4'), (5, 5, 2, 'IP1 5 5 2'), (5, 5, 3, 'IP1 5 5 3'), (5, 5, 4, 'IP1 5 5 4'), (5, 6, 2, 'IP1 5 6 2'), (5, 6, 3, 'IP1 5 6 3'), (5, 6, 4, 'IP1 5 6 4'), (5, 7, 2, 'IP1 5 7 2'), (5, 7, 3, 'IP1 5 7 3'), (5, 7, 4, 'IP1 5 7 4'), (5, 8, 2, 'IP1 5 8 2'), (5, 8, 3, 'IP1 5 8 3'), (5, 8, 4, 'IP1 5 8 4'), (5, 9, 2, 'IP1 5 9 2'), (5, 9, 3, 'IP1 5 9 3'), (5, 9, 4, 'IP1 5 9 4'), (5, 9, 5, 'IP1 5 9 5'), (5, 9, 6, "Test Case '-[FairiesUITests.IndexedPortraitTests testIndexedRetry]' passed"), (3, 0, -1, "Test Case '-[FairiesUITests.IndexedPortraitTests testIndexedThreeSlots]' started."), (3, 0, 0, 'IP1 3 0 0'), (3, 0, 1, 'IP1 3 0 1'), (3, 1, 2, 'IP1 3 1 2'), (3, 1, 3, 'IP1 3 1 3'), (3, 1, 4, 'IP1 3 1 4'), (3, 2, 2, 'IP1 3 2 2'), (3, 2, 3, 'IP1 3 2 3'), (3, 2, 4, 'IP1 3 2 4'), (3, 3, 2, 'IP1 3 3 2'), (3, 3, 3, 'IP1 3 3 3'), (3, 3, 4, 'IP1 3 3 4'), (3, 4, 2, 'IP1 3 4 2'), (3, 4, 3, 'IP1 3 4 3'), (3, 4, 4, 'IP1 3 4 4'), (3, 5, 2, 'IP1 3 5 2'), (3, 5, 3, 'IP1 3 5 3'), (3, 5, 4, 'IP1 3 5 4'), (3, 6, 2, 'IP1 3 6 2'), (3, 6, 3, 'IP1 3 6 3'), (3, 6, 4, 'IP1 3 6 4'), (3, 7, 2, 'IP1 3 7 2'), (3, 7, 3, 'IP1 3 7 3'), (3, 7, 4, 'IP1 3 7 4'), (3, 8, 2, 'IP1 3 8 2'), (3, 8, 3, 'IP1 3 8 3'), (3, 8, 4, 'IP1 3 8 4'), (3, 9, 2, 'IP1 3 9 2'), (3, 9, 3, 'IP1 3 9 3'), (3, 9, 4, 'IP1 3 9 4'), (3, 10, 2, 'IP1 3 10 2'), (3, 10, 3, 'IP1 3 10 3'), (3, 10, 4, 'IP1 3 10 4'), (3, 11, 2, 'IP1 3 11 2'), (3, 11, 3, 'IP1 3 11 3'), (3, 11, 4, 'IP1 3 11 4'), (3, 12, 2, 'IP1 3 12 2'), (3, 12, 3, 'IP1 3 12 3'), (3, 12, 4, 'IP1 3 12 4'), (3, 13, 2, 'IP1 3 13 2'), (3, 13, 3, 'IP1 3 13 3'), (3, 13, 4, 'IP1 3 13 4'), (3, 14, 2, 'IP1 3 14 2'), (3, 14, 3, 'IP1 3 14 3'), (3, 14, 4, 'IP1 3 14 4'), (3, 15, 2, 'IP1 3 15 2'), (3, 15, 3, 'IP1 3 15 3'), (3, 15, 4, 'IP1 3 15 4'), (3, 16, 2, 'IP1 3 16 2'), (3, 16, 3, 'IP1 3 16 3'), (3, 16, 4, 'IP1 3 16 4'), (3, 17, 2, 'IP1 3 17 2'), (3, 17, 3, 'IP1 3 17 3'), (3, 17, 4, 'IP1 3 17 4'), (3, 18, 2, 'IP1 3 18 2'), (3, 18, 3, 'IP1 3 18 3'), (3, 18, 4, 'IP1 3 18 4'), (3, 19, 2, 'IP1 3 19 2'), (3, 19, 3, 'IP1 3 19 3'), (3, 19, 4, 'IP1 3 19 4'), (3, 20, 2, 'IP1 3 20 2'), (3, 20, 3, 'IP1 3 20 3'), (3, 20, 4, 'IP1 3 20 4'), (3, 21, 2, 'IP1 3 21 2'), (3, 21, 3, 'IP1 3 21 3'), (3, 21, 4, 'IP1 3 21 4'), (3, 22, 2, 'IP1 3 22 2'), (3, 22, 3, 'IP1 3 22 3'), (3, 22, 4, 'IP1 3 22 4'), (3, 22, 5, 'IP1 3 22 5'), (3, 22, 6, "Test Case '-[FairiesUITests.IndexedPortraitTests testIndexedThreeSlots]' passed")))
IP1_CONTRACT='00f8ccb064db0fbe1c02698d8223f2de95206e7f0f8f3542a92683e231d202ad'
IP1_EXPECTED=tuple(x for x in IP1_EXPECTED if x.method in (4,5,3))
def ip1_observe(raw,family,attempt):
    for sample in raw.splitlines():
        if re.fullmatch(r"ROOM view [0-9]{1,2},[01],[0-9]{1,2},[0-9]{1,2}(?:,[0-4]){12}",sample.strip()):
            print(sample.strip(),flush=True)
    for line in raw.splitlines():
        if re.fullmatch(r"ROOM numeric [01](?:,\d{1,4}){7}",line.strip()):
            print(line.strip(),flush=True)
    cursor=Cursor(IP1_EXPECTED)
    payload=raw.encode("utf8","strict")
    try:
        _feed(cursor,payload)
        cursor.finish()
    except Rejected:
        pass
    record=dict(family=family,attempt=attempt,contract=IP1_CONTRACT,output=digest(payload),**cursor.state())
    print("Portrait phase",json.dumps(record,sort_keys=True,separators=(",",":")),flush=True)
    return cursor


def ip1_confirm(cursor,executed,family,attempt):
    need(cursor.closed and not cursor.error and len(cursor.positions)==len(IP1_EXPECTED),
         "portrait sequence incomplete")
    need(tuple(executed)==TESTS,"portrait native result order changed")
    record=dict(family=family,attempt=attempt,contract=IP1_CONTRACT,positions=cursor.positions)
    print("Portrait verified",json.dumps(record,sort_keys=True,separators=(",",":")),flush=True)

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
    runner=raw.pop('indexed.py');cfg=raw.pop(FLOW)
    token=digest(runner).encode()
    need(cfg.count(token)==1 and digest(cfg.replace(token,b'@@DRIVER@@'))==CONFIG,'configuration changed')
    need(digest(pack({k:digest(v) for k,v in raw.items()}))==INPUTS,'engine inputs')
    meta=json.loads(raw.pop('indexed.json'))
    proj={k[8:]:v for k,v in raw.items() if k.startswith('neutral/')}
    need(meta['branch']==BRANCH and meta['files']=={k:digest(v) for k,v in proj.items()} and len(proj)==115 and
         meta['engine']==ENGINE and meta['neutral']==NEUTRAL and meta['version']==VERSION and
         meta['build']=='17' and meta['methods']==list(METHODS) and meta['ordinals']==list(ORDINALS) and
         meta['internal']==list(ORDER) and meta['families']==list(FAMILIES) and meta['steps']==list(STEPS) and
         len(meta['product'])==114 and meta['ip1']==IP1_CONTRACT and len(IP1_EXPECTED)==138,'plan identity')
    return proj,digest(cfg),digest(runner)
def integer(n,lo=0,hi=10**9):return type(n) is int and lo<=n<=hi
def check(v):need(v,'product identity')
def phase(doc,n):
    mark=[n,int((time.monotonic()-start)*1000)]
    doc['timeline'].append(mark)
    print('IXSTEP',*mark,flush=True)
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
         e['GITHUB_JOB']=='indexed' and e['RUNNER_ARCH']=='ARM64' and e['RUNNER_OS']=='macOS' and
         e['GITHUB_WORKFLOW']==FLOW_TITLE and e['GITHUB_WORKFLOW_REF']==e['GITHUB_REPOSITORY']+'/'+FLOW+'@'+branch and
         e['GITHUB_WORKFLOW_SHA']==e['GITHUB_SHA'] and re.fullmatch('[0-9a-f]{40}',e['GITHUB_SHA']) and
         re.fullmatch('[1-9][0-9]{4,19}',e['GITHUB_RUN_ID']) and e['INDEXED_EVENT_CREATED']=='true' and
         e['INDEXED_GROUP']=='both' and Path(e['GITHUB_WORKSPACE']).resolve(strict=True)==ROOT,'scope')
    event=json.loads(Path(e['GITHUB_EVENT_PATH']).read_bytes())
    need(event['created'] is True and event['before']=='0'*40 and event['after']==e['GITHUB_SHA'] and
         event['ref']==branch and event['deleted'] is False and event['forced'] is False and
         event['repository']['full_name']==e['GITHUB_REPOSITORY'],'not a first creation')
    return e['INDEXED_GROUP']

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
PHASES={4:(2,4,6,8),5:(7,),3:(4,9,14)}
FINGER=r'[a-f0-9]{64}'
def identity(mode,commit,run,cfg,driver):
    return dict(schema=1,branch=BRANCH,version=VERSION,number=17,engine=ENGINE,neutral=NEUTRAL,
                inputs=INPUTS,origin='github',workflow=FLOW,mode=mode,selected=list(ORDINALS),
                commit=commit,run=run,attempt=1,config=cfg,driver=driver,admitted=0,ip1=IP1_CONTRACT)
def blank(family):
    return dict(family=family,ordinals=list(ORDINALS),model='',runtime='',clean=False,reason=0,
                code=-1,counts=[],events=[],cases=[],markers=[],gates=[],probes=[],focus=[],
                lifecycle=[],elapsed=0,log='',proof=[],product='',invalid=False)
def decode_output(row,raw):
    need(type(raw)is bytes and 0<len(raw)<=LIMIT,'no output')
    row['log']=digest(raw)
    for lineNo,line in enumerate(raw.decode('utf-8','strict').splitlines(),1):
        line=line.strip()
        if line.startswith('Test Case '):
            match=re.fullmatch(r"Test Case '-\[FairiesUITests\.IndexedPortraitTests (testIndexed[A-Za-z0-9]+)\]' (started|passed|failed)(?: \([0-9.]+ seconds?\))?\.",line)
            if not match or match[1] not in TESTS or len(row['events'])>=6:row['invalid']=True;continue
            row['events'].append([lineNo,ORDER[TESTS.index(match[1])],('started','passed','failed').index(match[2])])
        elif line.startswith(('IX12 ','IP1 ')):
            if line.startswith('IX12 '):
                name,pat,limit='gates',r'IX12 ([345]) ([0-9]{1,2}) ([0-3])',8
            else:name,pat,limit='markers',r'IP1 ([345]) ([0-9]{1,2}) ([0-5])',132
            match=re.fullmatch(pat,line)
            if not match or len(row[name])>=limit:row['invalid']=True;continue
            row[name].append([lineNo,*map(int,match.groups())])
        elif line.startswith(('ROOM gate ','ROOM focus ')):
            name,size=('probes',36) if line.startswith('ROOM gate ') else ('focus',17)
            cells=line.split(' ',2)[-1].split(',')
            if len(row[name])>=3 or len(cells)!=size or any(not re.fullmatch(r'-?[0-9]{1,5}',n) for n in cells):
                row['invalid']=True;continue
            row[name].append([lineNo,list(map(int,cells))])

def lifecycle(device):
    # Query only the isolated app on the simulator just created in this family.
    check(str(uuid.UUID(device)).upper()==device)
    home=Path(sim('get_app_container',device,'local.fairies.reader','data',timeout=9))
    check(home.is_absolute() and home.is_dir() and not home.is_symlink())
    base=home.resolve(strict=True)
    check(device in base.parts and base.parent.name=='Application' and base.parent.parent.name=='Data')
    items=[]
    for n in ORDER:
        f=base/'Library'/'Caches'/('IX12-'+str(n)+'.bin')
        if not f.exists():continue
        check(f.is_file() and not f.is_symlink() and f.resolve(strict=True)==f)
        check(f.stat().st_nlink==1 and 1<=f.stat().st_size<=96)
        b=f.read_bytes()
        check(1<=len(b)<=96 and b[0]==1 and all(1<=x<=16 for x in b))
        items.append([n,list(b)])
    return items
def diagnostics(row):
    need(set(row)==set(blank(row['family'])) and row['family'] in FAMILIES and
         pack(row['ordinals'])==pack(ORDINALS) and type(row['clean'])is bool and
         type(row['invalid'])is bool and integer(row['code'],-255,255) and
         integer(row['elapsed'],0,GLOBAL_BUDGET*1000) and integer(row['reason'],0,5),'header')
    need(row['model'] in ('',*MODELS[row['family']]) and (row['runtime']=='' or
         re.fullmatch(r'com\.apple\.CoreSimulator\.SimRuntime\.iOS-26(?:-\d+)+',row['runtime'])),'target')
    need(all(x=='' or re.fullmatch(FINGER,x) for x in (row['product'],row['log'])),'digests')
    for name,size,cap in [('events',3,6),('markers',4,132),('gates',4,8),('probes',2,3),('focus',2,3)]:
        rows=row[name]
        need(type(rows)is list and len(rows)<=cap,'array')
        previous=0
        for r in rows:
            need(type(r)is list and len(r)==size and integer(r[0],previous+1),'ordinal')
            previous=r[0]
            if name in ('probes','focus'):
                v=r[1]
                need(type(v)is list and len(v)==(36 if name=='probes' else 17)
                       and all(integer(x,-99999,99999) for x in v) and 0<=v[0]<12,'diagnostic')
                if name=='probes':
                    need(v[1] in (0,1) and all(0<=x<=4 for x in v[4:16]) and
                         0<=v[16]<=8 and 0<v[17]<=145 and 0<=v[18]<=106 and
                         all(0<=x<=9999 for x in v[19:26]) and all(x in (0,1) for x in v[26:28]),'probe')
                else:need(v[7] in (0,1) and all(0<=x<=4096 for x in v[8:]),'focus')
            else:
                need(all(integer(x)for x in r) and r[1] in ORDER,'test')
                if name=='events':need(r[2]<=2,'status')
                if name=='gates':need(r[2] in PHASES[r[1]] and r[3]<=3,'gate')
                if name=='markers':need(r[2]<=STEPS[ORDER.index(r[1])] and r[3]<=5,'step')
    items=row['lifecycle']
    need(type(items)is list and len(items)<=3 and len({x[0]for x in items})==len(items),'lifecycle')
    for n,b in items:
        need(integer(n) and n in ORDER and type(b)is list and 0<len(b)<=96 and b[0]==1 and
             all(integer(c,1,16)for c in b),'image trace')

def steps_ok(row):
    # Preserve complete per-method IP1 sequences. A failed method can have only a prefix.
    stream=[]
    for key in ('events','markers','gates','probes','focus'):
        stream.extend((r[0],key,r[1:])for r in row[key])
    need(len(set(k for k,_,_ in stream))==len(stream),'ambiguous line')
    todo=list(ORDER);current=None;expected=[];position=0;needed=None;probe=None;stopped=False
    marks=[];methods=[]
    for i,k,v in sorted(stream):
        if k=='events':
            n,s=v
            if s==0:
                need(current is None and todo and n==todo.pop(0),'method start')
                current=n;position=0;needed=None;probe=None;stopped=False
                expected=[[e.step,e.phase] for e in IP1_EXPECTED if e.method==n and 0<=e.phase<=5]
            else:
                need(n==current,'foreign terminal')
                if s==1:need(position==len(expected) and needed is None and not stopped and not probe,'incomplete method')
                methods.append([ORDINALS[ORDER.index(n)],s]);current=None
            marks.append(i)
            continue
        need(current is not None,'out of method')
        if k=='markers':
            n,a,b=v
            need(n==current and not stopped and position<len(expected) and [a,b]==expected[position] and needed is None,'step order')
            if a in PHASES[n] and b==3:needed=(n,a)
            position+=1
            marks.append(i)
        elif k=='gates':
            n,a,b=v
            need(needed==(n,a),'misplaced availability')
            stopped=b!=3;needed=None
        elif k=='probes':
            need(probe is None,'extra probe');probe=v[0][0]
        else:
            need(probe==v[0][0],'foreign focus');probe=-1
    need(not todo and current is None and len(methods)==3 and not row['invalid'],'methods')
    need(pack(row['cases'])==pack(methods),'cases disagree')
    p=sum(v==1 for _,v in methods)
    need(pack(row['counts'])==pack([p,3-p,0,3]) and row['code']==(0 if p==3 else 65),'counts')
    need((len(marks)==138 and pack(row['proof'])==pack(marks)) if p==3 else row['proof']==[],'proof')
    return p==3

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
        names=verify_result(summary,details,device,runtime)
        with contextlib.redirect_stdout(io.StringIO()):
            cursor=ip1_observe(raw.decode('utf8'),row['family'],1)
            ip1_confirm(cursor,names,row['family'],1)
        proof=cursor.positions
    update=dict(counts=counts,cases=cases,proof=proof)
    steps_ok(dict(row,**update))
    row.update(update)

def run_target(doc,project,family,index,registered):
    row=blank(family)
    doc['devices'].append(row)
    t=time.monotonic()
    step=10*index
    phase(doc,step)
    device=None
    try:
        before=available_devices(sim)
        model,kind,runtime=select_hardware(before,family)
        row.update(model=model,runtime=runtime)
        tag='IndexedNeutral-'+str(uuid.uuid4())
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
            reply=subprocess.run(build,cwd=project,timeout=budget(950,1800),stdin=subprocess.DEVNULL,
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
        bundle=scratch/(family+'.xcresult')
        need(not bundle.exists(),'old bundle')
        cmd=['xcodebuild','test-without-building','-xctestrun',str(registered[0]),
             '-destination',dest,'-destination-timeout','180','-parallel-testing-enabled','NO',
             *['-only-testing:'+TARGET+'/IndexedPortraitTests/'+name for name in TESTS],
             '-resultBundlePath',str(bundle)]
        phase(doc,step+4)
        limit=budget(2050 if index==1 else 2320,1750 if index==1 else 200)
        try:
            row['code'],raw=execute_test(cmd,project,limit)
            decode_output(row,raw)
        except subprocess.TimeoutExpired as exc:
            if exc.output:
                with contextlib.suppress(Exception):decode_output(row,exc.output)
            raise
        finally:
            with contextlib.suppress(Exception):row['lifecycle']=lifecycle(device)
        phase(doc,step+5)
        def result(k):return json.loads(read('xcrun','xcresulttool','get','test-results',k,'--path',str(bundle)))
        parse_test(row,raw,result('summary'),result('tests'),device,runtime)
        need(_test_plan(scratch)==registered and product(scratch/'DerivedData')==row['product'],'changed after run')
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
        if row['reason']:row.update(counts=[],cases=[],proof=[])
        row['elapsed']=int((time.monotonic()-t)*1000)
        phase(doc,step+6)
    return registered

def newdoc(bound):
    return dict(bound,state=0,xcode='',sdk='',plan='',product='',timeline=[],devices=[],buildCode=-1)
def accept(doc,bound):
    need(set(doc)==set(newdoc(bound)) and pack({k:doc[k]for k in bound})==pack(bound) and
         integer(doc['state'],1,4) and integer(doc['buildCode'],-255,255),'document')
    for n in ('xcode','sdk'):
        need(doc[n]=='' or re.fullmatch(r'26(?:\.\d+){0,2}',doc[n]),'toolchain')
    for n in ('product','plan'):need(doc[n]=='' or re.fullmatch(FINGER,doc[n]),'product')
    timeline=doc['timeline'];expected=[0,1,2,3,10,11,12,13,14,15,16,20,21,23,24,25,26,30]
    need(type(timeline)is list and 0<len(timeline)<=len(expected),'timeline')
    older=-1
    for step,ms in timeline:
        need(integer(step) and step in expected and integer(ms,older,GLOBAL_BUDGET*1000),'time')
        expected=expected[expected.index(step)+1:]
        older=ms
    devices=doc['devices']
    need(type(devices)is list and len(devices)<=2,'family count')
    checks=[]
    for i,r in enumerate(devices):
        need(r['family']==FAMILIES[i] and (not r['product'] or r['product']==doc['product']),'families')
        checks.append(prove(r))
    if doc['state'] in (1,4):
        need(doc['product'] and doc['plan'] and doc['xcode'] and doc['sdk'] and doc['buildCode']==0 and
             len(devices)==2 and not any(r['reason']for r in devices) and
             [p[0]for p in timeline]==[0,1,2,3,10,11,12,13,14,15,16,20,21,23,24,25,26,30] and
             (doc['state']==1)==all(checks),'missing paired native result')
    return checks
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
    OUTPUT=Path(e['RUNNER_TEMP']).resolve(strict=True)/'indexed-arm.json'
    need(not OUTPUT.exists() and not OUTPUT.is_symlink(),'fresh output')
    proj,cfg,driver=inventory(ROOT)
    bound=identity(mode,e['GITHUB_SHA'],int(e['GITHUB_RUN_ID']),cfg,driver)
    doc=newdoc(bound)
    phase(doc,0)
    try:
        with tempfile.TemporaryDirectory(prefix='indexed-') as tmp:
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
            ok=[prove(row)for row in doc['devices']]
            doc['state']=2 if any(r['reason']for r in doc['devices']) else 1 if all(ok) else 4
            accept(doc,bound)
    except subprocess.TimeoutExpired:doc['state']=3
    except Exception:doc['state']=2
    report(doc,True)
    return 0 if doc['state']==1 else 1
if __name__=='__main__':
    try:rc=main()
    except Exception:
        print('IXSTEP 99 0',flush=True)
        rc=2
    raise SystemExit(rc)
