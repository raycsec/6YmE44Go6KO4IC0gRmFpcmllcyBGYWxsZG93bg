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
BRANCH='ci/engine-portrait17-1317'
FLOW='.github/workflows/portrait17-1317.yml'
VERSION='1.3.17'
ENGINE='f40f854a59c1a9a1205d972254c617c65533f49a'
NEUTRAL='c54b5e11846a0e1e75fff93e22eb7efe1d14d9ff943303da47dfe2cf7a469671'
INPUTS='8ddfebb1476602dfb9ebe53853eb6f1f63b86c97c88ce3b3ac5e56e6e06dffb3'
CONFIG='6848cecd17e1956ca0ad9a18c76516cd5469287a172421aca908858a55c0316f'
ORDINALS=(1,)
SELECTION={'iPhone': [1]}
FAMILIES=('iPhone',)
FLOW_TITLE='Portrait control transaction ARM 1.3.17'
GLOBAL_BUDGET=4200
METHODS=('testNeutralWindows',)
RECIPE='22c6f893fcedfc5420987eb8d2780d02fbe0b0d465b06bd014d096accde26849'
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
    runner=raw.pop('shots.py');cfg=raw.pop(FLOW)
    token=digest(runner).encode()
    need(cfg.count(token)==1 and digest(cfg.replace(token,b'@@DRIVER@@'))==CONFIG,'configuration changed')
    need(digest(pack({k:digest(v) for k,v in raw.items()}))==INPUTS,'engine inputs')
    need(digest(raw['shots.json'])==RECIPE,'plan')
    meta=json.loads(raw.pop('shots.json'))
    proj={k[8:]:v for k,v in raw.items() if k.startswith('neutral/')}
    need(meta['branch']==BRANCH and meta['files']=={k:digest(v)for k,v in proj.items()} and len(proj)==115 and
         meta['engine']==ENGINE and meta['neutral']==NEUTRAL and meta['version']==VERSION and meta['build']==22 and
         meta['methods']==list(METHODS) and meta['selection']==SELECTION and meta['diagnosticOnly'] is True and
         len(meta['product'])==114 and meta['cuts']==2,'plan identity')
    return proj,digest(cfg),digest(runner)
def integer(n,lo=0,hi=10**9):return type(n) is int and lo<=n<=hi
def check(v):need(v,'product identity')
def phase(doc,n):
    mark=[n,int((time.monotonic()-start)*1000)]
    doc['timeline'].append(mark)
    print('SHOTSTEP',*mark,flush=True)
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

def guard(e):
    branch='refs/heads/'+BRANCH
    need(e['GITHUB_EVENT_NAME']=='push' and e['GITHUB_REF']==branch and
         e['GITHUB_REF_TYPE']=='branch' and e['GITHUB_ACTIONS']=='true' and e['GITHUB_RUN_ATTEMPT']=='1' and
         e['GITHUB_JOB']=='shots' and e['RUNNER_ARCH']=='ARM64' and e['RUNNER_OS']=='macOS' and
         e['GITHUB_WORKFLOW']==FLOW_TITLE and e['GITHUB_WORKFLOW_REF']==e['GITHUB_REPOSITORY']+'/'+FLOW+'@'+branch and
         e['GITHUB_WORKFLOW_SHA']==e['GITHUB_SHA'] and re.fullmatch('[0-9a-f]{40}',e['GITHUB_SHA']) and
         re.fullmatch('[1-9][0-9]{4,19}',e['GITHUB_RUN_ID']) and e['SHOTS_EVENT_CREATED']=='true' and
         e['SHOTS_GROUP']=='windows' and Path(e['GITHUB_WORKSPACE']).resolve(strict=True)==ROOT,'scope')
    event=json.loads(Path(e['GITHUB_EVENT_PATH']).read_bytes())
    need(event['created'] is True and event['before']=='0'*40 and event['after']==e['GITHUB_SHA'] and
         event['ref']==branch and event['deleted'] is False and event['forced'] is False and
         event['repository']['full_name']==e['GITHUB_REPOSITORY'],'not a first creation')
    return e['SHOTS_GROUP']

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
    for binary in (app/'Fairies',plugin/'FairiesUITests'):
        need(binary.resolve()==binary and binary.is_file() and binary.is_relative_to(shared),'binary path')
        need(read('/usr/bin/lipo','-archs',str(binary)).split()==['arm64'],'simulator slice')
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





