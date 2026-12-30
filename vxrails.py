"""Disposable simulator controls. Raw output stays inside each invocation's process."""
from __future__ import annotations
import contextlib,hashlib,io,json,os,platform,plistlib,re,signal,subprocess,sys,tempfile,time,uuid
from pathlib import Path
from collections import Counter
ROOT=Path(__file__).resolve().parent
CONFIG='7ff66dfca957ea1e7f01774d599942338c1d988ee083969c375358ae8ec286e4'
PREFIX='32e9bfc786b3ddccc1704144255de9c781a40783d3700292244f97de5a51ec14'
BRANCH='ci/engine-vxrails-1312'
FLOW='.github/workflows/vxrails-1312.yml'
JOB='vxrails'
TITLE='Neutral voice controls 1.3.12'
VERSION='1.3.12'
ENGINE='7be1ba7ecb464de2cae4dca19eb134c6b5e8f7e0'
NEUTRAL='0f9020447b2e6e7f13deb521ce80e0ced3fff8eff124cdeaad907d1ac61e8a9a'
TARGETS={'iPhone': [1, 3], 'iPad': [1, 3, 2, 4]}
CASES=[('iPhone', 1), ('iPad', 1), ('iPad', 3), ('iPhone', 3), ('iPad', 2), ('iPad', 4)]
SLOTS=(790,790,1400,1400,680,750)
GLOBAL_BUDGET=6200
FINGER=r'[a-f0-9]{64}'
ORDER={1: [[378, 1], [386, 1], [385, 1], [378, 2], [386, 2], [385, 2]], 2: [[391, 1], [391, 2]], 3: [[379, 1], [386, 1], [385, 1], [379, 2], [386, 2], [385, 2], [379, 3], [385, 3], [379, 4], [385, 4]], 4: [[860, 1], [860, 2]]}
SITES=[148, 150, 151, 157, 158, 163, 165, 166, 172, 173, 175, 183, 187, 188, 196, 197, 202, 205, 206, 207, 208, 212, 214, 215, 216, 217, 225, 226, 227, 229, 231, 232, 247, 259, 263, 264]
ACTIVE=None

def need(test,why='scope'):
    if not test:raise ValueError(why)
require=need
def pack(obj):return json.dumps(obj,sort_keys=True,separators=(',',':'),allow_nan=False).encode('ascii')
def digest(data):return hashlib.sha256(data).hexdigest()
def ordinals():return {ACTIVE}
def chosen():return [TESTS[ACTIVE-1]]
def integer(v,a=0,b=10_000_000):return type(v)is int and a<=v<=b
def pinned(s):return type(s)is str and re.fullmatch(FINGER,s) is not None and len(set(s))>1

MODELS={"iPhone": ("iPhone 17 Pro",),
        "iPad": ("iPad Pro 11-inch (M5)","iPad Pro 11-inch (M4)",
                 "iPad Pro 13-inch (M5)","iPad Pro 13-inch (M4)")}

TESTS=('testMenuRolePath', 'testPadSquareVoiceRoot', 'testSettingsRolePath', 'testStorageScrollOnly')
TARGET="FairiesUITests"
NT1_GROUPS=("Voice136",)*4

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

