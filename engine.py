#!/usr/bin/env python3
"""Offline build of the reviewed 116-file neutral iPhoneOS shell. No media or signing."""
from __future__ import annotations
import argparse
import hashlib
import io
import json
import os
from pathlib import Path, PurePosixPath
import plistlib
import re
import stat
import struct
import subprocess
import sys
import tempfile
import zipfile

FLOW='.github/workflows/arm64.yml'
APP='Payload/Fairies.app/'
SHELL='Fairies-unsigned.ipa'
RUNNERS={'macos-26':'3ff337b839bc79cb97326de385638615bb8f396236b4e98b862b6eef2f851eb6',
         'macos-26-intel':'9b9d3bf530a7e3bcfb9dc0398fe5bae9e525c3fc2373dae2d9deff1d5e780fa9'}
# Frozen project, resource, shader, header and neutral test inputs. Only the reviewed Swift bytes may vary.
LAYOUT='502e7bd0b37d2e284c895e6ff8772732913e642bea3a869ab7c159b53df82f78'
SETTINGS=['RendererResolution', 'RendererMetalFX', 'RendererColorMode', 'RendererHDRDisplay', 'RendererCadence', 'RendererPreload', 'RendererFreshCapture', 'RendererNativeThumbnails', 'RendererReducedFilter', 'RendererFullFilter', 'RendererSoftware', 'MetalHUDForceEnabled', 'RendererFrameCounter', 'SpeechLocalMandarin', 'SpeechPreloadDepth', 'ReaderCloudSavesEnabled', 'ReaderRequestClearCaches', 'ReaderRequestClearModels', 'ReaderRequestClearPackages', 'ReaderRequestExportSaves', 'ReaderKeyboardEnabled', 'ReaderSwapPaceKeys', 'ReaderMouseEnabled', 'ReaderReverseWheel', 'ReaderGamepadEnabled', 'ReaderSwapGamepadButtons']
L10N=['Settings.bundle/ja.lproj/Root.strings', 'Settings.bundle/zh-Hans.lproj/Root.strings', 'ja.lproj/AppShortcuts.strings', 'ja.lproj/InfoPlist.strings', 'ja.lproj/Localizable.strings', 'zh-Hans.lproj/AppShortcuts.strings', 'zh-Hans.lproj/InfoPlist.strings', 'zh-Hans.lproj/Localizable.strings']

def require(ok,why):
    if not ok:raise ValueError(why)

def sha(body):
    return hashlib.sha256(body).hexdigest()

def digest(items):
    return sha(json.dumps(items,sort_keys=True,separators=(',',':')).encode())

def verify_source(src):
    require(src.parent.name=='snapshots' and re.fullmatch('[0-9a-f]{64}',src.name),
            'expected snapshots/<digest>')
    pin=src.parents[1]/'manifests'/(src.name+'.json')
    manifest=json.loads(pin.read_bytes())
    files=manifest['files']
    require(manifest['branch']=='ci/engine-arm64' and manifest['workflow']==FLOW and
            manifest['runner'] in RUNNERS and files[FLOW]==RUNNERS[manifest['runner']],
            'unknown neutral project')
    require(len(files)==116 and digest(files)==manifest['digest']==src.name,'snapshot identity mismatch')
    layout={k:('swift' if k.startswith('Sources/') and k.endswith('.swift') else v)
            for k,v in files.items() if k!=FLOW}
    require(digest(layout)==LAYOUT,'project or resource set changed')
    found=set()
    for path in src.rglob('*'):
        require(not path.is_symlink(),'linked input')
        if path.is_dir():continue
        name=path.relative_to(src).as_posix()
        require(name in files and path.is_file() and 0<path.stat().st_size<=2_000_000 and
                sha(path.read_bytes())==files[name],'unknown or changed input')
        found.add(name)
    require(found==set(files),'missing input')
    return files