P13_SWIFT = '// Native simulator-only PNG normalizer. Read the original IHDR and lossless\n// scanlines, preserve colour chunks verbatim, never render or resample.\nimport Foundation\n\ntypealias Bytes = [UInt8]\nstruct Invalid: Error { let code:Int }\nfunc require(_ test:Bool,_ code:Int) throws {\n    if !test { throw Invalid(code:code) }\n}\nfunc u32(_ b:Bytes,_ i:Int) -> Int {\n    (Int(b[i]) << 24) | (Int(b[i+1]) << 16) | (Int(b[i+2]) << 8) | Int(b[i+3])\n}\nfunc be(_ value:Int) -> Bytes {\n    [UInt8(truncatingIfNeeded:value>>24), UInt8(truncatingIfNeeded:value>>16),\n     UInt8(truncatingIfNeeded:value>>8),UInt8(truncatingIfNeeded:value)]\n}\nfunc crc(_ b:Bytes,_ start:Int,_ count:Int) -> Int {\n    b.withUnsafeBufferPointer { Int(p13crc($0.baseAddress!+start,Int32(count))) }\n}\nfunc chunk(_ type:String,_ payload:Bytes) -> Bytes {\n    var a=be(payload.count)+Array(type.utf8)+payload\n    let check=crc(a,4,a.count-4)\n    a+=be(check)\n    return a\n}\nfunc unzip(_ b:Bytes,_ n:Int) throws -> Bytes {\n    var out=Bytes(repeating:0,count:n)\n    let size=b.withUnsafeBufferPointer { src in\n        out.withUnsafeMutableBufferPointer { dst in\n            p13inflate(src.baseAddress!,Int32(src.count),dst.baseAddress!,Int32(dst.count))\n        }\n    }\n    try require(size==n,11)\n    return out\n}\nfunc zipRows(_ b:Bytes) throws -> Bytes {\n    var out=Bytes(repeating:0,count:b.count+b.count/100+2048)\n    let size=b.withUnsafeBufferPointer { src in\n        out.withUnsafeMutableBufferPointer { dst in\n            p13compress(src.baseAddress!,Int32(src.count),dst.baseAddress!,Int32(dst.count))\n        }\n    }\n    try require(size>0,12)\n    out.removeLast(out.count-Int(size))\n    return out\n}\nfunc unfilter(_ b:Bytes,_ width:Int,_ height:Int,_ step:Int) throws -> Bytes {\n    let stride=width*step\n    var out=Bytes(repeating:0,count:stride*height)\n    for y in 0..<height {\n        let offset=y*(stride+1)\n        let filter=b[offset]\n        try require(filter<=4,13)\n        for x in 0..<stride {\n            let i=y*stride+x\n            let a=x<step ? 0:Int(out[i-step])\n            let c=(y==0 || x<step) ? 0:Int(out[i-stride-step])\n            let d=y==0 ? 0:Int(out[i-stride])\n            let predict:Int\n            switch filter {\n            case 0:predict=0\n            case 1:predict=a\n            case 2:predict=d\n            case 3:predict=(a+d)/2\n            default:\n                let pa=abs(d-c),pd=abs(a-c),pc=abs(a+d-c-c)\n                predict=pa<=pd && pa<=pc ? a : (pd<=pc ? d : c)\n            }\n            out[i]=b[offset+1+x] &+ UInt8(predict)\n        }\n    }\n    return out\n}\nfunc packed(_ raw:Bytes,_ w:Int,_ h:Int,_ step:Int,_ orientation:Int) throws -> Bytes {\n    let nw=orientation>=5 ? h:w, nh=orientation>=5 ? w:h\n    let line=nw*step\n    var grid=Bytes(repeating:0,count:line*nh)\n    for y in 0..<h {\n        for x in 0..<w {\n            let ox:Int,oy:Int\n            switch orientation {\n            case 1:ox=x;oy=y\n            case 2:ox=w-x-1;oy=y\n            case 3:ox=w-x-1;oy=h-y-1\n            case 4:ox=x;oy=h-y-1\n            case 5:ox=y;oy=x\n            case 6:ox=h-y-1;oy=x\n            case 7:ox=h-y-1;oy=w-x-1\n            default:ox=y;oy=w-x-1\n            }\n            let a=(y*w+x)*step, b=(oy*nw+ox)*step\n            for c in 0..<step { grid[b+c]=raw[a+c] }\n        }\n    }\n    // Verify using independent destination-to-source indexing for every byte.\n    for y in 0..<nh {\n        for x in 0..<nw {\n            let sx=(orientation>=5 ? y:x), sy=(orientation>=5 ? x:y)\n            let mx=orientation==2 || orientation==3 || orientation==7 || orientation==8\n            let my=orientation==3 || orientation==4 || orientation==6 || orientation==7\n            let a=((my ? h-1-sy:sy)*w+(mx ? w-1-sx:sx))*step\n            let b=(y*nw+x)*step\n            for c in 0..<step { try require(grid[b+c]==raw[a+c],14) }\n        }\n    }\n    var rows=Bytes(repeating:0,count:(line+1)*nh)\n    for y in 0..<nh {\n        let start=y*line,k=y*(line+1)\n        rows[k]=1\n        for x in 0..<line {\n            rows[k+1+x]=grid[start+x] &- (x<step ? 0:grid[start+x-step])\n        }\n    }\n    let zipped=try zipRows(rows)\n    let back=try unzip(zipped,rows.count)\n    try require(back==rows,15)\n    let pixels=try unfilter(back,nw,nh,step)\n    try require(pixels==grid,16)\n    return zipped\n}\nfunc direction(_ f:Bytes) throws -> Int {\n    var a=f\n    if a.starts(with:[69,120,105,102,0,0]) {a.removeFirst(6)}\n    try require(a.count>=8,17)\n    let le=a[0]==73 && a[1]==73\n    try require(le || a[0]==77 && a[1]==77,17)\n    func short(_ i:Int)->Int {\n        le ? Int(a[i])+256*Int(a[i+1]):256*Int(a[i])+Int(a[i+1])\n    }\n    func long(_ i:Int)->Int {\n        le ? short(i)+65536*short(i+2):65536*short(i)+short(i+2)\n    }\n    let offset=long(4)\n    try require(short(2)==42 && offset>=8 && offset+2<=a.count,17)\n    let count=short(offset)\n    try require(offset+2+count*12<=a.count,17)\n    var result=0\n    for k in 0..<count {\n        let i=offset+2+k*12\n        if short(i)==274 {\n            try require(result==0 && short(i+2)==3 && long(i+4)==1,17)\n            result=short(i+8)\n            try require((1...8).contains(result),17)\n        }\n    }\n    return result\n}\nfunc convert(_ raw:Bytes,_ frame:[Int]) throws -> (Bytes,[Int]) {\n    let sig:Bytes=[137,80,78,71,13,10,26,10]\n    try require(raw.count>1024 && raw.count<=8_000_000 && raw.starts(with:sig),1)\n    try require(frame.count==7 && (600...1100).contains(frame[0]) && (300...530).contains(frame[1])\n        && frame[0]*10>frame[1]*17 && frame[2...3].allSatisfy{(0...3302).contains($0)}\n        && (0...8).contains(frame[4]) && (0...8).contains(frame[5]) && [0,6,8].contains(frame[6]),2)\n    var ihdr=Bytes(),colors=Bytes(),idat=Bytes()\n    var i=8,seen=Set<String>(),last="",count=0,exif=0,removed=0\n    let keep=["gAMA","cHRM","sRGB","iCCP","cICP","mDCV","cLLI","PLTE","tRNS","sBIT","pHYs","bKGD"]\n    let remove=["iDOT","tEXt","zTXt","iTXt","tIME","eXIf","sPLT"]\n    while i<raw.count {\n        count+=1\n        try require(i+12<=raw.count && count<=4096,3)\n        let n=u32(raw,i),end=i+8+n\n        try require(end+4<=raw.count && crc(raw,i+4,n+4)==u32(raw,end),4)\n        let tag=String(decoding:raw[i+4..<i+8],as:UTF8.self)\n        try require((tag=="IHDR")==seen.isEmpty,5)\n        if tag != "IDAT" && !remove.contains(tag) { try require(!seen.contains(tag),5) }\n        if tag=="IHDR" {\n            try require(n==13,5)\n            ihdr=Bytes(raw[i+8..<end])\n        } else if tag=="IDAT" {\n            try require(!seen.contains(tag) || last==tag,5)\n            idat+=raw[i+8..<end]\n        } else if tag=="IEND" {\n            try require(n==0 && end+4==raw.count,5)\n        } else if keep.contains(tag) {\n            try require(!seen.contains("IDAT"),5)\n            if tag=="pHYs" { try require(n==9 && u32(raw,i+8)==u32(raw,i+12),20) }\n            colors+=raw[i..<end+4]\n        } else if let bit=remove.firstIndex(of:tag) {\n            if tag=="eXIf" {\n                try require(!seen.contains(tag),17)\n                exif=try direction(Bytes(raw[i+8..<end]))\n            }\n            removed |= 1<<bit\n        } else { throw Invalid(code:6) }\n        seen.insert(tag)\n        last=tag\n        i=end+4\n    }\n    try require(last=="IEND" && ihdr.count==13 && !idat.isEmpty,5)\n    let w=u32(ihdr,0),h=u32(ihdr,4),depth=Int(ihdr[8]),kind=Int(ihdr[9])\n    try require((depth==8 || depth==16) && (kind==2 || kind==6) && ihdr[10...12].allSatisfy{$0==0},7)\n    let nw=max(w,h),nh=min(w,h)\n    let scale=(1...3).first{abs(frame[0]*$0-nw)<=2 && abs(frame[1]*$0-nh)<=2}\n    try require(scale != nil,8)\n    if frame[2] != 0 || frame[3] != 0 {\n        try require(max(frame[2],frame[3])==nw && min(frame[2],frame[3])==nh,9)\n    }\n    var orientation=0,chosen=0\n    let candidates=[exif,frame[5],frame[4],frame[6]]\n    for (k,v) in candidates.enumerated() where v>0 {\n        if (v>=5)==(w<h) { orientation=v;chosen=k+1;break }\n    }\n    if w>h && orientation==0 {orientation=1;chosen=5}\n    try require(orientation>0 && (orientation>=5)==(w<h),10)\n    let step=(kind==2 ? 3:4)*(depth/8)\n    let uncompressed=try unzip(idat,(w*step+1)*h)\n    let rawGrid=try unfilter(uncompressed,w,h,step)\n    let encoded=orientation==1 ? idat:try packed(rawGrid,w,h,step,orientation)\n    let header=be(nw)+be(nh)+Bytes(ihdr[8...])\n    var z=sig+chunk("IHDR",header)\n    z+=colors\n    z+=chunk("IDAT",encoded)\n    z+=chunk("IEND",[])\n    try require(z.count>1024 && z.count<=12_800_000,19)\n    return (z,[w,h,depth,kind,exif,orientation,chosen,removed])\n}\ndo {\n    let args=CommandLine.arguments.dropFirst().compactMap(Int.init)\n    let input=FileHandle.standardInput.readDataToEndOfFile()\n    let (output,metrics)=try convert(Bytes(input),args)\n    FileHandle.standardError.write(Data(("P13 "+metrics.map{String($0)}.joined(separator:" ")+"\\n").utf8))\n    FileHandle.standardOutput.write(Data(output))\n} catch let error as Invalid {\n    FileHandle.standardError.write(Data(("P13ERR \\(error.code)\\n").utf8))\n    exit(2)\n} catch { exit(3) }\n'
"""Embed in the isolated simulator adapter. No screenshots of the host, screen, or other apps."""
import subprocess, tempfile, contextlib, hashlib, os, re, stat, struct, threading, uuid, zlib
from pathlib import Path