KEYS=[('ReaderKeyboardEnabled', '键盘快捷键', 'キーボードショートカット', True), ('ReaderSwapPaceKeys', '键盘互换 A 和 F', 'キーボードの A と F を入れ替える', False), ('ReaderMouseEnabled', '鼠标操作', 'マウス操作', True), ('ReaderReverseWheel', '反转阅读滚轮方向', '読書中のホイール操作を反転', False), ('ReaderGamepadEnabled', '手柄操作', 'コントローラ操作', True), ('ReaderSwapGamepadButtons', '手柄互换 A 和 B', 'コントローラの A と B を入れ替える', False)]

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
    ref='refs/heads/'+BRANCH
    need(e['GITHUB_EVENT_NAME']=='push' and e['GITHUB_REF']==ref and e['GITHUB_REF_TYPE']=='branch'
         and e['GITHUB_ACTIONS']=='true' and e['GITHUB_RUN_ATTEMPT']=='1' and e['GITHUB_JOB']==JOB
         and e['RUNNER_ARCH']=='ARM64' and e['RUNNER_OS']=='macOS' and e['GITHUB_WORKFLOW']==TITLE
         and e['GITHUB_WORKFLOW_REF']==e['GITHUB_REPOSITORY']+'/'+FLOW+'@'+ref
         and e['GITHUB_WORKFLOW_SHA']==e['GITHUB_SHA'] and re.fullmatch('[0-9a-f]{40}',e['GITHUB_SHA'])
         and re.fullmatch('[1-9][0-9]{4,19}',e['GITHUB_RUN_ID'])
         and Path(e['GITHUB_WORKSPACE']).resolve(strict=True)==ROOT,'workflow')
    event=json.loads(Path(e['GITHUB_EVENT_PATH']).read_bytes())
    need(event['created'] is True and event['before']=='0'*40 and event['after']==e['GITHUB_SHA']
         and event['ref']==ref and event['deleted'] is False and event['forced'] is False
         and event['repository']['full_name']==e['GITHUB_REPOSITORY'],'not a first creation')

def inventory(root):
    files={}
    for item in root.iterdir():
        if item.name=='.git':continue
        for child in (item,*item.rglob('*')):
            need(child.resolve()==child and not child.is_symlink(),'linked checkout')
            if child.is_dir():continue
            k=child.relative_to(root).as_posix()
            need(re.fullmatch('[a-zA-Z0-9_./-]+',k) and child.is_file() and 0<child.stat().st_size<2_000_000 and len(files)<118)
            files[k]=child.read_bytes()
    need(len(files)==118)
    config=files.pop(FLOW);script=files.pop('vxrails.py')
    token=digest(script).encode()
    need(config.count(token)==1 and digest(config.replace(token,b'@@DRIVER@@'))==CONFIG,'workflow changed')
    need(digest(pack({k:digest(v)for k,v in files.items()}))==PREFIX,'manifest')
    meta=json.loads(files.pop('vxrails.json'))
    project={k[8:]:v for k,v in files.items() if k.startswith('neutral/')}
    need(len(project)==115 and meta['files']=={k:digest(v) for k,v in project.items()}
         and meta['engine']==ENGINE and meta['release']==NEUTRAL and meta['targets']==TARGETS
         and meta['version']==VERSION and meta['build']==17 and pack(meta['cases'])==pack(CASES)
         and pack(meta["order"])==pack(ORDER) and meta["sites"]==SITES and meta["familyScope"]=="independent-operations-outside294"
         and meta['names']==list(TESTS) and meta['branch']==BRANCH and meta['flow']==FLOW)
    return project,digest(config),digest(script)

def identity(sha,run,cfg,driver):
    return dict(schema=1,origin='github',branch=BRANCH,workflow=FLOW,commit=sha,run=run,attempt=1,
                version=VERSION,build=17,app=ENGINE,release=NEUTRAL,driver=driver,config=cfg,
                inputs=PREFIX,targets=TARGETS,mode='all',admitted=0)


def empty(f,m):
    return dict(family=f,id=m,model='',runtime='',device='',phase=0,reason=0,clean=False,
                exit=-1,elapsed=0,events=[],boundaries=[],marks=[],errors=[],diagnostics=[],
                lines=0,stdout='',native='',nativeCounts=[])

