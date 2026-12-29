from collections import Counter
import argparse,hashlib,json,os,platform,re,subprocess,sys,time,uuid
from pathlib import Path
from tempfile import TemporaryDirectory
ROOT=Path(__file__).resolve().parent
TARGET='FairiesUITests'
MODELS={"iPhone": ("iPhone 17 Pro",),
        "iPad": ("iPad Pro 11-inch (M5)","iPad Pro 11-inch (M4)",
                 "iPad Pro 13-inch (M5)","iPad Pro 13-inch (M4)")}

def need(value,message):
    if not value:
        raise ValueError(message)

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

def photos_setup(device,tag,device_type,runtime,scratch,sim):
    import plistlib
    need(tag.startswith("PhotoProbe-") and str(uuid.UUID(tag[11:]))==tag[11:] and
         runtime.startswith("com.apple.CoreSimulator.SimRuntime.iOS-26-"),
         "dedicated new iOS simulator required")
    args=invocation(device,scratch)
    need(args[:2]==["xcodebuild","test"] and "-sdk" in args and
         args[args.index("-sdk")+1]=="iphonesimulator","simulator SDK expected")
    args[1]="build-for-testing"
    args.extend(["-showBuildTimingSummary","COMPILER_INDEX_STORE_ENABLE=NO"])
    args=[argument for argument in args if not argument.startswith("-only-testing:")]
    args[args.index("-resultBundlePath")+1]=str(scratch/"Photo-build.xcresult")
    output=photo_command(subprocess.run,args,cwd=ROOT,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,
                          text=True,errors="replace",timeout=2400 if device_type.startswith(
                              "com.apple.CoreSimulator.SimDeviceType.iPad-") else 1500)
    if output.returncode:
        raise subprocess.CalledProcessError(output.returncode,"photo-stage-8")
    app=scratch/"DerivedData/Build/Products/Debug-iphonesimulator/Fairies.app"
    need(app.is_dir() and app.resolve().is_relative_to(scratch.resolve()) and
         (app/"Info.plist").resolve().parent==app.resolve(),"invalid simulator product")
    info=plistlib.loads((app/"Info.plist").read_bytes())
    bundle="local.fairies.reader"
    need(info["CFBundleIdentifier"]==bundle and info.get("CFBundleSupportedPlatforms")==["iPhoneSimulator"]
         and info.get("NSPhotoLibraryAddUsageDescription") and "NSPhotoLibraryUsageDescription" not in info,
         "only a local simulator application with add-only access is permitted")
    check_created(sim,device,tag,device_type,runtime,booted=True)
    sim("install",device,str(app),timeout=240)
    check_created(sim,device,tag,device_type,runtime,booted=True)
    sim("privacy",device,"grant","photos-add",bundle)
    check_created(sim,device,tag,device_type,runtime,booted=True)

def photo_command(call,args,*,timeout,attempt=1,**options):
    need(attempt==1 and args[0]=='xcodebuild','no retries or outside commands')
    return call(args,timeout=timeout,**options)