# Same application checks as toolchain/receive.py, without its remote transport.
def app_info(body):
    with zipfile.ZipFile(io.BytesIO(body)) as z:
        files=z.infolist()
        require(4<len(files)<1024 and sum(it.file_size for it in files)<512*1024**2,
                "invalid shell size")
        require(len(set(z.namelist()))==len(files),"duplicate shell files")
        for it in files:
            name=it.filename
            require(name in ("Payload/",APP) or name.startswith(APP),"non-application file")
            require(".." not in name and not {"_CodeSignature",".git"}.intersection(PurePosixPath(name).parts)
                    and not (":" in name or "\\" in name or "//" in name)
                    and not stat.S_ISLNK(it.external_attr >> 16) and not (it.flag_bits & 1),
                    "unexpected archive entry "+name)
            if it.is_dir(): continue
            require(not name.startswith(APP+"Content/") or name==APP+"Content/README.txt",
                    "nonempty application data")
            require(not name.lower().endswith((".m4a",".ffpack",".mlmodel",".ffmodel",".mobileprovision",
                    ".p12",".xctest",".mp4",".mov",".dylib.sig",".cer")),"unexpected resource")
        require(z.testzip() is None,"bad shell CRC")
        meta=plistlib.loads(z.read(APP+"Info.plist"))
        require(meta["CFBundleExecutable"]=="Fairies" and meta["CFBundlePackageType"]=="APPL"
                and set(meta["UIDeviceFamily"])=={1,2} and meta.get("DTPlatformName")=="iphoneos",
                "not universal iPhoneOS")
        binary=z.read(APP+"Fairies")
        require(struct.unpack_from("<IIII",binary)[:2]==(0xfeedfacf,0x0100000c)
                and struct.unpack_from("<I",binary,12)==(2,)
                and z.getinfo(APP+"Fairies").external_attr>>16 & 0o111, "not an executable arm64 binary")
        # An Apple Silicon Simulator also uses arm64. Require iPhoneOS in LC_BUILD_VERSION.
        pos=32
        platforms=[]
        for _ in range(struct.unpack_from("<I",binary,16)[0]):
            cmd,size=struct.unpack_from("<II",binary,pos)
            require(size>=8 and pos+size<=len(binary),"invalid executable load commands")
            if cmd==0x32:platforms.append(struct.unpack_from("<I",binary,pos+8)[0])
            pos+=size
        require(platforms==[2],"not an iOS device Mach-O")
        require(z.read(APP+"default.metallib").startswith(b"MTLB"),"Metal library missing")
        for k in ("GCSupportsGameMode","LSSupportsGameMode","CADisableMinimumFrameDurationOnPhone",
                  "NSPhotoLibraryAddUsageDescription"):
            require(meta.get(k), "missing application option "+k)
        modes={"UIInterfaceOrientationLandscapeLeft","UIInterfaceOrientationLandscapeRight"}
        require(set(meta["UISupportedInterfaceOrientations"])==modes and
                set(meta["UISupportedInterfaceOrientations~ipad"])==modes|{
                    "UIInterfaceOrientationPortrait","UIInterfaceOrientationPortraitUpsideDown"} and
                str(meta.get("UIRequiresFullScreenIgnoredStartingWithVersion"))=="26","orientation mismatch")
        settings=plistlib.loads(z.read(APP+"Settings.bundle/Root.plist"))
        options=[entry["Key"] for entry in settings["PreferenceSpecifiers"] if "Key" in entry]
        require(len(set(options))==len(options) and set(options)==set(SETTINGS)
                and settings.get("StringsTable")=="Root","device settings mismatch")
        for name in L10N:
            require(0<z.getinfo(APP+name).file_size<=262144, "incomplete localizations")
        intents=[n for n in z.namelist()if n.startswith(APP+"Metadata.appintents/") and not n.endswith("/")]
        bundle=meta["CFBundleIdentifier"].encode()
        return dict(bytes=len(body),sha256=sha(body),executableSHA256=sha(binary),
                    bundle=meta["CFBundleIdentifier"],sdk=meta.get("DTSDKName"),
                    settings=len(options),metadata=[n[len(APP):]for n in intents],
                    metadataHasBundleLiteral=[n[len(APP):]for n in intents if bundle in z.read(n)])

def invoke(*args,env,quiet=False):
    result=subprocess.run(args,env=env,check=True,text=True,
                          stdout=subprocess.PIPE if quiet else None)
    return result.stdout.strip() if quiet else None