def observe(row,log):
    m=row['id']
    label="Test Case '-[FairiesUITests.Voice136 "+TESTS[m-1]+"]' "
    row.update(stdout=digest(log.encode()),lines=len(log.splitlines()))
    for pos,raw in enumerate(log.splitlines(),1):
        s=raw.strip()
        if s.startswith('Test Case '):
            need(s.startswith(label) and len(row['events'])<2,'foreign case')
            match=re.fullmatch(r'(started|passed|failed)(?: \([0-9]+(?:\.[0-9]+)? seconds?\))?\.',s[len(label):])
            need(match,'status')
            row['events'].append([m,('started','passed','failed').index(match[1])])
            row['boundaries'].append(pos)
        if s.startswith('VX1:'):
            match=re.fullmatch(r'VX1:(\d{3}):([1-4]):([1-3])',s)
            need(match and row['events']==[[m,0]] and len(row['marks'])<30,'orphan mark')
            row['marks'].append([pos,*map(int,match.groups())])
        if 'error:' in s and len(row['errors'])<8:
            match=re.search(r'FairiesUITests\.swift:(\d{1,5}):',s)
            row['errors'].append([pos,int(match[1]) if match else 0])
        if 'VX2 ' in s and len(row['diagnostics'])<6:
            hit=re.search(r'\bVX2 (box )?(\d{1,4}) (\d{1,3}) ([0-4]) ([0-3])(?: ([0-6]) (\d{1,5}) (\d{1,5}) ([01]) (\d{1,2}) (\d{1,8}))?(?!\d)',s)
            if hit:
                body=list(map(int,hit.groups()[1:5]))
                if hit[1] and hit[6] is None:body.extend([7,0,0,0,0,0])
                elif not hit[1] and hit[6] is not None:body.extend(map(int,hit.groups()[5:]))
                else:continue
                if body[0] in SITES:row['diagnostics'].append([pos,*body])

def native_result(row,summary,details,device,log):
    m=row['id'];bad=int(row['exit']==65);runtime=row['runtime']
    need(row['exit'] in (0,65))
    state='Failed' if bad else 'Passed'
    need(summary['result']==state and integer(summary['totalTestCount'],1,1),'not one case')
    report,=summary['devicesAndConfigurations']
    # Some summaries expose expectedFailures only in the single mandatory device record.
    need(pack(report['expectedFailures'])==b'0' and pack(summary.get('expectedFailures',report['expectedFailures']))==b'0')
    for target in (summary,report):
        need(pack([target[k] for k in ('passedTests','failedTests','skippedTests')])==pack([1-bad,bad,0]),'totals')
    need(matches_device(report['device'],device,runtime),'foreign result')
    if 'devices' in details:
        actual,=details['devices']
        need(matches_device(actual,device,runtime) and actual['osVersion']==report['device']['osVersion'])
    found=[]
    def visit(node):
        if node.get('nodeType')=='Test Case':
            found.append((node['name'].rsplit('/',1)[-1].removesuffix('()'),node['result']))
        if not bad:need(node.get('nodeType')!='Failure Message' and node.get('result') not in ('Failed','Skipped','Expected Failure'))
        for child in node.get('children',[]):visit(child)
    for node in details['testNodes']:visit(node)
    need(found==[(TESTS[m-1],state)],'selector')
    if not bad:
        need(verify_result(summary,details,device,runtime)==chosen())
        for target in (summary,report,details):need(not any(target.get(k) for k in ('testFailures','errors','failures','crashes','testErrors')))
    row.update(native=digest(pack([summary,details])),nativeCounts=[row['exit'],1-bad,bad,0,1])