TESTS=['testAlbums137First', 'testAlbums137Second', 'testAlbums137Gale', 'testAlbums137Third', 'testAlbums137Single', 'testAlbums137Empty']
ORDER={'1': [[914, 0, 0, 1, 1], [914, 0, 0, 1, 2], [914, 0, 0, 10, 3], [965, 0, 0, 6, 1], [965, 0, 0, 6, 2], [965, 0, 0, 15, 3], [966, 0, 0, 7, 1], [966, 0, 0, 7, 2], [966, 0, 0, 16, 3], [965, 0, 0, 8, 1], [965, 0, 0, 8, 2], [965, 0, 0, 17, 3], [965, 0, 0, 8, 1], [965, 0, 0, 8, 2], [965, 0, 0, 17, 3], [956, 0, 0, 4, 1], [956, 0, 0, 4, 2], [956, 0, 0, 13, 3], [965, 0, 0, 8, 1], [965, 0, 0, 8, 2], [965, 0, 0, 17, 3], [955, 0, 0, 3, 1], [955, 0, 0, 3, 2], [955, 0, 0, 12, 3], [957, 0, 0, 5, 1], [957, 0, 0, 5, 2], [957, 0, 0, 14, 3], [922, 0, 0, 1, 1], [922, 0, 0, 1, 2], [922, 0, 0, 10, 3], [957, 0, 0, 5, 1], [957, 0, 0, 5, 2], [957, 0, 0, 14, 3], [927, 0, 0, 1, 1], [927, 0, 0, 1, 2], [927, 0, 0, 10, 3], [957, 0, 0, 5, 1], [957, 0, 0, 5, 2], [957, 0, 0, 14, 3], [918, 0, 0, 1, 1], [918, 0, 0, 1, 2], [918, 0, 0, 10, 3], [957, 0, 0, 5, 1], [957, 0, 0, 5, 2], [957, 0, 0, 14, 3], [920, 0, 0, 1, 1], [920, 0, 0, 1, 2], [920, 0, 0, 10, 3], [957, 0, 0, 5, 1], [957, 0, 0, 5, 2], [957, 0, 0, 14, 3], [948, 0, 0, 1, 1], [948, 0, 0, 1, 2], [948, 0, 0, 10, 3], [957, 0, 0, 5, 1], [957, 0, 0, 5, 2], [957, 0, 0, 14, 3], [950, 0, 0, 1, 1], [950, 0, 0, 1, 2], [950, 0, 0, 10, 3], [957, 0, 0, 5, 1], [957, 0, 0, 5, 2], [957, 0, 0, 14, 3], [952, 0, 0, 1, 1], [952, 0, 0, 1, 2], [952, 0, 0, 10, 3], [957, 0, 0, 5, 1], [957, 0, 0, 5, 2], [957, 0, 0, 14, 3], [913, 0, 0, 2, 1], [913, 0, 0, 2, 2], [913, 0, 0, 11, 3], [0, 0, 0, 0, 9], [914, 1, 0, 1, 1], [914, 1, 0, 1, 2], [914, 1, 0, 10, 3], [965, 1, 0, 6, 1], [965, 1, 0, 6, 2], [965, 1, 0, 15, 3], [966, 1, 0, 7, 1], [966, 1, 0, 7, 2], [966, 1, 0, 16, 3], [965, 1, 0, 8, 1], [965, 1, 0, 8, 2], [965, 1, 0, 17, 3], [965, 1, 0, 8, 1], [965, 1, 0, 8, 2], [965, 1, 0, 17, 3], [956, 1, 0, 4, 1], [956, 1, 0, 4, 2], [956, 1, 0, 13, 3], [965, 1, 0, 8, 1], [965, 1, 0, 8, 2], [965, 1, 0, 17, 3], [955, 1, 0, 3, 1], [955, 1, 0, 3, 2], [955, 1, 0, 12, 3], [957, 1, 0, 5, 1], [957, 1, 0, 5, 2], [957, 1, 0, 14, 3], [922, 1, 0, 1, 1], [922, 1, 0, 1, 2], [922, 1, 0, 10, 3], [957, 1, 0, 5, 1], [957, 1, 0, 5, 2], [957, 1, 0, 14, 3], [927, 1, 0, 1, 1], [927, 1, 0, 1, 2], [927, 1, 0, 10, 3], [957, 1, 0, 5, 1], [957, 1, 0, 5, 2], [957, 1, 0, 14, 3], [918, 1, 0, 1, 1], [918, 1, 0, 1, 2], [918, 1, 0, 10, 3], [957, 1, 0, 5, 1], [957, 1, 0, 5, 2], [957, 1, 0, 14, 3], [920, 1, 0, 1, 1], [920, 1, 0, 1, 2], [920, 1, 0, 10, 3], [957, 1, 0, 5, 1], [957, 1, 0, 5, 2], [957, 1, 0, 14, 3], [948, 1, 0, 1, 1], [948, 1, 0, 1, 2], [948, 1, 0, 10, 3], [957, 1, 0, 5, 1], [957, 1, 0, 5, 2], [957, 1, 0, 14, 3], [950, 1, 0, 1, 1], [950, 1, 0, 1, 2], [950, 1, 0, 10, 3], [957, 1, 0, 5, 1], [957, 1, 0, 5, 2], [957, 1, 0, 14, 3], [952, 1, 0, 1, 1], [952, 1, 0, 1, 2], [952, 1, 0, 10, 3], [957, 1, 0, 5, 1], [957, 1, 0, 5, 2], [957, 1, 0, 14, 3], [913, 1, 0, 2, 1], [913, 1, 0, 2, 2], [913, 1, 0, 11, 3], [0, 1, 0, 0, 9]], '2': [[921, 0, 0, 1, 1], [921, 0, 0, 1, 2], [921, 0, 0, 10, 3], [957, 0, 0, 5, 1], [957, 0, 0, 5, 2], [957, 0, 0, 14, 3], [925, 0, 0, 1, 1], [925, 0, 0, 1, 2], [925, 0, 0, 10, 3], [957, 0, 0, 5, 1], [957, 0, 0, 5, 2], [957, 0, 0, 14, 3], [916, 0, 0, 1, 1], [916, 0, 0, 1, 2], [916, 0, 0, 10, 3], [957, 0, 0, 5, 1], [957, 0, 0, 5, 2], [957, 0, 0, 14, 3], [919, 0, 0, 1, 1], [919, 0, 0, 1, 2], [919, 0, 0, 10, 3], [957, 0, 0, 5, 1], [957, 0, 0, 5, 2], [957, 0, 0, 14, 3], [929, 0, 0, 1, 1], [929, 0, 0, 1, 2], [929, 0, 0, 10, 3], [957, 0, 0, 5, 1], [957, 0, 0, 5, 2], [957, 0, 0, 14, 3], [949, 0, 0, 1, 1], [949, 0, 0, 1, 2], [949, 0, 0, 10, 3], [957, 0, 0, 5, 1], [957, 0, 0, 5, 2], [957, 0, 0, 14, 3], [951, 0, 0, 1, 1], [951, 0, 0, 1, 2], [951, 0, 0, 10, 3], [957, 0, 0, 5, 1], [957, 0, 0, 5, 2], [957, 0, 0, 14, 3], [954, 0, 0, 1, 1], [954, 0, 0, 1, 2], [954, 0, 0, 10, 3], [957, 0, 0, 5, 1], [957, 0, 0, 5, 2], [957, 0, 0, 14, 3], [913, 0, 0, 2, 1], [913, 0, 0, 2, 2], [913, 0, 0, 11, 3], [0, 0, 0, 0, 9], [921, 1, 0, 1, 1], [921, 1, 0, 1, 2], [921, 1, 0, 10, 3], [957, 1, 0, 5, 1], [957, 1, 0, 5, 2], [957, 1, 0, 14, 3], [925, 1, 0, 1, 1], [925, 1, 0, 1, 2], [925, 1, 0, 10, 3], [957, 1, 0, 5, 1], [957, 1, 0, 5, 2], [957, 1, 0, 14, 3], [916, 1, 0, 1, 1], [916, 1, 0, 1, 2], [916, 1, 0, 10, 3], [957, 1, 0, 5, 1], [957, 1, 0, 5, 2], [957, 1, 0, 14, 3], [919, 1, 0, 1, 1], [919, 1, 0, 1, 2], [919, 1, 0, 10, 3], [957, 1, 0, 5, 1], [957, 1, 0, 5, 2], [957, 1, 0, 14, 3], [929, 1, 0, 1, 1], [929, 1, 0, 1, 2], [929, 1, 0, 10, 3], [957, 1, 0, 5, 1], [957, 1, 0, 5, 2], [957, 1, 0, 14, 3], [949, 1, 0, 1, 1], [949, 1, 0, 1, 2], [949, 1, 0, 10, 3], [957, 1, 0, 5, 1], [957, 1, 0, 5, 2], [957, 1, 0, 14, 3], [951, 1, 0, 1, 1], [951, 1, 0, 1, 2], [951, 1, 0, 10, 3], [957, 1, 0, 5, 1], [957, 1, 0, 5, 2], [957, 1, 0, 14, 3], [954, 1, 0, 1, 1], [954, 1, 0, 1, 2], [954, 1, 0, 10, 3], [957, 1, 0, 5, 1], [957, 1, 0, 5, 2], [957, 1, 0, 14, 3], [913, 1, 0, 2, 1], [913, 1, 0, 2, 2], [913, 1, 0, 11, 3], [0, 1, 0, 0, 9]], '3': [[923, 0, 0, 1, 1], [923, 0, 0, 1, 2], [923, 0, 0, 10, 3], [957, 0, 0, 5, 1], [957, 0, 0, 5, 2], [957, 0, 0, 14, 3], [924, 0, 0, 1, 1], [924, 0, 0, 1, 2], [924, 0, 0, 10, 3], [957, 0, 0, 5, 1], [957, 0, 0, 5, 2], [957, 0, 0, 14, 3], [926, 0, 0, 1, 1], [926, 0, 0, 1, 2], [926, 0, 0, 10, 3], [957, 0, 0, 5, 1], [957, 0, 0, 5, 2], [957, 0, 0, 14, 3], [928, 0, 0, 1, 1], [928, 0, 0, 1, 2], [928, 0, 0, 10, 3], [957, 0, 0, 5, 1], [957, 0, 0, 5, 2], [957, 0, 0, 14, 3], [917, 0, 0, 1, 1], [917, 0, 0, 1, 2], [917, 0, 0, 10, 3], [957, 0, 0, 5, 1], [957, 0, 0, 5, 2], [957, 0, 0, 14, 3], [930, 0, 0, 1, 1], [930, 0, 0, 1, 2], [930, 0, 0, 10, 3], [957, 0, 0, 5, 1], [957, 0, 0, 5, 2], [957, 0, 0, 14, 3], [953, 0, 0, 1, 1], [953, 0, 0, 1, 2], [953, 0, 0, 10, 3], [957, 0, 0, 5, 1], [957, 0, 0, 5, 2], [957, 0, 0, 14, 3], [913, 0, 0, 2, 1], [913, 0, 0, 2, 2], [913, 0, 0, 11, 3], [0, 0, 0, 0, 9], [923, 1, 0, 1, 1], [923, 1, 0, 1, 2], [923, 1, 0, 10, 3], [957, 1, 0, 5, 1], [957, 1, 0, 5, 2], [957, 1, 0, 14, 3], [924, 1, 0, 1, 1], [924, 1, 0, 1, 2], [924, 1, 0, 10, 3], [957, 1, 0, 5, 1], [957, 1, 0, 5, 2], [957, 1, 0, 14, 3], [926, 1, 0, 1, 1], [926, 1, 0, 1, 2], [926, 1, 0, 10, 3], [957, 1, 0, 5, 1], [957, 1, 0, 5, 2], [957, 1, 0, 14, 3], [928, 1, 0, 1, 1], [928, 1, 0, 1, 2], [928, 1, 0, 10, 3], [957, 1, 0, 5, 1], [957, 1, 0, 5, 2], [957, 1, 0, 14, 3], [917, 1, 0, 1, 1], [917, 1, 0, 1, 2], [917, 1, 0, 10, 3], [957, 1, 0, 5, 1], [957, 1, 0, 5, 2], [957, 1, 0, 14, 3], [930, 1, 0, 1, 1], [930, 1, 0, 1, 2], [930, 1, 0, 10, 3], [957, 1, 0, 5, 1], [957, 1, 0, 5, 2], [957, 1, 0, 14, 3], [953, 1, 0, 1, 1], [953, 1, 0, 1, 2], [953, 1, 0, 10, 3], [957, 1, 0, 5, 1], [957, 1, 0, 5, 2], [957, 1, 0, 14, 3], [913, 1, 0, 2, 1], [913, 1, 0, 2, 2], [913, 1, 0, 11, 3], [0, 1, 0, 0, 9]], '4': [[915, 0, 0, 1, 1], [915, 0, 0, 1, 2], [915, 0, 0, 10, 3], [957, 0, 0, 5, 1], [957, 0, 0, 5, 2], [957, 0, 0, 14, 3], [931, 0, 0, 1, 1], [931, 0, 0, 1, 2], [931, 0, 0, 10, 3], [957, 0, 0, 5, 1], [957, 0, 0, 5, 2], [957, 0, 0, 14, 3], [932, 0, 0, 1, 1], [932, 0, 0, 1, 2], [932, 0, 0, 10, 3], [957, 0, 0, 5, 1], [957, 0, 0, 5, 2], [957, 0, 0, 14, 3], [933, 0, 0, 1, 1], [933, 0, 0, 1, 2], [933, 0, 0, 10, 3], [957, 0, 0, 5, 1], [957, 0, 0, 5, 2], [957, 0, 0, 14, 3], [934, 0, 0, 1, 1], [934, 0, 0, 1, 2], [934, 0, 0, 10, 3], [957, 0, 0, 5, 1], [957, 0, 0, 5, 2], [957, 0, 0, 14, 3], [935, 0, 0, 1, 1], [935, 0, 0, 1, 2], [935, 0, 0, 10, 3], [957, 0, 0, 5, 1], [957, 0, 0, 5, 2], [957, 0, 0, 14, 3], [936, 0, 0, 1, 1], [936, 0, 0, 1, 2], [936, 0, 0, 10, 3], [957, 0, 0, 5, 1], [957, 0, 0, 5, 2], [957, 0, 0, 14, 3], [937, 0, 0, 1, 1], [937, 0, 0, 1, 2], [937, 0, 0, 10, 3], [957, 0, 0, 5, 1], [957, 0, 0, 5, 2], [957, 0, 0, 14, 3], [938, 0, 0, 1, 1], [938, 0, 0, 1, 2], [938, 0, 0, 10, 3], [957, 0, 0, 5, 1], [957, 0, 0, 5, 2], [957, 0, 0, 14, 3], [939, 0, 0, 1, 1], [939, 0, 0, 1, 2], [939, 0, 0, 10, 3], [957, 0, 0, 5, 1], [957, 0, 0, 5, 2], [957, 0, 0, 14, 3], [940, 0, 0, 1, 1], [940, 0, 0, 1, 2], [940, 0, 0, 10, 3], [957, 0, 0, 5, 1], [957, 0, 0, 5, 2], [957, 0, 0, 14, 3], [941, 0, 0, 1, 1], [941, 0, 0, 1, 2], [941, 0, 0, 10, 3], [957, 0, 0, 5, 1], [957, 0, 0, 5, 2], [957, 0, 0, 14, 3], [942, 0, 0, 1, 1], [942, 0, 0, 1, 2], [942, 0, 0, 10, 3], [957, 0, 0, 5, 1], [957, 0, 0, 5, 2], [957, 0, 0, 14, 3], [943, 0, 0, 1, 1], [943, 0, 0, 1, 2], [943, 0, 0, 10, 3], [957, 0, 0, 5, 1], [957, 0, 0, 5, 2], [957, 0, 0, 14, 3], [944, 0, 0, 1, 1], [944, 0, 0, 1, 2], [944, 0, 0, 10, 3], [957, 0, 0, 5, 1], [957, 0, 0, 5, 2], [957, 0, 0, 14, 3], [945, 0, 0, 1, 1], [945, 0, 0, 1, 2], [945, 0, 0, 10, 3], [957, 0, 0, 5, 1], [957, 0, 0, 5, 2], [957, 0, 0, 14, 3], [946, 0, 0, 1, 1], [946, 0, 0, 1, 2], [946, 0, 0, 10, 3], [957, 0, 0, 5, 1], [957, 0, 0, 5, 2], [957, 0, 0, 14, 3], [947, 0, 0, 1, 1], [947, 0, 0, 1, 2], [947, 0, 0, 10, 3], [957, 0, 0, 5, 1], [957, 0, 0, 5, 2], [957, 0, 0, 14, 3], [913, 0, 0, 2, 1], [913, 0, 0, 2, 2], [913, 0, 0, 11, 3], [0, 0, 0, 0, 9], [915, 1, 0, 1, 1], [915, 1, 0, 1, 2], [915, 1, 0, 10, 3], [957, 1, 0, 5, 1], [957, 1, 0, 5, 2], [957, 1, 0, 14, 3], [931, 1, 0, 1, 1], [931, 1, 0, 1, 2], [931, 1, 0, 10, 3], [957, 1, 0, 5, 1], [957, 1, 0, 5, 2], [957, 1, 0, 14, 3], [932, 1, 0, 1, 1], [932, 1, 0, 1, 2], [932, 1, 0, 10, 3], [957, 1, 0, 5, 1], [957, 1, 0, 5, 2], [957, 1, 0, 14, 3], [933, 1, 0, 1, 1], [933, 1, 0, 1, 2], [933, 1, 0, 10, 3], [957, 1, 0, 5, 1], [957, 1, 0, 5, 2], [957, 1, 0, 14, 3], [934, 1, 0, 1, 1], [934, 1, 0, 1, 2], [934, 1, 0, 10, 3], [957, 1, 0, 5, 1], [957, 1, 0, 5, 2], [957, 1, 0, 14, 3], [935, 1, 0, 1, 1], [935, 1, 0, 1, 2], [935, 1, 0, 10, 3], [957, 1, 0, 5, 1], [957, 1, 0, 5, 2], [957, 1, 0, 14, 3], [936, 1, 0, 1, 1], [936, 1, 0, 1, 2], [936, 1, 0, 10, 3], [957, 1, 0, 5, 1], [957, 1, 0, 5, 2], [957, 1, 0, 14, 3], [937, 1, 0, 1, 1], [937, 1, 0, 1, 2], [937, 1, 0, 10, 3], [957, 1, 0, 5, 1], [957, 1, 0, 5, 2], [957, 1, 0, 14, 3], [938, 1, 0, 1, 1], [938, 1, 0, 1, 2], [938, 1, 0, 10, 3], [957, 1, 0, 5, 1], [957, 1, 0, 5, 2], [957, 1, 0, 14, 3], [939, 1, 0, 1, 1], [939, 1, 0, 1, 2], [939, 1, 0, 10, 3], [957, 1, 0, 5, 1], [957, 1, 0, 5, 2], [957, 1, 0, 14, 3], [940, 1, 0, 1, 1], [940, 1, 0, 1, 2], [940, 1, 0, 10, 3], [957, 1, 0, 5, 1], [957, 1, 0, 5, 2], [957, 1, 0, 14, 3], [941, 1, 0, 1, 1], [941, 1, 0, 1, 2], [941, 1, 0, 10, 3], [957, 1, 0, 5, 1], [957, 1, 0, 5, 2], [957, 1, 0, 14, 3], [942, 1, 0, 1, 1], [942, 1, 0, 1, 2], [942, 1, 0, 10, 3], [957, 1, 0, 5, 1], [957, 1, 0, 5, 2], [957, 1, 0, 14, 3], [943, 1, 0, 1, 1], [943, 1, 0, 1, 2], [943, 1, 0, 10, 3], [957, 1, 0, 5, 1], [957, 1, 0, 5, 2], [957, 1, 0, 14, 3], [944, 1, 0, 1, 1], [944, 1, 0, 1, 2], [944, 1, 0, 10, 3], [957, 1, 0, 5, 1], [957, 1, 0, 5, 2], [957, 1, 0, 14, 3], [945, 1, 0, 1, 1], [945, 1, 0, 1, 2], [945, 1, 0, 10, 3], [957, 1, 0, 5, 1], [957, 1, 0, 5, 2], [957, 1, 0, 14, 3], [946, 1, 0, 1, 1], [946, 1, 0, 1, 2], [946, 1, 0, 10, 3], [957, 1, 0, 5, 1], [957, 1, 0, 5, 2], [957, 1, 0, 14, 3], [947, 1, 0, 1, 1], [947, 1, 0, 1, 2], [947, 1, 0, 10, 3], [957, 1, 0, 5, 1], [957, 1, 0, 5, 2], [957, 1, 0, 14, 3], [913, 1, 0, 2, 1], [913, 1, 0, 2, 2], [913, 1, 0, 11, 3], [0, 1, 0, 0, 9]], '5': [[914, 0, 0, 1, 1], [914, 0, 0, 1, 2], [914, 0, 0, 10, 3], [957, 0, 0, 5, 1], [957, 0, 0, 5, 2], [957, 0, 0, 14, 3], [913, 0, 0, 2, 1], [913, 0, 0, 2, 2], [913, 0, 0, 11, 3], [0, 0, 0, 0, 9], [914, 1, 0, 1, 1], [914, 1, 0, 1, 2], [914, 1, 0, 10, 3], [957, 1, 0, 5, 1], [957, 1, 0, 5, 2], [957, 1, 0, 14, 3], [913, 1, 0, 2, 1], [913, 1, 0, 2, 2], [913, 1, 0, 11, 3], [0, 1, 0, 0, 9]], '6': [[913, 0, 0, 9, 1], [913, 0, 0, 9, 2], [913, 0, 0, 18, 3], [0, 0, 0, 0, 9], [913, 1, 0, 9, 1], [913, 1, 0, 9, 2], [913, 1, 0, 18, 3], [0, 1, 0, 0, 9]]}
PLAN_SHA='2d0714b749720985e8f61dd6fab61b87cf6a1e331e3574cdd863321402a41a40'
EXPECTED={'Assets.xcassets/AppIcon.appiconset/Contents.json': 'd93f046527ef836abb9875ec1ef3465b1230a7e414c00e54e07ed03b2d085159', 'Assets.xcassets/AppIcon.appiconset/Icon.png': '9087966712ca2febc19ed98adc3d20848e9d95d0f40b88497fdace4a08f8fc92', 'Assets.xcassets/Contents.json': 'a3393322cd7b4c1e0aa93bebe09abaa91ad891290d1225b0b5d10b5c6f216025', 'Content/README.txt': '3c40a334e05f222ece551e4c5fe3b49b13e9bd67e5fc00d5d5b3a914b80deaea', 'Fairies.xcodeproj/project.pbxproj': '1bdeacf575d65869cd2f6dfac0902fe29c4524a96169ac4c8c3b9b157b14c0de', 'Fairies.xcodeproj/xcshareddata/xcschemes/Fairies.xcscheme': '327d032bfb0d52c3aac6bebf0a229c077666d6200e034af868f96249dbd64264', 'Fairies.xcodeproj/xcshareddata/xcschemes/FairiesChecks.xcscheme': '5506067408b959486064e8b1abed5b1f63f9e74dd4789653c41d52818993ad5b', 'Info.plist': '98594b46f1259379f17321c6649793f076ab7417b73ec0d9b73d9446c932201a', 'Settings.bundle/Root.plist': 'd23d7e9a3b7b24f76889ff6c24d844382933116d6d9e0817a5293198f170167d', 'Settings.bundle/ja.lproj/Root.strings': 'b0b90035be2e906122ebee98cd3c9b240b7224b42244e31e9a5e660b791296df', 'Settings.bundle/zh-Hans.lproj/Root.strings': '4da26aa623a6e5ac91b2700264d69b1a01e059d2fc14e63b323cb993cef0a53f', 'Sources/AdaptiveFrame.swift': '3e4cf4e580156230936c84f44bebb65c3d029faba7475eb6327f38bcf5a1ea17', 'Sources/AdaptiveLayout.swift': '128cd8566c5e765c74903919f15a2cb2cccc4a45e3785fbf8fe1b326326f7fe4', 'Sources/ArtCollection.swift': '3c37f614ffef03a561858b72363c52212319d767fcce88f6db8e0a979c4fca1e', 'Sources/ArtworkMenu.swift': '4ae23665b8c97cbd4a273d6ca84c4ab89345c74e05de6ae53f0c2dc2929c5bd8', 'Sources/AudioRack.swift': 'e70e8821ac0cb6f16d241de8c53c12cb2bce901e17a2c43c29c88696641d1c71', 'Sources/AutomaticMeter.swift': '81276e9f86a94cb469d7f44670a4919ec9a522d1d9183c8a3e5640bb8fa0f99d', 'Sources/CanvasGPU.metal': 'f846fd3835732995b9713e566fc11e2571ec0191ceeae54ad785c99871a9c38c', 'Sources/ClassicCover.swift': '214358f19e5a0c172767f5222a3dde0007cdeca8254075a043b9bedb474c5315', 'Sources/ClassicFiles.swift': 'e5a903631ce043fbd5ee209720b6b65380650707476b8ad38aed68c1210c2248', 'Sources/ClassicReader.swift': 'c9215d5c9f20597152a279032d12f3420834b29e90db03a07a6665456af1f8b2', 'Sources/ClassicSkin.swift': '91dd50b06e39a1b1b90780d62334387f0ea48557982eb0b785671dd769cfacd5', 'Sources/CloudSaveLedger.swift': '2b43f446b3efd61245dc042f61b1a8836e55f73ffa678af25e4836fcda122eb8', 'Sources/CloudSaves.swift': '0af6334b2db0bf4bd23647c8e9547bc24ea2f19c5afac1f8a8dd28be82f61119', 'Sources/Demo.swift': '2a88dff69e3f21f3ce70f672c38a85ee390c4a344915f86eb7dbcce3811bcace', 'Sources/ExportGrid.swift': '03933d536501a95761343e35d4dc6d6b943977dc961875a2dbad83f2a7e7fc83', 'Sources/FairiesApp.swift': 'e8a8e21368816dd445f7ab3fd7e1b19c6d1353cb57da0083de458c2d1ae2a31c', 'Sources/FilmPlayer.swift': '28e8bb9152e836c2e800b07c0cde091c9d62817e1cd2e000603e621d6b5cc33f', 'Sources/HalfRows.h': '707d712b80f3fcd7539aa5c6ebc5db9717c42d9faabc6316902590579e6311e2', 'Sources/IllustratedPage.swift': '1048e2b46950855ef7b5673542a55ae9be795a1774218f865a13158a87553d55', 'Sources/InterfaceText.swift': '903b111a956cf1eb03f46dc71b14e9aac3d4452ddd64881d292cc76bfff43afd', 'Sources/Library.swift': '4a7c81d88ab03698023a47a9b608a3bf9a32bbc89f8e7ac84757bf4e9be6bb37', 'Sources/LiveVoiceOutput.swift': 'e7eb49b695fe826abfab5a48ab50177d5525d5ab7f6d53dbbd279d96439b7752', 'Sources/MediaPaths.swift': 'facd2245b628c4d4743c00fe822b282639d49e713388a39abd486e68f5d57ab0', 'Sources/MediaStage.swift': '7aa05f745baf9e0623469af6633729780c144672e96a3ad8384809b89fbe766b', 'Sources/MediaVolumeFeedback.swift': '8b8e666fe746c32d4192cd43e9a9bc21b5f89e59d926acb21e9d72b3f721426e', 'Sources/MenuWorkarea.swift': '589bca1f02c4b7b966c05605a7b21a78568875a01f732fd88583575d9fb9c84f', 'Sources/MetalStage.swift': '3a3708fbf281eee9701fb7d1a7d18cdd594e83d4009d588ac27e2ce7a773c880', 'Sources/Narration.swift': '1e8b139c378bc1e5b034fcbd1574df264882584813e06849a31bf4bd5c034bde', 'Sources/OriginalControls.swift': 'c747be8887e2062b2cffee537c6eff5744b3f9b8f180b80306803c9e7d2e9469', 'Sources/OriginalExtras.swift': 'db2f7bf7cba2e86f9bfdedcd10260f32716c2088c10bdbbf1ddf29a05d5fa9f3', 'Sources/OriginalPanels.swift': '1b6d32cfd047b89eb5cb30e76357de99c390c2c2003e24b30318536410acc664', 'Sources/OriginalSettings.swift': '53dd40a684aca600e390c94f4d30e532bc1a806f7e21c1bde9275300314f914b', 'Sources/OutsideControls.swift': '1c36d94d15ace558fab2091d52b7ca86e5b9a8c0758b1eeb133af9d343f885cd', 'Sources/PacGraphic.swift': 'fe691e03e704dad8b674d4b8eedfd413e5ca94798f8cef119e0e501d4c178e0a', 'Sources/PackInstaller.swift': 'ad7cbf6f56393123da4394ae6c13b378bdf5ccd68af5d24e274f7acd45cdb47b', 'Sources/PortraitRoom.swift': '344d7bf8e6c4cf48e707e3937737948214fbceba0451a77c684c6c70682b24ba', 'Sources/Preferences.swift': '31a8496bb25e88128ca3118d8ddbfa4c371c723b91a2a1af5b3ebceef850561a', 'Sources/ProfileDocuments.swift': '709b5986cd3bc246ee9935b7fa6460b8602059453ca0147346d665bf80019c3b', 'Sources/ProfileStore.swift': '43a2633840d5b1ad418405ff93932d151071558b034063a74d0e965fa4e8bb75', 'Sources/ProgressJournal.swift': 'cad7e45b98007647d02c298047fff83b03055db6ebc01584b0ec29750408b1cf', 'Sources/ReaderCore.swift': '62ad77611dbe7e251375d9e34a61a6314aeb9501eacfef8f0e3f3c7642d8595c', 'Sources/ReaderInput.swift': 'f9e44294cf39cee0c30af5d034543b55c31b5f9d4e44f1c3de2c51f785903ecc', 'Sources/Reading.swift': '6c397d31bf5e5d76c070410dac1ce8ac91b8b7b326a6aa81e2ebbbcdaed212d2', 'Sources/RenderBudget.swift': '1b4d01a4532c0f4f0003f2a4330a6a959eed25e7b8faac251eb3df14e4bf37ab', 'Sources/RenderCore.swift': '00732aa115c9ed6555fa7ef1282bcac2620baae5cbfe555ac481ab7831f1d76e', 'Sources/SaveBank.swift': '70e04435880abefa8fe0e58a65b1be075f75785acc128f661f04ca4f7e8b1ccc', 'Sources/SaveTransfer.swift': 'd69c97231056d58db3da4ad6af8e04e74ca90e9fdf944d82798ddf66bf046660', 'Sources/SceneExport.swift': 'e4b3c5c9c359dc94fef695dd0cf6e3add4f400f8c9baba4b357b343cba41c2db', 'Sources/Settings.swift': '698781abc80dd9acfc181af944183a34f6f9ec1a04351ad4bbbaff7ee866a68a', 'Sources/SharedModelStore.swift': 'd0244b5dfcc2d9aae34a1f2c4b12b232ac9683bc79044ff63d4c058def74dc75', 'Sources/Shelf.swift': '77416910a940da8421a54b16319cd1dca15893899a94d7b98628a710cafadc71', 'Sources/ShelfInteraction.swift': 'ae439da68998aabf3256972d51c236154d21e76c5c7b04e81dc09d2063f8ae06', 'Sources/ShelfPaging.swift': 'd3a013dd223315a63de4e7d7768005219b6131c1420c8f5d2c5ec6c2ca2cdedf', 'Sources/SimulatorChecks.swift': 'c50d4e3a518d75a5cad7d788c48fc7a28e8271bbfeb40279c436a2eeacf2eeea', 'Sources/SpeechQueue.swift': 'd7f31e8d4797e225af0f216d36b327b8e5d787c21263ce0ebf70a82b64786d23', 'Sources/SpeechWorkshop.swift': '6b89642482d031f48bf67aeb4f60a4407632ab3feeb5176ca089aefc2d10a73e', 'Sources/Stage.swift': '7eb7578677eab82bb9bd4319de1d8622098fcd82aeb99e99f4627a5267cea192', 'Sources/StorageActions.swift': 'd493ac3039ba8c68323b8e64c05f68f54b0b129b2ceb4fd287caa933ef62d821', 'Sources/StorageRequests.swift': 'c9473f6d1cae030199f1e52a549661d5d91686fb4e19ca2a06d713a76926c78d', 'Sources/StorageShortcuts.swift': '1b4ae3087623ddee959bb81b9b7dba094daee16e10d003d474e7a19cc2993692', 'Sources/Story.swift': 'a10abaef5b94a88072599f410860b2eace52e02117eaf2f19b8fdd25c27f4b92', 'Sources/StoryArt.swift': 'a7f13b36a2c54f8a27b7aa16cfeab542c7e331c10002511179429476abaf9a01', 'Sources/StoryCollection.swift': '1b7f54c9ff55e235ad93f6d033983d61e777416df0685a4e1849943221115cbc', 'Sources/StoryDecoder.swift': 'b55d45b189e484d675cad7467347a841a5fd440cf96bd03ae6914863bad4b5cf', 'Sources/StoryIndex.swift': 'b7dd94bdedfe4e2c950e7290b1c9cadbf15434eb5454af2183d623ee62969475', 'Sources/StoryProgram.swift': '6cc8480bbe96471d704cc0049337357727c25bdae85c41f790e2d06783e162c1', 'Sources/StoryStage.swift': '36ce72d2665fe661951a4a1a2c81619f6787668bdad9ae2c05b82233290f5bb9', 'Sources/StoryTheme.swift': '7a0f1a74af75025965057fa2e2d4be84539478af08c0aab5da77d111d8e77224', 'Sources/SubtitlePages.swift': '70a56263a5b6fa244387d6a3280c38383140d249b632947641e045744be9ffbc', 'Sources/SystemSound.swift': '7e4249a44e4c65ef1d1e1cc40c14a025c2c4310a25bb991893207c45898cff53', 'Sources/VSANETalker.swift': 'e1850fcc2953a8a4909c5222480b1937c39ab56a36a0914e113297a59a453cb2', 'Sources/VSAudio.swift': '14cd887abfc09571e15340115435adbe34c071c10e7bb73bf8cd8e98c5a2c8b1', 'Sources/VSContour.swift': 'f73bb36f5c591b3ad807544fedd7fc0e52dc2757dc567e7d029c6853ff8bd08d', 'Sources/VSCoreMLVocoder.swift': '40bf690451127ab4b523279ca3e5056e952dfdbb938a850925529c53799ca51e', 'Sources/VSHostTables.swift': 'fe7e11ca59c2b0059e675392b7c08a899b493970911b0c481a66188d9348eeee', 'Sources/VSInstaller.swift': 'b32572dac66c23a0400c61b4cca09452db4e89dc6d9d7171c37ee035aafac377', 'Sources/VSKVPrefix.swift': '29a8aab244b07b6e666b3f7f9ff71dae176589380d436d082ffbf9f85b2dfd90', 'Sources/VSModelImport.swift': 'b0c3f7c11e00d71494b4c52d94f64dff9c4a810dfc7a4d35b4c42c84b6b87455', 'Sources/VSNPY.swift': 'dcad058f564dcf6fd79b9d8c2bf9072af007dd2522265ea3057d6e1111a807d8', 'Sources/VSProsody.swift': '37a5f3f4106668f23c4fa6bf46b903714a5eb013488ca22602396730e8b7b18f', 'Sources/VSQwenANEEngine.swift': '2fa1cc5e71c94fa5a18fec50bfe505f80f3e71e37184d0273d220595ec4ec604', 'Sources/VSQwenBreak.swift': 'fa2599bbf972da200d0ef34b82f109dd3e6e68e460d75cfab2eaadb64a0a7507', 'Sources/VSQwenMel.swift': '9c241806cb3803c1537bce628de252793009b7ec9aed941032e4415ec64f6616', 'Sources/VSQwenSilence.swift': 'f13e26aef08e02e76dfd0f79b373dc413f0354e245863b3209bdb7a0172b3816', 'Sources/VSQwenStreamTrim.swift': 'f43c0582961ba8c64908a4e0d296da25a392a737f051560f3e6c5c59c22ca09f', 'Sources/VSQwenVoiceFiles.swift': 'aeb1e52cabc34cec299692d8ddbc810cab2ee5631b7145e96c9e0cbc5ad565ba', 'Sources/VSReference.swift': '6b886f9caba0647da178520f1cdf4b08a984c55e52b7fd643b8c971cf92fa966', 'Sources/VSSampler.swift': 'e79eb85dfd4d82c5536092d5628bb8b0632607f34289ba1b28f90c4d3a6cd97e', 'Sources/VSSpeaker.swift': '0b758b7b3b6f86c6b9c5bd6e567301d6086fd7d70a0a032a70775005c814acfb', 'Sources/VSSynthesis.swift': '80378edc6d7dcad90f0d589f95b848e36b72cee4950c37084a112c6373fa2dc2', 'Sources/VSTokenizer.swift': '5e6107f37ba04b4f61e91898e650e60ba7ad2e0f778733dcd50772129d89f5b9', 'Sources/VSTrial.swift': 'dcb70dd07ca1117a1b419def468d80780614b13dd5fc5b9a3cf41665b749b6a0', 'Sources/VSVocoderHead.swift': 'ef1e3c5737014165be95f1e6d3cef2eb94c69186e703f70ace892dddb5d9eada', 'Sources/VSVoiceCache.swift': '8b015c14a6f7ca79f83cbf35fbad957d1dce1a046a9e0bbca697adf4018ab8aa', 'Sources/VSWeights.swift': '1153eb961ea4bd9b135feeda5a7355e56494dd5947cebc74050c570cb7eecdf6', 'Sources/Visual.swift': '3e01815b95d9aaf06166ab176b8d906d5847eb5b6b00828d4f4b3341b6c90c2e', 'Sources/VolumeMeterBounds.swift': 'a1b938c64e45face2c196c4340130116eb0cdfe077ef7b98e35d53229d4bb563', 'ja.lproj/AppShortcuts.strings': 'bfaa408c61a7bf2bb0232ce9a6e94758990b786f6233c096027fbd24b098de60', 'ja.lproj/InfoPlist.strings': '2943cbd0c1975727fb62a507a7092fb676244b721f7d84ad11407e1fd8b44410', 'ja.lproj/Localizable.strings': '6aca0c295f76565a91a2af014e7211d4b57d76512b8f1e639077fc5ebb1841e6', 'zh-Hans.lproj/AppShortcuts.strings': '2c1fd67c528f57b426e23757d127c822b41104803c38246c34d3a99d1de33a3c', 'zh-Hans.lproj/InfoPlist.strings': 'c94881c2584ce570a39a6059dd4c39a9ddee388b68bf8a45d35a7136f544dbe2', 'zh-Hans.lproj/Localizable.strings': '4c10988f19fb8802e203b50e5a57c3546c16fbe2858b7b87f011e4ddc1b3c19d', 'Tests/FairiesUITests.swift': '80decd33522406c36d2a6e53748740d5db3ecca04d871ac019243ea03efe9ad0', '.github/workflows/albums.yml': 'cbb7f8a39c52fa5eacc231963b9a7a665fb07403c7eeaeec8501951e04af7ed4'}
LOGICAL='409f4aa299fb767be843f0bdca23a7797cbad398c36490159febacbfc6ea997e'
MANIFEST='albums-files.json'
SCRIPT='run_albums.py'
UI='Tests/FairiesUITests.swift'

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

