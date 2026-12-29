"""Codemagic manual iOS device pair. Only synthetic note probes and numeric receipts."""
import contextlib,hashlib,io,json,os,platform,re,signal,subprocess,sys,tempfile,time
from pathlib import Path
BRANCH='ci/cm-notes-1310'
CANDIDATE='7d19f9f92ce28ed1ebf88ad43e80958fee916375fc10c30f2f463e3ab7f46555'
TREE='fe39e4196c08b967e6ba7ee55f38d0d60622f8a9a4eba6132b7136a39d85a6f2'
DRIVER='2cd7314892126061d78df2b5a6a5b372abb73d0983be73d54e7122ddc423b143'
FIXTURE='5f5f2253d132ba31d5b79676cd1009f8436c8c4ca49e40f9cdb95eae22d8d0c8'
PLAN='a673a706cfd388abfbc118b1a7babcf9e82985d4c5ff6ef4b245d234b252120a'
RUNNER='run_notes.py'
RESULT=Path('/tmp/notes1310.json')
BASE=Path(__file__).resolve().parent
XCODE='Xcode 26.6\nBuild version 17F113'
TESTS=['testNotes1310Boundary','testNotes1310Foot','testNotes1310Guide']
FAMILIES=('iPhone','iPad')

def need(ok):
    if not ok:raise ValueError('neutral check failed')
def sha(b):return hashlib.sha256(b).hexdigest()
def compact(x):return json.dumps(x,sort_keys=True,separators=(',',':'),ensure_ascii=False).encode()
def digest(x):return sha(compact(x))

WORKFLOW='notes-1310'
# IDs are positions in a sorted, pinned checkout list, never values from arbitrary paths.
SOURCE_IDS={'AdaptiveFrame.swift': 1, 'AdaptiveLayout.swift': 2, 'ArtCollection.swift': 3, 'ArtworkMenu.swift': 4, 'AudioRack.swift': 5, 'AutomaticMeter.swift': 6, 'CanvasGPU.metal': 7, 'ClassicCover.swift': 8, 'ClassicFiles.swift': 9, 'ClassicReader.swift': 10, 'ClassicSkin.swift': 11, 'CloudSaveLedger.swift': 12, 'CloudSaves.swift': 13, 'Demo.swift': 14, 'ExportGrid.swift': 15, 'FairiesApp.swift': 16, 'FairiesUITests.swift': 17, 'FilmPlayer.swift': 18, 'IllustratedPage.swift': 19, 'InterfaceText.swift': 20, 'Library.swift': 21, 'LiveVoiceOutput.swift': 22, 'MediaPaths.swift': 23, 'MediaStage.swift': 24, 'MediaVolumeFeedback.swift': 25, 'MenuWorkarea.swift': 26, 'MetalStage.swift': 27, 'Narration.swift': 28, 'OriginalControls.swift': 29, 'OriginalExtras.swift': 30, 'OriginalPanels.swift': 31, 'OriginalSettings.swift': 32, 'OutsideControls.swift': 33, 'PacGraphic.swift': 34, 'PackInstaller.swift': 35, 'PortraitRoom.swift': 36, 'Preferences.swift': 37, 'ProfileDocuments.swift': 38, 'ProfileStore.swift': 39, 'ProgressJournal.swift': 40, 'ReaderCore.swift': 41, 'ReaderInput.swift': 42, 'Reading.swift': 43, 'RenderBudget.swift': 44, 'RenderCore.swift': 45, 'SaveBank.swift': 46, 'SaveTransfer.swift': 47, 'SceneExport.swift': 48, 'Settings.swift': 49, 'SharedModelStore.swift': 50, 'Shelf.swift': 51, 'ShelfInteraction.swift': 52, 'ShelfPaging.swift': 53, 'SimulatorChecks.swift': 54, 'SpeechQueue.swift': 55, 'SpeechWorkshop.swift': 56, 'Stage.swift': 57, 'StorageActions.swift': 58, 'StorageRequests.swift': 59, 'StorageShortcuts.swift': 60, 'Story.swift': 61, 'StoryArt.swift': 62, 'StoryCollection.swift': 63, 'StoryDecoder.swift': 64, 'StoryIndex.swift': 65, 'StoryProgram.swift': 66, 'StoryStage.swift': 67, 'StoryTheme.swift': 68, 'SubtitlePages.swift': 69, 'SystemSound.swift': 70, 'VSANETalker.swift': 71, 'VSAudio.swift': 72, 'VSContour.swift': 73, 'VSCoreMLVocoder.swift': 74, 'VSHostTables.swift': 75, 'VSInstaller.swift': 76, 'VSKVPrefix.swift': 77, 'VSModelImport.swift': 78, 'VSNPY.swift': 79, 'VSProsody.swift': 80, 'VSQwenANEEngine.swift': 81, 'VSQwenBreak.swift': 82, 'VSQwenMel.swift': 83, 'VSQwenSilence.swift': 84, 'VSQwenStreamTrim.swift': 85, 'VSQwenVoiceFiles.swift': 86, 'VSReference.swift': 87, 'VSSampler.swift': 88, 'VSSpeaker.swift': 89, 'VSSynthesis.swift': 90, 'VSTokenizer.swift': 91, 'VSTrial.swift': 92, 'VSVocoderHead.swift': 93, 'VSVoiceCache.swift': 94, 'VSWeights.swift': 95, 'Visual.swift': 96, 'VolumeMeterBounds.swift': 97, 'project.pbxproj': 98}
SYMBOLS=('NotesRoot1310','NotesRoot137','Notes1310','Shelf','FairiesApp','IllustratedPage','NoteProbe',
         'ReaderGamepads','NotesRoot','SwiftUI','XCTest','UIKit','Metal','MetalKit','Photos','CoreML',
         'stamp1310','noteSetup1310','checkpoint','environmentObject','dark','tint','Scene','View',
         'SimulatorChecks','InterfaceDemo','SimulatorPaths','simulatorPaths','app','launchEnvironment')