def numeric(row,f,m):
    need(type(row)is dict and set(row)==set(empty(f,m)) and row['family']==f and integer(row['id']) and row['id']==m)
    need(type(row['clean'])is bool and integer(row['reason'],0,7) and integer(row['phase'],0,9)
         and integer(row['elapsed'],0,GLOBAL_BUDGET*1000) and integer(row['exit'],-99,255)
         and integer(row['lines']) and (row['stdout']=='' or pinned(row['stdout'])))
    need(row['model'] in ('',*MODELS[f]) and (row['runtime']=='' or re.fullmatch(r'com\.apple\.CoreSimulator\.SimRuntime\.iOS-26(?:-\d+)+',row['runtime']))
         and (row['device']=='' or pinned(row['device'])))
    for key,width,cap in [('events',2,2),('errors',2,8),('marks',4,30),('diagnostics',11,6)]:
        items=row[key]
        need(type(items)is list and len(items)<=cap and all(type(x)is list and len(x)==width
             and all(integer(y) for y in x) for x in items),'probe '+key)
        if key!='events':
            indexes=[x[0] for x in items]
            need(indexes==sorted(set(indexes)) and all(1<=i<=row['lines'] for i in indexes),'positions')
    need(type(row['nativeCounts'])is list and len(row['nativeCounts']) in (0,5) and all(integer(z,0,255) for z in row['nativeCounts']))
    need(row['native']=='' or pinned(row['native']))
    need(type(row['boundaries']) is list and len(row['boundaries'])==len(row['events'])
         and all(integer(x,1,row['lines']) for x in row['boundaries']) and row['boundaries']==sorted(set(row['boundaries'])))
    for pos,site,key,visit,phase,why,matches,count,stable,scroll,ms in row['diagnostics']:
        need(site in SITES and (key,visit,phase)==(0,0,0) or
             site in SITES and [key,visit] in ORDER[m] and 1<=phase<=3,'trace site')
        need(why<=7 and stable<=1 and scroll<=12 and ms<=GLOBAL_BUDGET*1000 and
             (why!=7 or not any([matches,count,stable,scroll,ms])),'trace details')
    for index,(op,status) in enumerate(row['events']):
        need(op==m and (status==0 if index==0 else status in (1,2)))
    expected=[[r,v,s] for r,v in ORDER[m] for s in (1,2,3)]
    marks=row['marks']
    need([p[1:] for p in marks]==expected[:len(marks)],'trace order')
    if marks:
        bounds=row['boundaries']
        need(bounds and bounds[0]<marks[0][0] and (len(bounds)==1 or marks[-1][0]<bounds[1]),'trace interval')

def prove(row,f,m):
    numeric(row,f,m)
    bad=int(row['exit']==65)
    need(row['phase']==9 and row['reason']==0 and row['clean'] and row['model'] and row['runtime'] and row['device'] and
         row['exit'] in (0,65) and row['nativeCounts']==[row['exit'],1-bad,bad,0,1] and
         row['events']==[[m,0],[m,bad+1]] and row['lines']>=2 and row['elapsed']>0 and
         pinned(row['native']) and pinned(row['stdout']) and row['native']!=row['stdout'],'unresolved')
    if bad:return []
    need(not row['errors'] and not row['diagnostics'] and len(row['marks'])==3*len(ORDER[m]),'incomplete action trace')
    return row['marks']

def accept(doc,bound):
    need(set(doc)==set(bound)|{'state','xcode','sdk','plan','buildCode','rows','secondsMS','failLine'}
         and pack({k:doc[k]for k in bound})==pack(bound) and integer(doc['state']) and doc['state'] in (1,4)
         and re.fullmatch(r'26(?:\.\d+){0,2}',doc['xcode']) and re.fullmatch(r'26(?:\.\d+){0,2}',doc['sdk'])
         and pinned(doc['plan']) and integer(doc['buildCode'],0,0) and doc['failLine']==[]
         and integer(doc['secondsMS'],1,GLOBAL_BUDGET*1000+15000),'execution')
    need(type(doc['rows'])is list and len(doc['rows'])==len(CASES))
    seen=set()
    for row,(f,m) in zip(doc['rows'],CASES):
        numeric(row,f,m)
        if row['reason']:
            need(doc['state']==4 and not row['nativeCounts'] and row['native']=='')
            continue
        prove(row,f,m)
        for key in (row['native'],row['stdout'],row['device']):
            need(key not in seen,'cross-case reuse');seen.add(key)
    need((doc['state']==1)==all(r['exit']==0 and not r['reason'] for r in doc['rows']))