# The only emitted values are platform metadata, digests, method names and integer positions.
# No Xcode output, PNGs, accessibility labels, file paths or user data are copied.
def compact(value):
    return json.dumps(value,ensure_ascii=False,sort_keys=True,separators=(',',':')).encode()
def sha(b):
    return hashlib.sha256(b).hexdigest()
def digest(value):
    return sha(compact(value))
def inventory(root):
    tracked={p.relative_to(root).as_posix():p for p in root.rglob('*')
             if p.relative_to(root).parts[0]!='.git' and p.is_file()}
    need(len(tracked)==118 and all(not p.is_symlink() and p.resolve().is_relative_to(root.resolve())
              for p in tracked.values()),'invalid checkout')
    return {k:sha(p.read_bytes()) for k,p in tracked.items()}
def verify(root):
    hashes=inventory(root)
    stamp=hashes.pop(MANIFEST)
    need(set(hashes)==set(EXPECTED)|{SCRIPT} and all(hashes[k]==v for k,v in EXPECTED.items()),'changed simulator input')
    expected=dict(files=hashes,selected={k:TESTS for k in ('iPhone','iPad')},tests=TESTS,plan=PLAN_SHA,
                  logical=LOGICAL,version='1.3.7')
    need(stamp==sha(compact(expected)+b'\n'),'manifest changed')
    return stamp