CLASSES=(
 ('cannot find','not in scope','undeclared identifier','unresolved identifier'),
 ('has no member','no member named','is not a member'),
 ('cannot infer contextual base','cannot infer type','could not be inferred','type of expression is ambiguous'),
 ('cannot convert value','cannot assign value','incompatible type','type mismatch','cannot be converted'),
 ('missing argument','extra argument','incorrect argument','extraneous argument','argument label'),
 ('actor-isolated','main actor','nonisolated','sendable','data race','concurrency'),
 ('ambiguous use','invalid redeclaration','duplicate symbol','redefinition'),
 ('type-check this expression','failed to produce diagnostic','compiler is unable'),
 ('only available','is unavailable','deployment target'),
 ('no such module','failed to build module','could not build module','module not found'),
 ('metal toolchain','metaltoolchain','metal compiler','unable to find utility "metal"'),
 ('linker command failed','symbols for architecture','undefined symbol','framework not found'),
 ('provisioning profile','code signing','codesign','development team'),
 ('no space left','out of disk space','disk full'),
 ('requires a contextual type','expected expression','expected declaration','expected identifier','expected '),
 ('permission denied','operation not permitted','read-only file','no such file','input file cannot be found'),
 ('signal 9','killed','out of memory','segmentation fault','signal 11'),
 ('has no initializers','inaccessible due to','is inaccessible','cannot be constructed'),
 ('does not conform','requires that','cannot conform'),
 ('conflicting arguments','conflicting types','generic parameter'),
 ('testing failed','command swiftcompile','build failed','command failed'),
)
def gate(family,e):
    need(family in FAMILIES and e.get('CM_BRANCH')==BRANCH and e.get('NOTES_WORKFLOW')==WORKFLOW)
    need(e.get('CM_TRIGGER_SOURCE','').lower()=='api' and e.get('NOTES_APPROVED')=='true')
    need(not e.get('CM_TAG') and not e.get('CM_PULL_REQUEST_NUMBER') and e.get('CM_PULL_REQUEST','').lower() in ('','false'))
    need(Path(e['CM_BUILD_DIR']).resolve(strict=True)==BASE)
    commit=e['CM_COMMIT']
    need(re.fullmatch('[0-9a-f]{40}',commit) and re.fullmatch('[0-9a-f]{24}',e['CM_BUILD_ID']))
    return dict(origin='codemagic',family=family,attempt=1,run=e['CM_BUILD_ID'],sha=commit)