_E13_NAMES={1401: '17-phone.png', 1402: '17-square.png'}
_E13_OWNER="local.fairies.reader.uitests.xctrunner"
_E13_LIMIT=8000000

def _e13_require(ok):
    if not ok:raise ValueError("invalid neutral window proof")

def _e13_home(sim,device):
    _e13_require(str(uuid.UUID(device)).upper()==device)
    home=Path(sim("get_app_container",device,_E13_OWNER,"data",timeout=5))
    _e13_require(home.is_absolute() and home.is_dir() and not home.is_symlink())
    root=home.resolve(strict=True)
    parts=root.parts
    _e13_require(len(parts)>=7 and parts[-7]=="Devices" and parts[-6].upper()==device and
                 parts[-5:-1]==("data","Containers","Data","Application") and
                 str(uuid.UUID(parts[-1])).upper()==parts[-1].upper())
    return root/"Library"/"Caches"/"EarlyViews14"

def _e13_load(folder,name):
    path=folder/name
    _e13_require(path.parent==folder and path.resolve(strict=True)==path and not path.is_symlink())
    def valid(s):
        _e13_require(stat.S_ISREG(s.st_mode) and s.st_nlink==1 and 1024<s.st_size<=_E13_LIMIT)
        return (s.st_dev,s.st_ino,s.st_mtime_ns,s.st_size)
    identity=valid(path.lstat())
    with path.open("rb") as f:
        _e13_require(valid(os.fstat(f.fileno()))==identity)
        data=f.read(_E13_LIMIT+1)
        _e13_require(valid(os.fstat(f.fileno()))==identity)
    _e13_require(valid(path.lstat())==identity and len(data)==identity[-1])
    return data

def _e13_poll(store,how):
    folder=store["folder"]
    if folder is None or not folder.is_dir():return
    for code in _E13_NAMES:
        if code in store["data"]:continue
        with contextlib.suppress(Exception):
            data=_e13_load(folder,"e14-%d.png"%code)
            store["data"][code]=(data,how)

def early_watch(sim,device):
    """Begin after provisioning the fresh isolated simulator and before xcodebuild."""
    with contextlib.suppress(Exception):
        stop=threading.Event()
        store={"device":device,"folder":None,"stop":stop,"data":{}}
        def sample():
            # This runner may be uninstalled when the test exits. Only retain two exact paths.
            iteration=0
            while not stop.is_set() and len(store["data"])<len(_E13_NAMES):
                with contextlib.suppress(Exception):
                    if iteration%20==0 or store["folder"] is None:
                        store["folder"]=_e13_home(sim,device)
                    _e13_poll(store,"live")
                iteration+=1
                stop.wait(1.5 if store["folder"] is None else 0.25)
        store["thread"]=threading.Thread(target=sample,name="neutral-xct-window",daemon=True)
        store["thread"].start()
        return store

_E13_HEADER="#include <zlib.h>\nstatic inline unsigned int p13crc(const unsigned char *src,int count) {\n    return (unsigned int)crc32(0,src,(unsigned int)count);\n}\nstatic inline int p13inflate(const unsigned char *src,int n,unsigned char *dst,int cap){\n    unsigned long size=(unsigned long)cap;\n    int status=uncompress(dst,&size,src,(unsigned long)n);\n    return status==0 ? (int)size : -1;\n}\nstatic inline int p13compress(const unsigned char *src,int n,unsigned char *dst,int cap){\n    unsigned long size=(unsigned long)cap;\n    int status=compress2(dst,&size,src,(unsigned long)n,4);\n    return status==0 ? (int)size : -1;\n}\n"
_E13_MAX=12800000
_E13_COLOR=(b"gAMA",b"cHRM",b"sRGB",b"iCCP",b"cICP",b"mDCV",b"cLLI",b"PLTE",b"tRNS",b"sBIT",b"pHYs",b"bKGD")
_E13_DROP=(b"iDOT",b"tEXt",b"zTXt",b"iTXt",b"tIME",b"eXIf",b"sPLT")