def store(path,body):
    if path.is_file() and not path.is_symlink() and path.read_bytes()==body:return
    with tempfile.NamedTemporaryFile(dir=path.parent,delete=False) as fp:
        fp.write(body)
    os.replace(fp.name,path)

def main():
    parser=argparse.ArgumentParser(allow_abbrev=False,description=__doc__)
    parser.add_argument('--source',type=Path,required=True)
    parser.add_argument('--output',type=Path,required=True)
    parser.add_argument('--xcode',type=Path,help='Optional local Xcode.app. Applies to this process only.')
    args=parser.parse_args()
    if sys.platform!='darwin':parser.error('Run on macOS with a complete Xcode and Metal installation.')
    import fcntl
    src=args.source.resolve(strict=True)
    files=verify_source(src)
    out=args.output.resolve()
    require(src!=out and src not in out.parents and out not in src.parents,'source and output overlap')
    env=os.environ.copy()
    if args.xcode:
        env['DEVELOPER_DIR']=str((args.xcode/'Contents/Developer').resolve(strict=True))
    require('beta' not in env.get('DEVELOPER_DIR','').lower(),'choose a release Xcode')
    tools={'env':env,'quiet':True}
    xcode=invoke('/usr/bin/xcodebuild','-version',**tools)
    version=re.match(r'Xcode (\d+)(\.\d+)*\nBuild version \w+$',xcode)
    require(version and int(version[1])>=26,'requires a release Xcode 26 or newer')
    sdk=invoke('/usr/bin/xcrun','--sdk','iphoneos','--show-sdk-version',**tools)
    require(int(sdk.split('.')[0])>=26,'requires the iPhoneOS 26 SDK or newer')
    invoke('/usr/bin/xcrun','--no-cache','--sdk','iphoneos','metal','--version',env=env)
    # Keep the source path and DerivedData stable across revisions. Xcode can add
    # user data under the project, so it never sees a writable original snapshot.
    cache=src.parents[1]/'macengine-cache'/digest([xcode,sdk,LAYOUT])[:20]
    root=cache/'Project'
    derived=cache/'DerivedData'
    cache.mkdir(parents=True,exist_ok=True)
    with (cache/'build.lock').open('a') as lock:
        fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
        for name,expected in files.items():
            if name==FLOW:continue
            path=root/name
            path.parent.mkdir(parents=True,exist_ok=True)
            require(path.resolve()==path,'linked cache path')
            body=(src/name).read_bytes()
            require(sha(body)==expected,'input changed before build')
            store(path,body)
        invoke('/usr/bin/xcodebuild','-project',str(root/'Fairies.xcodeproj'),'-scheme','Fairies',
               '-configuration','Release','-sdk','iphoneos','-destination','generic/platform=iOS',
               '-derivedDataPath',str(derived),'-disableAutomaticPackageResolution',
               'CODE_SIGNING_ALLOWED=NO','CODE_SIGNING_REQUIRED=NO','CODE_SIGN_IDENTITY=',
               'ARCHS=arm64','ONLY_ACTIVE_ARCH=NO','COMPILER_INDEX_STORE_ENABLE=NO',
               'DEBUG_INFORMATION_FORMAT=dwarf','SWIFT_COMPILATION_MODE=incremental',
               '-jobs','3','build','-quiet',env=env)
        app=derived/'Build/Products/Release-iphoneos/Fairies.app'
        require(app.is_dir() and app.resolve()==app and not (app/'_CodeSignature').exists() and
                not (app/'embedded.mobileprovision').exists(),'missing or signed app')
        invoke('/usr/bin/xcrun','lipo',str(app/'Fairies'),'-verify_arch','arm64',env=env)
        invoke('/usr/bin/xcrun','vtool','-show-build',str(app/'Fairies'),env=env)
        raw=io.BytesIO()
        with zipfile.ZipFile(raw,'w',compression=zipfile.ZIP_DEFLATED) as archive:
            for file in sorted(app.rglob('*')):
                require(not file.is_symlink(),'linked app entry')
                if file.is_file():archive.write(file,APP+file.relative_to(app).as_posix())
        body=raw.getvalue()
        require(len(body)<128*1024**2,'oversized shell')
        info=app_info(body)
        require(info['sdk']=='iphoneos'+sdk,'wrong SDK product')
        require(verify_source(src)==files and all(sha((root/k).read_bytes())==v for k,v in files.items()
                if k!=FLOW),'input changed during build')
        receipt=dict(schema='local.macengine.v1',origin='local-mac',sourceDigest=src.name,
                     inputCount=len(files),xcode=xcode,sdk=sdk,architecture='arm64',signed=False,app=info)
        out.mkdir(parents=True,exist_ok=True)
        store(out/SHELL,body)
        store(out/'receipt.json',(json.dumps(receipt,sort_keys=True,indent=2)+'\n').encode())
        print(SHELL,info['sha256'])