def require_metal(execute):
    probe=('xcrun','--no-cache','--sdk','iphonesimulator','metal','--version')
    code,body=execute(*probe,timeout=90)
    if code==0:return False
    missing=('missing metal toolchain','unable to find utility "metal"',"unable to find utility 'metal'",'downloadcomponent metaltoolchain')
    need(any(token in body.lower() for token in missing))
    execute('xcodebuild','-downloadComponent','metalToolchain',timeout=540)
    verified,_=execute(*probe,timeout=90)
    need(verified==0)
    return True

def tools(report,flush):
    need(platform.machine()=='arm64')
    def run(*cmd,timeout=60):
        result=subprocess.run(cmd,stdin=subprocess.DEVNULL,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,
                              text=True,errors='replace',timeout=timeout)
        return result.returncode,result.stdout.strip()
    report['tool']=1;flush()
    need(run('/usr/bin/xcodebuild','-version')==(0,XCODE))
    need(run('xcrun','--sdk','iphonesimulator','--show-sdk-version')==(0,'26.5'))
    def component(*cmd,timeout):
        report['tool']=3 if cmd[0]=='xcodebuild' else 4 if report['tool']==3 else 2
        flush()
        code,detail=run(*cmd,timeout=timeout)
        report['toolCode']=code
        flush()
        return code,detail
    report['metalAdded']=require_metal(component)
    report['tool']=5;flush()

def diagnose(row,line):
    # Only integers derived from finite tables may leave the CI worker.
    if len(line)>8192:return False
    clean=re.sub(r'\x1b\[[0-9;]*m','',line)
    level=re.search(r'(?:^|:\s+|\s+)(fatal error|error|note):\s*(.*)$',clean,re.I)
    if not level:return False
    severity=2 if level[1].lower()=='note' else 1
    if severity==2 and not row.get('compiler'):return False
    message=level[2].lower()
    loc=re.search(r'(?:^|[/\\\s])([a-zA-Z0-9_.+-]{1,96}):([1-9][0-9]{0,5})(?::([1-9][0-9]{0,4}))?$',clean[:level.start()].strip())
    fid=SOURCE_IDS.get(loc[1],0) if loc else 0
    line_no=int(loc[2]) if fid else 0
    col=int(loc[3] or 0) if fid else 0
    cause=next((i for i,vals in enumerate(CLASSES,1) if any(v in message for v in vals)),0)
    symbol=next((i for i,name in enumerate(SYMBOLS,1) if "'"+name+"'" in level[2] or '"'+name+'"' in level[2]),0)
    item=[severity,fid,line_no,col,cause,symbol]
    seen=row.setdefault('compiler',[])
    if item in seen:return False
    if len(seen)>=24:
        row['compilerOverflow']=True
        return False
    seen.append(item)
    return True


def inventory(root):
    need(root.resolve()==root and root.is_dir())
    paths={}
    for p in root.rglob('*'):
        need(not p.is_symlink() and p.resolve()==p)
        if p.is_dir():continue
        need(p.is_file() and 0<p.stat().st_size<=2_000_000)
        paths[p.relative_to(root).as_posix()]=sha(p.read_bytes())
    need(len(paths)==118 and digest(paths)==TREE and paths[RUNNER]==DRIVER)
    return paths