def _e13_sha(data):return hashlib.sha256(data).hexdigest()
def _e13_check(data,output):
    # Read-only PNG checks. No synthesis, scaling, orientation or encoding in Python.
    need=_e13_require
    need(type(data)is bytes and 1024<len(data)<=(_E13_MAX if output else _E13_LIMIT))
    need(data[:8]==b"\x89PNG\r\n\x1a\n")
    i=8;chunks=[];idat=[];color=hashlib.sha256();removed=0
    while i<len(data):
        need(i+12<=len(data) and len(chunks)<4096)
        n,tag=struct.unpack_from(">I4s",data,i);end=i+8+n
        need(end+4<=len(data) and zlib.crc32(data[i+4:end])==struct.unpack_from(">I",data,end)[0])
        block=data[i+8:end]
        need((tag==b"IHDR")==bool(not chunks))
        if tag==b"IHDR":
            need(n==13)
            w,h,depth,kind,comp,filt,interlace=struct.unpack(">IIBBBBB",block)
            need(598<=max(w,h)<=3302 and 298<=min(w,h)<=1592 and max(w,h)>1.68*min(w,h))
            need(depth in (8,16) and kind in (2,6) and comp==filt==interlace==0)
            if output:need(w>h)
        elif tag==b"IDAT":
            need(not idat or chunks[-1]==tag)
            idat.append(block)
        elif tag==b"IEND":need(end+4==len(data) and n==0)
        elif tag in _E13_COLOR:
            need(not idat and tag not in chunks)
            if tag==b"iCCP":
                key,sep,body=block.partition(b"\0")
                need(1<=len(key)<=79 and sep and body[:1]==b"\0")
                d=zlib.decompressobj()
                icc=d.decompress(body[1:],1048577)
                need(d.eof and not d.unused_data and 128<=len(icc)<=1048576 and
                     icc[36:40]==b"acsp" and icc[16:20]==b"RGB ")
            if tag==b"pHYs":need(n==9 and block[:4]==block[4:8])
            fixed={b"gAMA":4,b"cHRM":32,b"sRGB":1,b"sBIT":3 if kind==2 else 4,b"bKGD":6,
                   b"cICP":4,b"mDCV":24,b"cLLI":8}
            if tag in fixed:need(n==fixed[tag])
            if tag==b"tRNS":need(kind==2 and n==6)
            if tag==b"PLTE":need(0<n<=768 and n%3==0)
            color.update(data[i:end+4])
        else:
            need(not output and tag in _E13_DROP)
            removed|=1<<_E13_DROP.index(tag)
        chunks.append(tag);i=end+4
    need(chunks[-1:]==[b"IEND"] and idat)
    stream=b"".join(idat)
    stride=1+w*(3 if kind==2 else 4)*(depth//8)
    d=zlib.decompressobj()
    rows=d.decompress(stream,stride*h+1)
    need(d.eof and not d.unused_data and not d.unconsumed_tail and len(rows)==stride*h)
    need(max(rows[::stride])<=4)
    return [w,h,depth,kind],color.hexdigest(),removed

def _e13_meta(d):
    # fW, fH, cgW, cgH, UIImage, ImageIO, device, source W/H/depth/kind, Exif, chosen code, source, removed, error
    need=_e13_require
    need(type(d)is list and len(d)==16 and all(type(i)is int and 0<=i<=9999 for i in d))
    fw,fh,cw,ch,ui,prop,physical,w,h,depth,kind,exif,orient,origin,removed,err=d
    need(600<=fw<=1100 and 300<=fh<=530 and fw>fh*1.7 and err==0)
    need(ui<=8 and prop<=8 and physical in (0,6,8) and exif<=8 and 0<=removed<128)
    need(depth in (8,16) and kind in (2,6) and 1<=orient<=8)
    dims=[max(w,h),min(w,h)]
    need(any(abs(fw*k-dims[0])<=2 and abs(fh*k-dims[1])<=2 for k in (1,2,3)))
    need((cw==ch==0) or sorted((cw,ch),reverse=True)==dims)
    need(next(((k,v) for k,v in enumerate((exif,prop,ui,physical,1),1) if v and (v>=5)==(w<h)),None)==(origin,orient))
    return dims

def validate(early,name=None,data=None):
    need=_e13_require
    need(type(early)is dict and set(early)=={"v","seen","diag","files"} and type(early["v"])is int and early["v"]==3)
    slots={str(k) for k in _E13_NAMES}
    seen=early["seen"];diag=early["diag"];files=early["files"]
    need(type(seen)is dict and type(diag)is dict and type(files)is dict and set(seen)==set(diag)==slots)
    need(set(files)=={v for k,v in _E13_NAMES.items() if seen[str(k)]==0})
    for k,filename in _E13_NAMES.items():
        status=seen[str(k)];d=diag[str(k)]
        need(type(status)is int and 0<=status<=24 and type(d)is list and len(d)==16)
        need(all(type(x)is int and 0<=x<=9999 for x in d))
        if status:continue
        dims=_e13_meta(d)
        r=files[filename]
        need(type(r)is dict and set(r)=={"code","pixels","bytes","rawBytes","sha256","rawSHA256","colorSHA256","via"})
        need(type(r["code"])is int and r["code"]==k and r["via"] in ("live","exit") and r["pixels"]==dims)
        need(type(r["pixels"])is list and all(type(v)is int for v in r["pixels"]))
        need(type(r["bytes"])is int and 1024<r["bytes"]<=_E13_MAX and type(r["rawBytes"])is int and 1024<r["rawBytes"]<=_E13_LIMIT)
        need(all(type(r[a])is str and re.fullmatch("[0-9a-f]{64}",r[a]) for a in ("sha256","rawSHA256","colorSHA256")))
        if d[12]!=1 or d[14]:need(r["sha256"]!=r["rawSHA256"])
    if name is None:need(data is None);return True
    need(type(name)is str and name in files and type(data)is bytes)
    row=files[name];d=diag[str(row["code"])]
    need(len(data)==row["bytes"] and _e13_sha(data)==row["sha256"])
    info,color,removed=_e13_check(data,True)
    need(not removed and row["pixels"]+d[9:11]==info and row["colorSHA256"]==color)
    return True

def _e13_compile(home):
    # A single local helper is compiled from the already pinned, embedded source.
    src=home/"Reorient.swift";header=home/"Bridge.h";exe=home/"Reorient"
    src.write_text(P13_SWIFT,encoding="ascii")
    header.write_text(_E13_HEADER,encoding="ascii")
    q=subprocess.run(["/usr/bin/xcrun","--sdk","macosx","swiftc","-O","-swift-version","5","-import-objc-header",
                      str(header),str(src),"-lz","-o",str(exe)],cwd=home,timeout=100,
                      stdin=subprocess.DEVNULL,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
    _e13_require(q.returncode==0 and exe.is_file() and not exe.is_symlink())
    return exe

def _e13_native(exe,raw,frame,d):
    r=subprocess.run([str(exe),*map(str,frame)],input=raw,stdout=subprocess.PIPE,stderr=subprocess.PIPE,timeout=45)
    if r.returncode:
        e=re.fullmatch(rb"P13ERR ([0-9]{1,2})\n",r.stderr)
        d[15]=int(e[1]) if e else 99
        raise ValueError("native orientation")
    _e13_require(re.fullmatch(rb"P13(?: [0-9]{1,4}){8}\n",r.stderr))
    d[7:15]=list(map(int,r.stderr.split()[1:]))
    return r.stdout

def _e13_rows(raw):
    records={k:set() for k in _E13_NAMES}
    for m in re.finditer(r"(?m)(?:^|\s)E14WIN (1401|1402) ([0-8]|1[5-8]) ([0-9]{1,7}) (-|[a-f0-9]{64})((?: [0-9]{1,4}){7})[ \t]*\r?$",raw):
        records[int(m[1])].add((int(m[2]),int(m[3]),m[4],tuple(map(int,m[5].split()))))
    return records

def early_gather(sim,device,repo,bundle,raw,watch=None):
    seen={str(k):9 for k in _E13_NAMES};diag={str(k):[0]*16 for k in _E13_NAMES}
    files={};result={"v":3,"seen":seen,"diag":diag,"files":files}
    store={"device":device,"folder":None,"data":{}}
    if watch is not None:
        watch["stop"].set()
        watch["thread"].join(timeout=7)
        if watch["thread"].is_alive() or watch["device"]!=device:return result
        store=watch
    if not raw:return result
    records=_e13_rows(raw)
    with contextlib.suppress(Exception):
        if any(k not in store["data"] and rs for k,rs in records.items()):
            store["folder"]=_e13_home(sim,device)
    with contextlib.suppress(Exception):_e13_poll(store,"exit")
    dest=Path(repo)/"early-views"
    created=False;compiled=False;exe=None
    with tempfile.TemporaryDirectory(prefix="p13-local-") as td:
        for code,name in _E13_NAMES.items():
            key=str(code);d=diag[key]
            if not records[code]:continue
            if len(records[code])!=1:seen[key]=10;continue
            status,size,digest,frame=next(iter(records[code]))
            if status!=0:seen[key]=status;continue
            d[:7]=frame
            seen[key]=11
            if code not in store["data"]:continue
            data,how=store["data"][code]
            with contextlib.suppress(Exception):
                seen[key]=12
                _e13_require(size==len(data) and _e13_sha(data)==digest and how in ("live","exit"))
                seen[key]=13
                info,color,removed=_e13_check(data,False)
                d[7:11]=info
                d[14]=removed
                seen[key]=19
                if not compiled:
                    compiled=True
                    exe=_e13_compile(Path(td))
                _e13_require(exe is not None)
                seen[key]=20
                normalized=_e13_native(exe,data,frame,d)
                seen[key]=21
                _e13_require(info==d[7:11] and removed==d[14])
                dims=_e13_meta(d)
                seen[key]=22
                final,after,left=_e13_check(normalized,True)
                _e13_require(final==dims+info[2:] and color==after and not left)
                seen[key]=14
                if not created:
                    dest.mkdir(exist_ok=False)
                    created=True
                _e13_require(not dest.is_symlink() and dest.resolve(strict=True).parent==Path(repo).resolve(strict=True))
                output=dest/name
                tmp=dest/("."+name+".tmp")
                with tmp.open("xb") as target:_e13_require(target.write(normalized)==len(normalized))
                _e13_require(tmp.read_bytes()==normalized and not output.exists() and not output.is_symlink())
                tmp.rename(output)
                files[name]=dict(code=code,bytes=len(normalized),sha256=_e13_sha(normalized),pixels=dims,via=how,
                                 rawBytes=size,rawSHA256=digest,colorSHA256=color)
                seen[key]=0
    validate(result)
    return result



def controls_ok(d):
    # Thousandths of a point. Verify the four samples per viewport, not just the XCTest result.
    n=d['lines'];r=d['controls']
    need(type(r)is list and len(r)<=8,'samples')
    slots={}
    for row in r:
        need(type(row)is list and len(row)==26 and all(type(v)is int for v in row) and integer(row[0],1,n)
             and row[1] in (1,2) and integer(row[2],0,3) and integer(row[3],0,6)
             and integer(row[4],0,191) and row[5] in (0,1,2),'control sample')
        i,shape,phase,drags,flags,label,*v=row
        need(all(0<=x<9000000 for x in v[:12]) and all(-9000000<x<9000000 for x in v[12:]),'bounds')
        need((shape,phase) not in slots,'duplicate')
        slots[shape,phase]=row
        w,h,left,top,right,bottom,roomw,roomh,x,y,width,height=v[:12]
        sw,sh=w-left-right,h-top-bottom
        need(600000<=w<=1100000 and 360000<=h<=530000 and w>h*1.7 and min(sw,sh)>=360000,'screen')
        if shape==1:need(abs(sw-roomw)<500 and abs(sh-roomh)<500,'natural')
        else:need(roomw==roomh==360000,'square')
        ox,oy=left+(sw-roomw)/2,top+(sh-roomh)/2
        need(width>=88000 and height>=44000 and x>=ox-340 and y>=oy-340 and
             x+width<=ox+roomw+340 and y+height<=oy+roomh+340,'frame')
        if phase in (1,2):
            need(flags==127 and label in (1,2),'clickable')
            a,b=v[12:16],v[16:20]
            for cx,cy,cw,ch in (a,b):
                need(cw>=44000 and ch>=44000 and cx>=x-1 and cy>=y-1 and
                     cx+cw<=x+width+1 and cy+ch<=y+height+1,'fully contained')
            need(a[0]+a[2]<=b[0] or b[0]+b[2]<=a[0] or a[1]+a[3]<=b[1] or b[1]+b[3]<=a[1],'overlap')
        if phase==0:need(drags==0,'initial drag')
        if phase==3:need(flags & 3 == 1 and flags & 8 and flags & 192==128 and label in (1,2),'clear result')
    need(r==sorted(r),'order')
    for shape in (1,2):
        base=(shape-1)*8
        expected=[base,base+1,base+2,120,121,base+3,1400+shape,base+4,122,base+5,123,base+6,base+7]
        series=sorted([[i,k]for i,k in d['markers'] if base<=k<base+8 or k==16+shape]+
                      [[v[0],v[1]]for v in d['windows']if v[1]==1400+shape]+
                      [[i,120+k] for i,s,k,*_ in r if s==shape])
        if any(k==16+shape for i,k in series):
            need(d['cases']!=[[1,1]] and (shape,1) not in slots,'failure-only frame')
            expected=expected[:4 if (shape,0) in slots else 3]+[16+shape,1400+shape]
        need(len({i for i,k in series})==len(series) and
             [k for i,k in series]==expected[:len(series)],'reordered')
        if series:need(d['events'] and d['events'][0][0]<series[0][0] and
                       (len(d['events'])<2 or series[-1][0]<d['events'][1][0]),'test scope')
        if d['cases']==[[1,1]]:need(len(series)==len(expected),'incomplete route')
        if (shape,1) in slots:
            before=slots[shape,1];first=slots[shape,0]
            need(before[6:18]==first[6:18] and (not first[5] or first[5]==before[5]),'initial')
            if before[3]==0:need(before[4:]==first[4:],'first frame')
            for win in d['windows']:
                if win[1]==1400+shape and win[2]==0:
                    need([round(v/1000) for v in before[6:8]]==win[5:7],'owner')
            if (shape,2) in slots:
                changed=slots[shape,2]
                need(changed[3]==before[3] and changed[5]==3-before[5] and
                     changed[6:18]==before[6:18],'order result')
                if (shape,3) in slots:
                    final=slots[shape,3]
                    need(final[3]==before[3] and final[5]==changed[5] and
                         final[6:14]==before[6:14],'clear result')
    trace=[(i,k-16 if k>16 else 1+int(k>=8))for i,k in d['markers']]+[(v[0],v[1]-1400)for v in d['windows']]+[(v[0],v[1]) for v in r]
    need(len({i for i,k in trace})==len(trace) and [s for _,s in sorted(trace)]==sorted(s for _,s in trace),'scope')

def order17_line(doc,i,s):
    hit=re.fullmatch(r'P17ORDER((?: (?:0|[1-9][0-9]{0,6})){10})',s)
    if not hit or len(doc['order17'])>=16:
        doc['invalid']=True
        return
    doc['order17'].append([i,*map(int,hit[1].split())])

def order17_check(d):
    stream=d['order17']
    need(type(stream) is list and len(stream)<=16,'order count')
    seen={row[0] for key in ('events','markers','windows','controls') for row in d[key]}
    need(all(type(r)is list and len(r)==11 and all(type(x)is int and 0<=x<=9999999 for x in r)
        and 1<=r[0]<=d['lines'] and r[1] in (1,2) for r in stream),'order format')
    indexes=[r[0] for r in stream]
    need(indexes==sorted(set(indexes)) and not seen.intersection(indexes),'order index')
    for shape in (1,2):
        base=(shape-1)*8
        rows=[row for row in stream if row[1]==shape]
        before=next((r for r in d['controls'] if r[1:3]==[shape,1]),None)
        after=next((r for r in d['controls'] if r[1:3]==[shape,2]),None)
        at=next((i for i,k in d['markers'] if k==base+4),0)
        need(not after or rows,'missing order evidence')
        if not rows:continue
        end=min([z for z in seen if z>at],default=d['lines']+1)
        need(before and before[0]<at<rows[0][0] and rows[-1][0]<end,'order span')
        phases=[r[2] for r in rows]
        routes=([0,1,2,3,4],[0,1,2,5,6,7],[0,1,2,3,5,6,7],[0,1,2,3,4,5,6,7])
        need(any(seq[:len(rows)]==phases for seq in routes),'order transition')
        need(not after or phases==routes[0],'incomplete or failed order')
        wanted=3-before[5]
        previous=None
        for row in rows:
            _,_,step,ms,polls,ax,flags,label,delta,typed,counter=row
            need(polls<=999 and ax<=3 and flags<=255 and label<=2 and delta<=15,'order range')
            if previous:
                need(ms>=previous[3] and polls>=previous[4],'order time')
                if previous[4]==polls:need(ax==previous[5],'unstable poll')
                if previous[2] not in (1,2):need(polls==previous[4],'extra polls')
            if step<2:need(polls==ax==0,'early label')
            else:need(polls>0 and ax>0,'label missing')
            if step==2:need(polls==1,'first poll')
            if step==3:need(ax==wanted,'unconfirmed label')
            if step==0:need(flags==127 and label==before[5] and delta==0,'order start')
            elif step==4:
                need(bool(delta & 2)==(label!=wanted),'order code')
                if not delta&1:need(flags==127 and label in (1,2),'visibility')
                if after:
                    need(not delta&7 and row[6:8]==after[4:6],'order contradiction')
            else:need(flags==label==delta==0,'unexpected panel')
            if step==5:
                if previous[2]==2:need(ax!=wanted,'label predicate already accepted')
                if previous[2]==4:need(previous[8]&7,'valid guard reported failure')
            need((1<=typed<=5) if step==7 else typed==0,'typed control')
            if step>=6:
                need(counter in (0,999) or (100<=counter<=922 and counter%100 in (11,12,21,22)),'toggle count')
                if step==7:need(previous[10]==counter,'toggle change')
            else:need(counter==0,'early toggle evidence')
            previous=row

def order17_view(d):
    out={}
    for shape in (1,2):
        rows=[row[2:] for row in d['order17'] if row[1]==shape]
        if not rows:continue
        phases={row[0]:row for row in rows}
        risk='tap-return-unseen'
        if 1 in phases:risk='first-label-unseen'
        if 2 in phases:risk='label-stability-unseen'
        if 3 in phases:risk='panel-unseen'
        if 4 in phases:risk='panel-guard-failure' if phases[4][6]&7 else 'panel-accepted-pending-original-marker'
        if 5 in phases:
            if 3 not in phases:risk='label-observation-failed'
            elif 4 not in phases:risk='panel-observation-failed'
        if any(r[1:3]==[shape,2] for r in d['controls']):risk='original-switch-confirmed'
        out[str(shape)]=dict(step=risk,values=rows)
    return out

def verify_trace(d):
    n=d['lines']
    need(integer(n,0,LIMIT) and ((n>0)==bool(d['log'])),'log')
    events=d['events'];marks=d['markers'];windows=d['windows']
    for rows,width,limit in ((events,2,2),(marks,2,16),(windows,12,2)):
        need(type(rows)is list and len(rows)<=limit and all(type(r)is list and len(r)==width and
             integer(r[0],1,n) and integer(r[1],0,1402) for r in rows) and rows==sorted(rows),'stream')
    need([r[1] for r in events] in ([],[0],[0,1],[0,2]),'test lifecycle')
    need(all(k<16 or k in (17,18) for i,k in marks) and all(r[1] in _E13_NAMES for r in windows),'observations')
    seen=sorted(marks+[w[:2] for w in windows])
    need(len({i for i,k in seen})==len(seen),'order')
    controls_ok(d)
    order17_check(d)
    if seen:
        need(events and events[0][0]<seen[0][0] and
             (len(events)==1 or events[1][0]>seen[-1][0]),'scope')
    need(d['watch'] is bool(marks),'start')
    if d['counts']:
        need(pack([d['counts'],d['cases'],d['code']]) in (b'[[1,0,0,1],[[1,1]],0]',b'[[0,1,0,1],[[1,2]],65]')
             and len(events)==2 and events[-1][1]==d['cases'][0][1],'native result')
    if d['cases']==[[1,1]]:need(len(seen)==len(CUTS),'missing end')
    c=d['captures']
    need(d['watch']==(c is not None),'collection')
    if c is None:return
    need(validate(c) is True,'picture validation')
    present={str(w[1]) for w in windows}
    need(present=={k for k,v in c['seen'].items() if v!=9},'slots')
    for i,code,status,size,h,*dims in windows:
        key=str(code);s=c['seen'][key]
        need(integer(status,0,18) and (status<9 or status>14) and integer(size,0,_E13_LIMIT) and
             all(integer(k,0,9999) for k in dims),'observation type')
        if status:
            need(s==status and size==0 and h=='-' and dims[:2]==[0,0] and not any(c['diag'][key]),'rejected window')
        else:
            need(1024<size<=_E13_LIMIT and re.fullmatch('[0-9a-f]{64}',h) and
                 dims==c['diag'][key][:7] and s in (0,11,12,13,14,19,20,21,22),'raw bytes')
            if s==0:
                f=c['files'][_E13_NAMES[code]]
                need(f['rawBytes']==size and f['rawSHA256']==h,'raw binding')

def complete(d):
    return (not d['invalid'] and not d['reason'] and d['clean'] and d['watch'] and len(d['timeline'])==10
            and d['counts']==[1,0,0,1] and d['code']==0 and d['captures'] is not None
            and len(d['captures']['files'])==2)

def accept(d,bound):
    need(type(d)is dict and set(d)==set(blank(bound)) and pack({k:d[k]for k in bound})==pack(bound),'source')
    need(integer(d['state'],1,2) and integer(d['reason'],0,4) and all(type(d[k]) is bool
         for k in ('clean','invalid','watch')) and d['invalid']==(d['reason']==4),'flags')
    t=d['timeline']
    need(type(t)is list and 1<=len(t)<=10 and all(type(row)is list and len(row)==2 and type(row[0])is int
         and i==row[0] and integer(row[1],0,4500000) for i,row in enumerate(t)) and
         all(x[1]<=y[1] for x,y in zip(t,t[1:])),'timeline')
    r=d['ready']
    need(type(r)is list and len(r)==5 and integer(r[0],0,4) and integer(r[1],-255,255) and integer(r[2],0,4500000)
         and integer(r[3],0,4) and integer(r[4],0,4500000),'boot')
    for k in ('code','buildCode'):need(integer(d[k],-255,255),'exit')
    for k in ('plan','product','log'):need(d[k]=='' or re.fullmatch('[0-9a-f]{64}',d[k]),'digest')
    for k in ('xcode','sdk'):need(d[k]=='' or re.fullmatch(r'26(?:\.[0-9]+){0,2}',d[k]),'SDK')
    need((d['model']=='' or d['model'] in MODELS['iPhone']) and (d['runtime']=='' or
         re.fullmatch(r'com\.apple\.CoreSimulator\.SimRuntime\.iOS-26(?:-\d+)+',d['runtime'])),'model')
    if len(t)>=7:
        need(all(d[k] for k in ('plan','product','model','runtime','xcode','sdk')) and d['buildCode']==0
             and r[0]==r[3]==1 and r[1]==0,'prebuilt')
    need((d['reason'] or (len(t)==10 and d['clean'] and d['counts'])) and (not d['counts'] or len(t)==10)
         and (not d['log'] or len(t)>=8),'completeness')
    need(type(d['counts'])is list and type(d['cases'])is list and bool(d['counts'])==bool(d['cases']),'counts')
    verify_trace(d)
    need(d['state']==(1 if complete(d)else 2),'outcome')


# This job executes one isolated forward-only guided tour. No legacy QA credit.
from concurrent.futures import ThreadPoolExecutor
TEST='IndependentPortraitRoutes/'+METHODS[0]
CUTS=(0,1,2,3,1401,4,5,6,7,8,9,10,11,1402,12,13,14,15)
LIMIT=64*1024*1024
def identity(commit,run,cfg,driver):
    return dict(schema=1,branch=BRANCH,version=VERSION,number=22,engine=ENGINE,neutral=NEUTRAL,
                inputs=INPUTS,origin='github',workflow=FLOW,selected=SELECTION,commit=commit,run=run,
                attempt=1,config=cfg,driver=driver,admitted=0,diagnosticOnly=True,recipe=RECIPE)
def blank(bound):
    return dict(bound,state=0,xcode='',sdk='',plan='',product='',timeline=[],buildCode=-1,code=-1,reason=0,
                model='',runtime='',clean=False,watch=False,events=[],markers=[],windows=[],controls=[],order17=[],captures=None,
                cases=[],counts=[],lines=0,log='',invalid=False,ready=[0,0,0,0,0])
def booklet(doc):
    return dict(build=str(doc['run']),commit=doc['commit'],workflow=doc['config'],plan=doc['recipe'],early=doc['captures'])
def lines(doc,raw):
    need(type(raw)is bytes and 0<len(raw)<LIMIT,'test output')
    doc['log']=digest(raw)
    for i,line in enumerate(raw.decode('utf-8','strict').splitlines(),1):
        doc['lines']=i
        s=line.strip()
        if s.startswith('Test Case '):
            p=r"Test Case '-\[FairiesUITests\.IndependentPortraitRoutes testNeutralWindows\]' (started|passed|failed)(?: \([0-9.]+ seconds?\))?\."
            m=re.fullmatch(p,s)
            if not m or len(doc['events'])>=2:doc['invalid']=True;continue
            doc['events'].append([i,('started','passed','failed').index(m[1])])
        elif 'P17ORDER ' in s:
            order17_line(doc,i,s)
        elif 'SHOT14 ' in s:
            m=re.fullmatch(r'SHOT14 ([0-9]|1[0-57-8])',s)
            if not m or len(doc['markers'])>=16:doc['invalid']=True;continue
            doc['markers'].append([i,int(m[1])])
        elif 'P14CTRL ' in s:
            m=re.fullmatch(r'P14CTRL((?: -?[0-9]{1,7}){25})',s)
            if not m or len(doc['controls'])>=8:doc['invalid']=True;continue
            doc['controls'].append([i,*map(int,m[1].split())])
        elif 'E14WIN ' in s:
            m=re.fullmatch(r'E14WIN (1401|1402) ([0-8]|1[5-8]) ([0-9]{1,7}) (-|[a-f0-9]{64})((?: [0-9]{1,4}){7})',s)
            if not m or len(doc['windows'])>=2:doc['invalid']=True;continue
            doc['windows'].append([i,int(m[1]),int(m[2]),int(m[3]),m[4],*map(int,m[5].split())])
def run_ui(args,project,device,doc):
    # Begin only after title foreground, unique app window, stable start and SHOT14 0.
    payload=bytearray()
    watch=[None]
    bundle=Path(args[args.index('-resultBundlePath')+1])
    def drain(pipe):
        for b in iter(pipe.readline,b''):
            if len(payload)+len(b)>LIMIT:raise ValueError('large native log')
            payload.extend(b)
            if not doc['watch'] and b.strip() in (b'SHOT14 0',b'SHOT14 8'):
                doc['watch']=True
                watch[0]=early_watch(sim,device)
    try:
        with subprocess.Popen(args,cwd=project,stdin=subprocess.DEVNULL,stdout=subprocess.PIPE,
                              stderr=subprocess.STDOUT,start_new_session=True) as proc:
            with ThreadPoolExecutor(max_workers=1) as pool:
                future=pool.submit(drain,proc.stdout)
                try:doc['code']=proc.wait(timeout=budget(980,190))
                except BaseException:
                    with contextlib.suppress(ProcessLookupError):os.killpg(proc.pid,signal.SIGKILL)
                    with contextlib.suppress(Exception):proc.wait(timeout=10)
                    raise
                finally:future.result(timeout=10)
    finally:
        raw=bytes(payload)
        if doc['watch']:
            try:
                early=early_gather(sim,device,scratch,bundle,raw.decode('utf8','replace'),watch[0])
                need(validate(early) is True,'capture identity')
                doc['captures']=early
            except Exception:doc['invalid']=True
        if raw:lines(doc,raw)
    return bundle

def copy_proof(doc):
    # Only validated public window bytes cross from the disposable build to upload.
    capture=doc['captures']
    if capture is None:return
    safe={}
    for name in capture['files']:
        src=scratch/'early-views'/name
        need(name in _E13_NAMES.values() and src.is_file() and not src.is_symlink() and
             src.resolve(strict=True)==src and src.stat().st_nlink==1 and 1024<src.stat().st_size<=_E13_MAX,'capture path')
        b=src.read_bytes()
        need(validate(capture,name,b) is True,'capture pixels')
        safe[name]=b
    for name,b in safe.items():
        dest=OUTPUT.parent/name
        with dest.open('xb') as file:need(file.write(b)==len(b),'publication')
        need(dest.resolve(strict=True)==dest and dest.read_bytes()==b,'output')
def boot(row,device):
    t=time.monotonic()
    try:
        sim('bootstatus',device,'-b',timeout=900)
        row[0]=1
    except subprocess.TimeoutExpired:row[0]=2
    except subprocess.CalledProcessError as e:row[0]=3;row[1]=int(e.returncode)
    except Exception:row[0]=4
    finally:row[2]=int((time.monotonic()-t)*1000)
    return row[0]==1
def compile_target(device,project,doc):
    args=invocation(device,scratch)
    args[1]='build-for-testing'
    args[args.index('-destination-timeout')+1]='420'
    args.extend(['COMPILER_INDEX_STORE_ENABLE=NO','ARCHS=arm64','ONLY_ACTIVE_ARCH=YES'])
    args[args.index('-resultBundlePath')+1]=str(scratch/'Build.xcresult')
    need(not any(x.startswith('-only-testing:') for x in args),'compile')
    result=subprocess.run(args,cwd=project,stdin=subprocess.DEVNULL,stdout=subprocess.DEVNULL,
                          stderr=subprocess.DEVNULL,timeout=budget(1500,1720))
    doc['buildCode']=result.returncode
    need(result.returncode==0,'compile')
    plan=_test_plan(scratch)
    doc['plan']=plan[1]
    doc['product']=product(scratch/'DerivedData')
    return plan
def run_target(doc,project):
    need(platform.system()=='Darwin' and platform.machine()=='arm64','host')
    phase(doc,1)
    os.environ['DEVELOPER_DIR']=developer()
    xcode=read('xcodebuild','-version').splitlines()[0]
    sdk=read('xcrun','--sdk','iphonesimulator','--show-sdk-version')
    need(re.fullmatch(r'Xcode 26(?:\.\d+){0,2}',xcode) and re.fullmatch(r'26(?:\.\d+){0,2}',sdk),'SDK')
    doc.update(xcode=xcode[6:],sdk=sdk)
    phase(doc,2)
    require_metal(component)
    phase(doc,3)
    before=available_devices(sim)
    model,kind,runtime=select_hardware(before,'iPhone')
    doc.update(model=model,runtime=runtime)
    tag='AppWindows-'+str(uuid.uuid4())
    device=str(uuid.UUID(sim('create',tag,kind,runtime))).upper()
    need(not any(r['udid'].upper()==device for v in before['devices'].values()for r in v),'preexisting simulator')
    check_created(sim,device,tag,kind,runtime)
    try:
        phase(doc,4)
        plan=compile_target(device,project,doc)
        phase(doc,5)
        need(budget(900,600)==900,'cold start reserve')
        need(boot(doc['ready'],device),'device boot')
        t=time.monotonic()
        try:
            check_created(sim,device,tag,kind,runtime,booted=True)
            doc['ready'][3]=1
        except subprocess.TimeoutExpired:doc['ready'][3]=2;raise
        except Exception:doc['ready'][3]=4;raise
        finally:doc['ready'][4]=int((time.monotonic()-t)*1000)
        phase(doc,6)
        need(_test_plan(scratch)==plan and product(scratch/'DerivedData')==doc['product'],'prebuilt')
        cmd=['xcodebuild','test-without-building','-xctestrun',str(plan[0]),'-destination',
             'platform=iOS Simulator,id='+device,'-destination-timeout','420','-parallel-testing-enabled','NO',
             '-only-testing:'+TARGET+'/'+TEST,'-resultBundlePath',str(scratch/'Tour.xcresult')]
        phase(doc,7)
        bundle=run_ui(cmd,project,device,doc)
        phase(doc,8)
        def result(k):return json.loads(read('xcrun','xcresulttool','get','test-results',k,'--path',str(bundle)))
        counts,cases=native_result(dict(code=doc['code'],ordinals=[1]),result('summary'),result('tests'),device,runtime)
        need(_test_plan(scratch)==plan and product(scratch/'DerivedData')==doc['product'],'changed plan')
        doc.update(counts=counts,cases=cases)
        phase(doc,9)
    finally:
        try:
            check_created(sim,device,tag,kind,runtime)
            with contextlib.suppress(subprocess.CalledProcessError):sim('shutdown',device,timeout=60)
            check_created(sim,device,tag,kind,runtime)
            sim('delete',device,timeout=60)
            doc['clean']=True
        except Exception:doc['reason']=3
def main():
    global OUTPUT,start,end,scratch
    start=time.monotonic();end=start+GLOBAL_BUDGET
    e=os.environ;guard(e)
    ready=Path(e['RUNNER_TEMP']).resolve(strict=True)/'validated-windows'
    need(not ready.exists() and not ready.is_symlink(),'new directory')
    ready.mkdir()
    OUTPUT=ready/'shots-arm.json'
    proj,cfg,driver=inventory(ROOT)
    bound=identity(e['GITHUB_SHA'],int(e['GITHUB_RUN_ID']),cfg,driver)
    doc=blank(bound)
    phase(doc,0)
    with tempfile.TemporaryDirectory(prefix='neutral-windows-') as tmp:
        scratch=Path(tmp).resolve()
        try:
            need(read('/usr/bin/git','-C',str(ROOT),'rev-parse','HEAD')==bound['commit'],'wrong checkout')
            project=scratch/'Project'
            for k,v in proj.items():
                p=project/k
                need(p.resolve()==p and p.is_relative_to(project),'project path')
                p.parent.mkdir(parents=True,exist_ok=True)
                with p.open('xb')as f:f.write(v)
            run_target(doc,project)
        except subprocess.TimeoutExpired:doc['reason']=doc['reason'] or 1
        except Exception:doc['reason']=doc['reason'] or 2
        try:
            need(inventory(ROOT)==(proj,cfg,driver),'changed checkout')
            verify_trace(doc)
            doc['state']=1 if complete(doc)else 2
            accept(doc,bound)
            copy_proof(doc)
        except Exception:
            doc.update(captures=None,state=2,reason=4,invalid=True,counts=[],cases=[],watch=False,events=[],markers=[],windows=[],controls=[],order17=[])
    if doc['captures'] is not None:
        print('P17XCT1 '+pack(booklet(doc)).decode('ascii'),flush=True)
    report(doc,True)
    return 0 if doc['state']==1 else 1
if __name__=='__main__':
    try:rc=main()
    except Exception:
        print('SHOTSTEP 99 0',flush=True)
        rc=2
    raise SystemExit(rc)