def select_developer():
    apps=Path('/Applications')
    picks=[]
    for p in apps.glob('Xcode*.app'):
        match=re.fullmatch(r'Xcode[_-](26(?:\.\d+){0,2})\.app',p.name)
        if match and p.is_dir() and (p/'Contents/Developer/usr/bin/xcodebuild').is_file():
            picks.append((tuple(map(int,match[1].split('.'))),p))
    if picks:os.environ['DEVELOPER_DIR']=str(max(picks)[1]/'Contents/Developer')
    version=read('xcodebuild','-version')
    x=re.search(r'(?m)^Xcode (26(?:\.\d+){0,2})$',version)
    sdk=read('xcrun','--sdk','iphonesimulator','--show-sdk-version')
    need(x and re.fullmatch(r'26(?:\.\d+){0,2}',sdk),'toolchain')
    return x[1],sdk

def owned(f,known):
    inventory=available_devices(sim)
    model,kind,runtime=select_hardware(inventory,f)
    existing={r['udid'].upper() for rows in inventory['devices'].values() for r in rows}
    tag='InputCheck-'+str(uuid.uuid4())
    key=str(uuid.UUID(sim('create',tag,kind,runtime))).upper()
    need(key not in existing|known,'device already used')
    check_created(sim,key,tag,kind,runtime)
    known.add(key)
    return key,tag,kind,runtime,model

def release(unit):
    key,tag,kind,runtime,_=unit
    check_created(sim,key,tag,kind,runtime)
    sim('shutdown',key,timeout=27)
    check_created(sim,key,tag,kind,runtime)
    sim('delete',key,timeout=25)

def compile_once(doc,project,device):
    base=invocation(device,scratch)
    args=[x for x in base if not x.startswith('-only-testing:')]
    args[1]='build-for-testing'
    args[args.index('-jobs')+1]='3'
    args[args.index('-resultBundlePath')+1]=str(scratch/'build.xcresult')
    args.append('COMPILER_INDEX_STORE_ENABLE=NO')
    rc,log=execute_test(args,project,budget(960,240))
    doc['buildCode']=rc
    if rc:
        doc['failLine']=[int(n)for n in re.findall(rb'\.swift:([0-9]{1,5}):[0-9]+: error:',log)][:8]
        raise ValueError('build')
    plan=_test_plan(scratch)
    doc['plan']=plan[1]
    return plan

def one(row,unit,project,plan,maximum):
    global ACTIVE
    family,m=row['family'],row['id']
    ACTIVE=m
    device,tag,kind,runtime,model=unit
    row.update(model=model,runtime=runtime,device=digest(device.encode()),phase=2)
    sim('bootstatus',device,'-b',timeout=285)
    check_created(sim,device,tag,kind,runtime,booted=True)
    row['phase']=3
    marker='INPUT8_DISPOSABLE_SIMULATOR'
    sim('spawn',device,'launchctl','setenv',marker,device,timeout=25)
    need(sim('spawn',device,'launchctl','getenv',marker,timeout=25)==device,'marker')
    need(_test_plan(scratch)==plan,'plan')
    flag,=[v for v in invocation(device,scratch) if v.startswith('-only-testing:')]
    need(flag=='-only-testing:'+TARGET+'/'+NT1_GROUPS[m-1]+'/'+TESTS[m-1])
    path=scratch/(family+str(m)+'.xcresult')
    need(not path.exists())
    args=['xcodebuild','test-without-building','-xctestrun',str(plan[0]),
          '-destination','platform=iOS Simulator,id='+device,'-destination-timeout','150',
          '-parallel-testing-enabled','NO',flag,'-resultBundlePath',str(path)]
    row['phase']=4
    try:
        code,log=execute_test(args,project,budget(maximum,140))
    except subprocess.TimeoutExpired as exc:
        with contextlib.suppress(Exception):observe(row,(exc.stdout or b'').decode('utf8','replace'))
        raise
    row.update(exit=code,phase=5)
    log=log.decode('utf8','replace')
    observe(row,log)
    row['phase']=6
    def result(kind):
        return json.loads(read('xcrun','xcresulttool','get','test-results',kind,'--path',str(path),timeout=60))
    summary=result('summary')
    row['phase']=7
    details=result('tests')
    row['phase']=8
    need(_test_plan(scratch)==plan,'plan changed')
    native_result(row,summary,details,device,log)
    row['phase']=9