def projected(code):
    need(sha(code)==DRIVER)
    source=code.decode()
    def replace(a,b):
        nonlocal source
        need(source.count(a)==1)
        source=source.replace(a,b)
    # Use the developer directory selected by CM, verified by tools() before simctl.
    old=source[source.index('    xcodes=['):source.index('    def read(*cmd,timeout=120):')]
    need('Xcode_26*.app' in old and 'DEVELOPER_DIR' in old)
    replace(old,'')
    replace("    ctx=gate(family,os.environ)","    ctx=gate(family,os.environ)\n    step('verify')")
    replace("            def committed():","            trace(read_notes_phases(library))\n            def committed():")
    # Shared derived data, independent result bundles and fresh simulator identities.
    replace('str(scratch/"DerivedData")','str(shared)')
    replace('app=scratch/"DerivedData/Build/Products/Debug-iphonesimulator/Fairies.app"',
            'app=shared/"Build/Products/Debug-iphonesimulator/Fairies.app"')
    # The product belongs to this job's DerivedData. Only the result bundle
    # is per device. Verify both arguments and the resolved product, including
    # on the incremental build, before simctl is allowed to install anything.
    replace('app.resolve().is_relative_to(scratch.resolve())','app.resolve().is_relative_to(shared.resolve())')
    replace('    output=photo_command(subprocess.run,args,',"""    need(shared==ROOT.parent/"DerivedData" and shared.resolve()==shared and
         not shared.is_symlink() and shared!=scratch.resolve() and
         args.count("-derivedDataPath")==1 and Path(args[args.index("-derivedDataPath")+1])==shared and
         args.count("-resultBundlePath")==1 and
         Path(args[args.index("-resultBundlePath")+1])==scratch/"Photo-build.xcresult",
         "invalid build roots")
    output=photo_command(subprocess.run,args,""")
    replace('    need(app.is_dir() and app.resolve()',"""    step("product")
    need(shared.is_dir() and shared.resolve()==shared and app.resolve()==app and
         (app/"Info.plist").is_file() and (app/"Info.plist").resolve()==app/"Info.plist",
         "non-local product")
    need(app.is_dir() and app.resolve()""")
    replace('    info=plistlib.loads(', '    step("plist")\n    info=plistlib.loads(')
    replace("            args[1]='test-without-building'", """            step("reuse")
            need(shared.is_dir() and shared.resolve()==shared and
                 args.count("-derivedDataPath")==1 and Path(args[args.index("-derivedDataPath")+1])==shared and
                 args.count("-resultBundlePath")==1 and
                 Path(args[args.index("-resultBundlePath")+1])==scratch/"UI.xcresult",
                 "invalid test roots")
            args[1]='test-without-building'""")
    for anchor,stage in [('    before=available_devices(sim)','discover'),("    udid=str(uuid.UUID(sim(","create"),
            ("        sim('bootstatus'",'boot'),('            photos_setup(','prebuild'),
            ('    sim("install",','install'),('    sim("privacy",','privacy'),
            ('            home=Path(sim(','container'),('            existing=notes_index(','baseline'),
            ('            output=subprocess.run(args,cwd=ROOT','test'),
            ('            measured(output,args,stamp','result'),("        return json.loads(read('xcrun','xcresulttool'",'xcresult'),
            ('                return notes_album(library,root,existing)','album'),
            ('    lines=proof(output.stdout','proof')]:
        pad=anchor[:len(anchor)-len(anchor.lstrip())]
        replace(anchor,pad+'step("'+stage+'")\n'+anchor)
    replace('    tag=\'PhotoProbe-','    picked(title,runtime)\n    tag=\'PhotoProbe-')
    return source

def bind(root,shared,step,picked):
    hashes=inventory(root)
    script=projected((root/RUNNER).read_bytes())
    ns=dict(__name__='cm_notes',__file__=str(root/RUNNER),shared=shared,step=step,picked=picked)
    exec(compile(script,RUNNER,'exec'),ns)
    ns['gate']=gate
    need(ns['verify'](root)==FIXTURE and ns['PLAN_SHA']==PLAN and ns['TESTS']==TESTS)
    return ns,hashes