# CircleCI adapter. The reviewed macengine above receives only the 116 inner files.
BRANCH='ci/circle-collection-1311'
PIN='7649de481ea8404a43426066e5ea0376bd0d8c307cfe60079f963dbd7fc3c662'
BUILDER='bd203037bd9f3aef5fa86e46ce13c9dd5cbf926a090538d5e1e85097773f7857'
TEMPLATE='a02151a7fed149cd91cc66ca60129db716a21cb6d1c163d5909cc966fdf6541b'
CONFIG='.circleci/config.yml'
RUNNER='engine.py'
XCODE='Xcode 26.6\nBuild version 17F113'
DEVELOPER='/Applications/Xcode-26.6.app/Contents/Developer'
ARTIFACT=Path('/tmp/device-engine.zip')

def gate(env):
    require(env.get('CIRCLECI')=='true' and env['ENGINE_EVENT']=='api' and
            env['ENGINE_TARGET']=='collection1311' and env['ENGINE_BRANCH']==BRANCH and
            env.get('CIRCLE_BRANCH',BRANCH)==BRANCH and
            not any(env.get(k) for k in ('CIRCLE_TAG','CIRCLE_PULL_REQUEST','CIRCLE_PULL_REQUESTS')),
            'manual collection1311 workflow only')
    commit=env['CIRCLE_SHA1']
    job=env['CIRCLE_BUILD_NUM']
    workflow=env['CIRCLE_WORKFLOW_ID']
    require(env['ENGINE_REVISION']==commit and re.fullmatch('[0-9a-f]{40}',commit) and
            re.fullmatch('[1-9][0-9]{0,19}',job) and
            re.fullmatch('[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}',workflow),'invalid job identity')
    return dict(sourceCommit=commit,buildNumber=job,workflowId=workflow)

def git(*args):
    return subprocess.run(['/usr/bin/git',*args],capture_output=True,check=True,timeout=30).stdout

def checkout(repo,ctx,head,entries):
    require(head==ctx['sourceCommit'] and repo.resolve()==repo,'wrong checkout')
    records=entries.split(b'\0')
    require(len(records)==119 and not records[-1],'expected exactly 118 tracked files')
    raw={}
    for record in records[:-1]:
        meta,encoded=record.split(b'\t',1)
        mode,kind,oid=meta.split()
        name=encoded.decode('ascii')
        require(mode in (b'100644',b'100755') and kind==b'blob' and name not in raw and
                (name in (CONFIG,RUNNER) or name.startswith('neutral/')) and
                re.fullmatch('[A-Za-z0-9_./-]+',name) and not {'','.','..','.git'}.intersection(name.split('/')),
                'unexpected git entry')
        path=repo/name
        require(path.resolve()==path and path.is_file() and 0<path.stat().st_size<=2_000_000,
                'unexpected input type')
        body=path.read_bytes()
        require(hashlib.sha1(b'blob %d\0'%len(body)+body).hexdigest().encode()==oid,
                'checkout bytes do not match revision')
        raw[name]=body
    hashes={k:sha(v) for k,v in raw.items()}
    adapter=hashes[RUNNER].encode()
    require(raw[CONFIG].count(adapter)==1 and sha(raw[CONFIG].replace(adapter,b'@@ENGINE@@'))==TEMPLATE,
            'unrecognized config or runner')
    files={k[8:]:v for k,v in hashes.items() if k.startswith('neutral/')}
    require(len(files)==116 and digest(files)==PIN,'unapproved neutral engine')
    return raw,dict(checkoutDigest=digest(hashes),checkoutCount=118,configurationSHA256=hashes[CONFIG],
                    runnerSHA256=hashes[RUNNER])