def incomplete(row,reason):
    row.update(reason=reason,native='',nativeCounts=[])

def run(doc,project):
    global ACTIVE
    doc['xcode'],doc['sdk']=select_developer()
    require_metal(component)
    known=set()
    plan=None
    for index,(f,m) in enumerate(CASES):
        ACTIVE=m
        row=empty(f,m)
        begin=time.monotonic()
        unit=None
        row['phase']=1
        try:
            budget(10,235)
            unit=owned(f,known)
            if plan is None:
                need(index==0,'single build')
                plan=compile_once(doc,project,unit[0])
            remaining=len(CASES)-index-1
            maximum=min(SLOTS[index],max(210,int(end-time.monotonic()-140-remaining*680)))
            one(row,unit,project,plan,maximum)
        except subprocess.TimeoutExpired:incomplete(row,1)
        except (KeyError,ValueError,TypeError,AssertionError):incomplete(row,2)
        except subprocess.CalledProcessError:incomplete(row,3)
        except Exception:incomplete(row,4)
        finally:
            if unit is not None:
                try:
                    release(unit)
                    row['clean']=True
                except Exception:incomplete(row,5)
        row['elapsed']=max(1,int(1000*(time.monotonic()-begin)))
        try:
            if not row['reason']:prove(row,f,m)
        except Exception:incomplete(row,6)
        try:numeric(row,f,m)
        except Exception:
            elapsed=row['elapsed'];row=empty(f,m);row['elapsed']=elapsed;incomplete(row,7)
        doc['rows'].append(row)
        need(plan is not None,'build incomplete')
    doc['state']=1 if all(v['exit']==0 and not v['reason']for v in doc['rows']) else 4

def main():
    global end,scratch
    start=time.monotonic()
    end=start+GLOBAL_BUDGET
    e=os.environ
    guard(e)
    need(platform.system()=='Darwin' and platform.machine()=='arm64' and sys.argv[1:]==[])
    project,cfg,driver=inventory(ROOT)
    bound=identity(e['GITHUB_SHA'],int(e['GITHUB_RUN_ID']),cfg,driver)
    doc=dict(bound,state=0,xcode='',sdk='',plan='',buildCode=-1,rows=[],secondsMS=0,failLine=[])
    output=Path(e['RUNNER_TEMP']).resolve(strict=True)/'vxrails-arm.json'
    need(not output.exists() and not output.is_symlink())
    try:
        with tempfile.TemporaryDirectory(prefix='vxrails-') as td:
            scratch=Path(td).resolve()
            need(read('git','-C',str(ROOT),'rev-parse','HEAD')==bound['commit'])
            folder=scratch/'neutral'
            for name,b in project.items():
                p=folder/name
                need(p.resolve().is_relative_to(folder))
                p.parent.mkdir(exist_ok=True,parents=True)
                with p.open('xb') as fp:fp.write(b)
                need(digest(p.read_bytes())==digest(b))
            run(doc,folder)
        doc['secondsMS']=max(1,int(1000*(time.monotonic()-start)))
        accept(doc,bound)
    except Exception:
        doc['state']=2
        doc['secondsMS']=max(1,int(1000*(time.monotonic()-start)))
    body=pack(dict(receipt=doc,digest=digest(pack(doc))))
    need(0<len(body)<64000)
    with output.open('xb') as stream:stream.write(body+b'\n')
    return doc['state'],body

if __name__=='__main__':
    with contextlib.redirect_stdout(io.StringIO()),contextlib.redirect_stderr(io.StringIO()):
        status,body=main()
    print('ARMRECEIPT '+body.decode('ascii'),flush=True)
    sys.exit(0 if status==1 else 1)