def note(row,line):
    # Retain only whitelisted method, action and phase numbers. Never emit raw console text.
    case=re.fullmatch(r"Test Case '-\[(?:FairiesUITests\.)?FairiesUITests (test\w+)\]' (started|passed|failed|skipped)(?: \([0-9.]+ seconds?\))?\.",line)
    if case and case[1] in TESTS:
        m=TESTS.index(case[1])+1
        row['events'].append([m,case[2]])
        if case[2]=='started':row['method']=m
        if case[2] in ('failed','skipped'):row['failed'].append([m,*row['last'].get(str(m),[0,0])])
        return True
    hit=re.fullmatch(r'NT310 [1-9][0-9]{14} ([123]) ([0-9]{1,2}) 0 0 \2 ([1239])',line)
    if hit and int(hit[2])<=14:
        row['last'][hit[1]]=[int(hit[2]),int(hit[3])]
        return True
    state=re.fullmatch(r'N3 ([123]) ([0-9]|1[0-4]) ([1-9]|1[0-6]) ([0-4])',line)
    if state and int(state[1])==row.get('method'):
        record=list(map(int,state.groups()))
        probe=row.setdefault('probe',[])
        if len(probe)<192 and record not in probe:
            probe.append(record)
            return True
        return False
    if 'error:' in line:
        row['errors']=row.get('errors',0)+1
        site=re.search(r'FairiesUITests.swift:(\d{1,6}):',line)
        if site and len(row['uiLines'])<8:row['uiLines'].append(int(site[1]))
        lower=line.lower()
        category=next((k for k,terms in enumerate((
            ('not running','not foreground','not foregrounded'),
            ('no matches','not found','does not exist','not exist'),
            ('multiple matches','multiple matching'),
            ('not hittable','not interactable'),
            ('timeout','timed out'),
            ('crashed','crash report','unexpectedly exited'),
            ('failed to get','failed to obtain','snapshot'),
            ('threw error','caught error')
        ),1) if any(t in lower for t in terms)),0)
        if row.get('method') in (1,2,3):
            codes=row.setdefault('codes',[])
            if len(codes)<8:codes.append([row['method'],category])
        if 'timeout' in lower or 'timed out' in lower:row['timedOut']=True
        if 'signing' in lower:row['signingIssue']=True
        if 'metal' in lower:row['metalIssue']=True
    return False

class Commands:
    def __init__(self,row,flush):self.row,self.flush=row,flush
    def __getattr__(self,name):return getattr(subprocess,name)
    def run(self,args,**opts):
        if args[:2] not in (['xcodebuild','test-without-building'],['xcodebuild','build-for-testing']):
            return subprocess.run(args,**opts)
        opts.pop('timeout',None)  # A single supervising process owns the shorter 40-minute limit.
        fragments=[]
        with subprocess.Popen(args,**opts) as cmd:
            for line in cmd.stdout:
                fragments.append(line)
                issue=diagnose(self.row,line.strip()) if args[1]=='build-for-testing' else False
                if note(self.row,line.strip()) or issue:self.flush()
            status=cmd.wait()
        self.row['compileExit' if args[1]=='build-for-testing' else 'testExit']=status
        self.flush()
        return subprocess.CompletedProcess(args,status,''.join(fragments))

def evidence(lines,ns,ctx,row):
    head,=[json.loads(s[12:]) for s in lines if s.startswith('NT310 PROOF ')]
    methods=[json.loads(s[13:]) for s in lines if s.startswith('NT310 METHOD ')]
    need([s for s in lines if s.startswith('Result ')]==['Result 0 '+compact(dict(passedTests=3,failedTests=0,skippedTests=0,totalTestCount=3)).decode()])
    need(all(re.fullmatch('[0-9a-f]{64}',head[k]) for k in ['album','native','stdout']))
    need(head==dict(ctx,format=1,fixture=FIXTURE,ui=ns['EXPECTED'][ns['UI']],plan=PLAN,
        logical=ns['LOGICAL'],runtime=row['runtime'],lines=head['lines'],n=3,saved=15,album=head['album'],
        records=digest(methods),native=head['native'],stdout=head['stdout']))
    need(len(methods)==3 and sorted(m[0] for m in methods)==[1,2,3])
    need(row['events']==[[m[0],kind] for m in methods for kind in ['started','passed']])
    need(all(len(m[4])==43 for m in methods))
    row.update(proof=head,methods=methods)

def save(report):
    path=RESULT.with_suffix('.pending')
    with path.open('xb') as fd:fd.write(compact(report)+b'\n')
    path.replace(RESULT)