def snapshot(raw,work):
    src=work/'snapshots'/PIN
    files={}
    for k,body in raw.items():
        if not k.startswith('neutral/'):continue
        name=k[8:]
        dest=src/name
        dest.parent.mkdir(exist_ok=True,parents=True)
        with dest.open('xb') as stream:stream.write(body)
        files[name]=sha(body)
    # The nested, inactive GitHub workflow belongs to the original macengine input contract.
    manifest=work/'manifests'/(PIN+'.json')
    manifest.parent.mkdir()
    manifest.write_bytes(json.dumps(dict(branch='ci/engine-arm64',workflow=FLOW,
                                         runner='macos-26-intel',files=files,digest=PIN)).encode())
    require(verify_source(src)==files,'snapshot failed verification')
    return src

def claims(ctx,proof):
    return dict(schema='circleci.collection.v1',origin='circleci',sourceDigest=PIN,inputCount=116,
                version='1.3.11',number='16',
                architecture='arm64',signed=False,xcode=XCODE,builderSHA256=BUILDER,
                resourceClass='m4pro.medium',branch=BRANCH,**ctx,**proof)

def publish(built,ctx,proof,target):
    record=json.loads((built/'receipt.json').read_bytes())
    body=(built/SHELL).read_bytes()
    expected=claims(ctx,proof)
    info=app_info(body)
    require(record==dict(origin='local-mac',schema='local.macengine.v1',sourceDigest=PIN,inputCount=116,
                         architecture='arm64',signed=False,xcode=XCODE,app=info,sdk=record['sdk']) and
            record['signed'] is False and info['bundle']=='local.fairies.reader' and
            record['sdk']=='26.5' and info['sdk']=='iphoneos'+record['sdk'],'unverified output')
    with zipfile.ZipFile(io.BytesIO(body)) as shell:
        require(b'reader.collection.last.v1' in shell.read(APP+'Fairies'),'missing collection picker')
    doc=(json.dumps(dict(expected,app=info,sdk=record['sdk']),sort_keys=True,indent=2)+'\n').encode()
    stream=io.BytesIO()
    with zipfile.ZipFile(stream,'w',compression=zipfile.ZIP_STORED) as archive:
        archive.writestr(SHELL,body)
        archive.writestr('receipt.json',doc)
    with target.open('xb') as out:out.write(stream.getvalue())

def circle():
    require(sys.platform=='darwin' and len(sys.argv)==1 and not ARTIFACT.exists(),'unexpected environment')
    ctx=gate(os.environ)
    repo=Path.cwd().resolve()
    def inspect():
        return checkout(repo,ctx,git('rev-parse','HEAD').decode().strip(),
                        git('ls-tree','-rz','--full-tree','HEAD'))
    raw,proof=inspect()
    with tempfile.TemporaryDirectory(prefix='neutral-collection1311-') as folder:
        work=Path(folder).resolve()
        source=snapshot(raw,work)
        os.environ['DEVELOPER_DIR']=DEVELOPER
        require(Path(DEVELOPER).is_dir() and invoke('/usr/bin/xcodebuild','-version',env=os.environ,quiet=True)==XCODE,
                'unexpected Xcode image')
        tools=['/usr/bin/xcrun','--no-cache','--sdk','iphoneos','metal','--version']
        if subprocess.run(tools,capture_output=True,timeout=60).returncode:
            subprocess.run(['/usr/bin/xcodebuild','-downloadComponent','metalToolchain'],check=True,timeout=300)
        target=work/'built'
        sys.argv=['build.py','--source',str(source),'--output',str(target)]
        main()
        require(inspect()[1]==proof,'checkout changed during build')
        publish(target,ctx,proof,ARTIFACT)
        print('Unsigned collection engine 1.3.11 (16), verified 118 inputs:',proof['checkoutDigest'])
        print('device-engine.zip SHA256',sha(ARTIFACT.read_bytes()))

if __name__=='__main__':
    circle()