def gate(family,env):
    need(family in MODELS and env.get('GITHUB_ACTIONS')=='true' and env.get('GITHUB_EVENT_NAME')=='push'
          and env.get('GITHUB_REF')=='refs/heads/ci/engine-albums-137' and env.get('GITHUB_JOB')=='albums'
          and env.get('GITHUB_RUN_ATTEMPT')=='1' and env.get('ALBUM_FAMILY')==family
          and re.fullmatch('[0-9a-f]{40}',env.get('GITHUB_SHA','')) and len(set(env['GITHUB_SHA']))>1
          and re.fullmatch('[1-9][0-9]{0,17}',env.get('GITHUB_RUN_ID','')),'not an isolated, first-attempt albums run')
    return dict(family=family,attempt=1,run=int(env['GITHUB_RUN_ID']),sha=env['GITHUB_SHA'])

def native_rows(raw):
    # Markers must occur inside their exact XCUI invocation, not merely somewhere in the log.
    lines=raw.splitlines()
    found=[]; live=None; ids=set();seeds=set()
    terminal=re.compile(r"Test Case '-\[(?:FairiesUITests\.)?FairiesUITests (test\w+)\]' (started|passed|failed|skipped)(?: \([0-9.]+ seconds?\))?\.")
    token=re.compile(r'AL137 ([1-9][0-9]{14}) ([1-9][0-9]?) ([0-9]{1,3}) ([01]) ([0-4]) ([0-9]{1,2}) ([0-9])')
    for line_no,line in enumerate(lines,1):
        t=line.strip()
        event=terminal.fullmatch(t)
        if event:
            need(event[1] in TESTS,'unexpected method')
            m=TESTS.index(event[1])+1
            if event[2]=='started':
                need(live is None and m not in ids,'repeated method')
                ids.add(m);live=m;begin=line_no;pos=[];seed=None
            else:
                need(live==m and event[2]=='passed' and seed and len(pos)==len(ORDER[str(m)]),'method failed or incomplete')
                found.append([m,seed,begin,line_no,pos]);live=None
        elif t.startswith('Test Case '):
            raise ValueError('unsupported native boundary')
        elif 'AL137 ' in t or t=='AL137':
            g=token.fullmatch(t)
            need(g and live is not None and int(g[2])==live,'unexpected marker')
            if seed is None:
                seed=g[1]
                need(seed not in seeds,'nonce reused')
                seeds.add(seed)
            steps=ORDER[str(live)]
            need(g[1]==seed and len(pos)<len(steps) and list(map(int,g.groups()[2:]))==steps[len(pos)],'wrong action or state')
            pos.append(line_no)
    need(live is None and len(found)==len(TESTS)==len(seeds),'missing methods')
    return found