def pair(report):
    def flush():save(report)
    report['stage']='python';report['python']=list(sys.version_info[:3]);flush()
    need(sys.version_info>=(3,9))
    report['stage']='tools';flush()
    tools(report,flush)
    with tempfile.TemporaryDirectory(prefix='cm-notes-') as folder:
        shared=Path(folder).resolve()/'DerivedData'
        original=BASE/'neutral'
        paths=inventory(original)
        # Xcode may add workspace files. Verify a clean source before each
        # invocation, retaining one working path to reuse the first compilation.
        work=Path(folder).resolve()/'project'
        for key in paths:
            dst=work/key
            dst.parent.mkdir(exist_ok=True,parents=True)
            dst.write_bytes((original/key).read_bytes())
        for family in FAMILIES:
            row=dict(family=family,status='incomplete',stage='bind',events=[],failed=[],last={},uiLines=[])
            row['buildMode']='incremental' if shared.is_dir() else 'fresh'
            report['stage']=family
            report['families'].append(row)
            flush()
            def step(name):
                row['stage']=name
                flush()
                print('NOTES',family,name,flush=True,file=sys.__stdout__)
            def picked(title,runtime):row.update(model=title,runtime=runtime)
            def verify_work(_):
                need(all((work/key).resolve()==work/key and sha((work/key).read_bytes())==value for key,value in paths.items()))
                return FIXTURE
            try:
                ns,observed=bind(original,shared,step,picked)
                need(observed==paths)
                def trace(values):
                    row["checkpoints"]=values
                    flush()
                ns["trace"]=trace
                ns.update(ROOT=work,verify=verify_work,subprocess=Commands(row,flush))
                log=io.StringIO()
                with contextlib.redirect_stdout(log),contextlib.redirect_stderr(io.StringIO()):
                    ns['run'](family)
                verify_work(work)
                evidence(log.getvalue().splitlines(),ns,gate(family,os.environ),row)
                row.update(stage='complete',status='passed')
            except Exception as error:
                row['failure']=type(error).__name__
                if isinstance(error,subprocess.CalledProcessError):row['statusCode']=error.returncode
            flush()
            if row.get("compileExit",0)!=0:break
    return all(r['status']=='passed' for r in report['families']) and len(report['families'])==2

def main():
    need(sys.platform=='darwin' and sys.argv[1:] in ([],['worker']))
    ctx=gate('iPhone',os.environ)
    start=time.monotonic()
    if sys.argv[1:]==['worker']:
        report=json.loads(RESULT.read_bytes())
        need(report['job']==ctx['run'] and report['sha']==ctx['sha'] and not report['families'])
        try:
            if pair(report):report.update(stage='complete',status='passed')
        except Exception as err:report['failure']=type(err).__name__
        save(report)
        return 0 if report['status']=='passed' else 1
    need(not RESULT.exists() and not RESULT.is_symlink())
    report=dict(schema='codemagic.notes.v1',candidate=CANDIDATE,tree=TREE,provider='codemagic',
        workflow=WORKFLOW,job=ctx['run'],sha=ctx['sha'],families=[],
        admitted=0,status='incomplete',stage='checkout')
    save(report)
    need(subprocess.check_output(['/usr/bin/git','rev-parse','HEAD'],stderr=subprocess.PIPE,text=True).strip()==ctx['sha'])
    proc=subprocess.Popen([sys.executable,'-I','-B',str(BASE/'notes_ci.py'),'worker'],
                          start_new_session=True,stderr=subprocess.DEVNULL,stdout=subprocess.DEVNULL)
    timed=False
    try:proc.wait(timeout=max(1,1960-(time.monotonic()-start)))
    except subprocess.TimeoutExpired:
        timed=True
        try:os.killpg(proc.pid,signal.SIGTERM)
        except ProcessLookupError:pass
        try:proc.wait(timeout=6)
        except subprocess.TimeoutExpired:
            try:os.killpg(proc.pid,signal.SIGKILL)
            except ProcessLookupError:pass
            proc.wait(timeout=6)
    final=json.loads(RESULT.read_bytes())
    if timed:final['status']='timeout'
    elif proc.returncode!=0:final['status']='incomplete'
    final['elapsedSeconds']=int(time.monotonic()-start)
    with RESULT.with_suffix('.final').open('xb') as output:output.write(compact(final)+b'\n')
    RESULT.with_suffix('.final').replace(RESULT)
    for row in final['families']:
        for entry in row.get('compiler',[]):
            if len(entry)==6 and all(type(v) is int and 0<=v<=999999 for v in entry):
                print('NOTES10DIAG',1 if row['family']=='iPhone' else 2,*entry,flush=True)
    print('NOTES10REPORT',compact(final).decode(),flush=True)
    return 0 if final['status']=='passed' else 1

if __name__=='__main__':
    try:sys.exit(main())
    except Exception as exc:raise SystemExit('Notes stage: '+type(exc).__name__)