def proof(raw,summary,details,context,stamp,device,runtime):
    verify_result(summary,details,device,runtime)
    entries=native_rows(raw)
    head=dict(context,format=1,fixture=stamp,ui=EXPECTED[UI],plan=PLAN_SHA,logical=LOGICAL,
              runtime=runtime,lines=len(raw.splitlines()),n=len(entries),records=digest(entries),
              native=digest([summary,details]),stdout=sha(raw.encode()))
    return ['AL137 PROOF '+compact(head).decode()]+['AL137 METHOD '+compact(x).decode() for x in entries]

def measured(output,args,stamp,device,runtime,context,read):
    bundle=args[args.index('-resultBundlePath')+1]
    def report(kind):
        return json.loads(read('xcrun','xcresulttool','get','test-results',kind,'--path',bundle))
    observed=re.compile(r"Test Case '-\[(?:FairiesUITests\.)?FairiesUITests (test\w+)\]' (started|passed|failed|skipped)(?: \([0-9.]+ seconds?\))?\.")
    for line in output.stdout.splitlines():
        hit=observed.fullmatch(line.strip())
        if hit and hit[1] in TESTS:print('RECHECK method',hit[1],hit[2],flush=True)
    summary=report('summary')
    counts={k:summary.get(k) if type(summary.get(k)) is int else None
            for k in ('passedTests','failedTests','skippedTests','totalTestCount')}
    print('Result',output.returncode,compact(counts).decode(),flush=True)
    need(output.returncode==0,'unsuccessful test process')
    details=report('tests')
    lines=proof(output.stdout,summary,details,context,stamp,device,runtime)
    for line in lines:print(line,flush=True)
    print(json.dumps(dict(family=context['family'],fixtureSHA256=stamp,tests=TESTS),separators=(',',':')),flush=True)

def run(family):
    ctx=gate(family,os.environ)
    need(platform.system()=='Darwin','Apple hardware required')
    stamp=verify(ROOT)
    xcodes=[(tuple(map(int,re.findall(r"\d+",p.name))),p/"Contents/Developer")
            for p in Path("/Applications").glob("Xcode_26*.app")
            if "beta" not in p.name.lower() and (p/"Contents/Developer").is_dir()]
    need(xcodes,"preinstalled stable Xcode 26 unavailable")
    os.environ['DEVELOPER_DIR']=str(max(xcodes)[1])
    def read(*cmd,timeout=120):
        return subprocess.check_output(cmd,cwd=ROOT,text=True,timeout=timeout,stderr=subprocess.PIPE).strip()
    def sim(*args,timeout=120):return read('xcrun','simctl',*args,timeout=timeout)
    compiler=read('xcodebuild','-version')
    need(re.fullmatch(r'Xcode 26(?:\.\d+){1,2}',compiler.splitlines()[0]),'unexpected compiler')
    print('Fixture',stamp,compiler.splitlines()[0],flush=True)
    read('xcrun','--sdk','iphonesimulator','--find','metal')
    before=available_devices(sim)
    title,kind,runtime=select_hardware(before,family)
    tag='PhotoProbe-'+str(uuid.uuid4())
    udid=str(uuid.UUID(sim('create',tag,kind,runtime))).upper()
    need(all(m['udid'].upper()!=udid for group in before['devices'].values() for m in group),'not new')
    check_created(sim,udid,tag,kind,runtime)
    try:
        sim('bootstatus',udid,'-b',timeout=600)
        with TemporaryDirectory(prefix='plate137-') as temp:
            scratch=Path(temp)
            photos_setup(udid,tag,kind,runtime,scratch,sim)
            check_created(sim,udid,tag,kind,runtime,booted=True)
            home=Path(sim('get_app_container',udid,'local.fairies.reader','data')).resolve(strict=True)
            need(udid in {part.upper() for part in home.parts} and home.parent.name=='Application','unexpected container')
            library=home/'Library'
            need(library.is_dir() and not library.is_symlink() and library.resolve().parent==home,'unexpected Library')
            marker=library/'Album137.isolated'
            with marker.open('x',encoding='utf-8') as h:h.write('album137:'+tag+':'+udid)
            args=invocation(udid,scratch)
            args[1]='test-without-building'
            pos=args.index('-only-testing:'+TARGET+'/'+TARGET)
            args[pos:pos+1]=['-only-testing:'+TARGET+'/'+TARGET+'/'+test for test in TESTS]
            check_created(sim,udid,tag,kind,runtime,booted=True)
            output=subprocess.run(args,cwd=ROOT,text=True,errors='replace',stdout=subprocess.PIPE,
                                  stderr=subprocess.STDOUT,timeout=4800)
            measured(output,args,stamp,udid,runtime,ctx,read)
    finally:
        check_created(sim,udid,tag,kind,runtime)
        sim('shutdown',udid)
        check_created(sim,udid,tag,kind,runtime)
        sim('delete',udid)
if __name__=="__main__":
    need(len(sys.argv)==2,'explicit family required')
    run(sys.argv[1])
