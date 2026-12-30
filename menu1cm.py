"""Manually approved, one isolated iPad selector. Only the numeric envelope is published."""
from __future__ import annotations
import hashlib,io,json,os,platform,re,subprocess,sys,tempfile,time,types,uuid,contextlib
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
ROOT=Path(__file__).resolve().parent
BRANCH='ci/cm-menu1-pad-1312'
FLOW='menu1-pad-1312'
DRIVER='c956bc8af54b76067a125d71cd04eeaed7e7f18a1a7ddd0e76b6c05f908ba499'
FIXTURE='8dd03f838fde7ed1bd899e84ceb9993aaf0988ad99474aedce82869e7cf656f9'
UI='5892722f66cfca05a26cfbef538da6646deed39c45b6075325f73e7587e59dce'
ENGINE='7be1ba7ecb464de2cae4dca19eb134c6b5e8f7e0'
METHOD='testParentMenuAndDirectButtons'
SDK='26.5'
XCODE='Xcode 26.6\nBuild version 17F113'
MODEL='iPad Pro 11-inch (M5)'
RUNTIME='com.apple.CoreSimulator.SimRuntime.iOS-26-5'
INPUTS='7f17bb444555d0204f69dec011c5cadb351e7e6a86d1cbd552d65f4e55dd777c'
WORKFLOW_TEMPLATE='0183760460457ab3a5413ace75857882a55d0e5ec5f08e7a5c4753473ec881d2'
def pack(x):return json.dumps(x,sort_keys=True,separators=(',',':'),allow_nan=False).encode('ascii')
def sha(b):return hashlib.sha256(b).hexdigest()
def require(ok):
    if not ok:raise ValueError('invalid menu job')
def choose_xcode(current,alternatives):
    if current==XCODE:return ""
    for location,version in alternatives:
        if version==XCODE and re.fullmatch(r"/Applications/Xcode(?:(?:_|-)?26\.6(?:\.0)?)?\.app/Contents/Developer",location):
            return location
    raise ValueError("no pinned Xcode")
def check_runtime(data):
    rows=[r for r in data["runtimes"] if r.get("identifier")==RUNTIME]
    require(len(rows)==1 and rows[0].get("isAvailable") is True and
            rows[0].get("version") in (SDK,SDK+".0") and not rows[0].get("availabilityError"))
    return RUNTIME
def check_type(env,data,family):
    # Match the exact OS and model in available devices. Never infer an identifier from a title.
    require(family=="iPad")
    rows=data["devices"][RUNTIME]
    model,kind,runtime=env["select_hardware"]({"devices":{RUNTIME:rows}},family)
    require(model==MODEL and runtime==RUNTIME)
    require(all(row.get("deviceTypeIdentifier")==kind for row in rows
                if row.get("name")==MODEL and row.get("isAvailable") is True))
    return kind
def guard(e):
    require(e.get('CM_TRIGGER_SOURCE','').lower()=='api' and e.get('M1_MANUAL')=='true'
        and e.get('M1_FREE_ONLY')=='true' and e.get('M1_DEVICE')=='iPad'
        and not e.get('CM_TAG') and e.get('CM_PULL_REQUEST','').lower() in ('','false')
        and not e.get('CM_PULL_REQUEST_NUMBER') and e.get('CM_BRANCH')==BRANCH
        and e.get('M1_WORKFLOW')==FLOW
        and re.fullmatch(r'[0-9a-f]{24}',e.get('CM_BUILD_ID',''))
        and re.fullmatch(r'[0-9a-f]{40}',e.get('CM_COMMIT',''))
        and bool(e.get('CM_BUILD_DIR')) and Path(e['CM_BUILD_DIR']).resolve(strict=True)==ROOT
        and sys.flags.isolated and sys.dont_write_bytecode)
def inputs(folder):
    data={}
    for p in folder.iterdir():
        if p.name=='.git':continue
        for f in (p,*p.rglob('*')):
            require(f.resolve()==f and not f.is_symlink())
            if f.is_dir():continue
            key=f.relative_to(folder).as_posix()
            require(re.fullmatch(r'[a-zA-Z0-9_./-]+',key) and f.is_file() and 0<f.stat().st_size<2000000 and len(data)<119)
            data[key]=f.read_bytes()
    require(len(data)==119)
    worker=data.pop('menu1cm.py');config=data.pop('codemagic.yaml')
    token=sha(worker).encode()
    require(config.count(token)==1 and sha(config.replace(token,b'@@WORKER@@'))==WORKFLOW_TEMPLATE)
    require(sha(pack({k:sha(v)for k,v in data.items()}))==INPUTS)
    original=data.pop('padmenu.py')
    require(sha(original)==DRIVER and sha(data['padmenu.json'])==FIXTURE)
    m=types.ModuleType('isolated_reader')
    m.__file__=str(folder/'padmenu.py')
    exec(compile(original,m.__file__,'exec'),vars(m))
    require(m.INPUTS==sha(pack({k:sha(v)for k,v in data.items()})) and m.ENGINE==ENGINE and
          m.ORDINALS==(1,) and m.GROUPS==[[METHOD]] and len(m.STEPS[0])==80)
    spec=json.loads(data.pop('padmenu.json'))
    project={k[len('neutral/'):]:b for k,b in data.items() if k.startswith('neutral/')}
    require(len(project)==len(data)==115 and spec['files']=={k:sha(b)for k,b in project.items()}
        and spec['files']['Tests/FairiesUITests.swift']==UI and spec['methods']==[METHOD]
        and spec['steps']==m.STEPS and spec['family']=='iPad' and spec['ordinals']==[1])
    return m,project,sha(config),sha(worker)
def configure(read):
    def probe():
        try:return read('xcodebuild','-version',timeout=30)
        except (OSError,subprocess.CalledProcessError):return ''
    current=probe()
    if current==XCODE:return 1
    def alternatives():
        for name in ('Xcode-26.6','Xcode_26.6','Xcode26.6','Xcode-26.6.0','Xcode_26.6.0','Xcode'):
            path=Path('/Applications')/(name+'.app')/'Contents/Developer'
            if path.is_dir():
                os.environ['DEVELOPER_DIR']=str(path)
                yield str(path),probe()
    os.environ['DEVELOPER_DIR']=choose_xcode(current,alternatives())
    require(probe()==XCODE)
    return 2
def warm(doc,m,device):
    started=time.monotonic()
    result=1
    try:m.sim('bootstatus',device,'-b',timeout=550)
    except subprocess.TimeoutExpired:result=2
    except Exception:result=3
    doc['boot']=[result,max(1,round(1000*(time.monotonic()-started)))]
    return result==1
def run(doc,m,root):
    doc['phase']=1
    doc['selection']=configure(m.read)
    doc['sdk']=m.read('xcrun','--sdk','iphonesimulator','--show-sdk-version')
    require(doc['sdk'] in ('26.5','26.5.0','26.6','26.6.0'))
    doc['phase']=2
    m.require_metal(m.component)
    doc['phase']=3
    runtime=check_runtime(json.loads(m.sim('list','runtimes','-j',timeout=180)))
    before=m.available_devices(m.sim)
    kind=check_type(vars(m),before,'iPad')
    doc['kind']=sha(kind.encode())
    tag='PadParent-'+str(uuid.uuid4())
    doc['phase']=4
    device=str(uuid.UUID(m.sim('create',tag,kind,runtime))).upper()
    require(not any(x['udid'].upper()==device for group in before['devices'].values()for x in group))
    m.check_created(m.sim,device,tag,kind,runtime)
    doc['device']=sha(device.encode())
    try:
        doc['phase']=5
        cmd=m.invocation(device,m.scratch)
        cmd[1]='build-for-testing'
        cmd.remove('-only-testing:'+m.TARGET+'/'+m.TARGET)
        cmd[cmd.index('-resultBundlePath')+1]=str(m.scratch/'build.xcresult')
        cmd[cmd.index('-destination-timeout')+1]='300'
        cmd+=['-showBuildTimingSummary','COMPILER_INDEX_STORE_ENABLE=NO']
        require(not any(v.startswith(('-only-testing:','-skip-testing:')) for v in cmd))
        with ThreadPoolExecutor(max_workers=1) as pool:
            ready=pool.submit(warm,doc,m,device)
            status,raw=m.execute_test(cmd,root,m.budget(720,260))
            doc['compile']=status
            if status:doc['buildLines']=[int(n)for n in re.findall(rb'\.swift:([0-9]{1,5}):[0-9]+: error:',raw)][:8]
            require(not status and ready.result())
        doc['phase']=6
        m.check_created(m.sim,device,tag,kind,runtime,booted=True)
        plan=m._test_plan(m.scratch)
        doc['xctest']=plan[1]
        doc['phase']=7
        read=m.read
        def observed(*args,**kwargs):
            response=read(*args,**kwargs)
            if args[:4]==('xcrun','xcresulttool','get','test-results'):
                doc['native'].append(sha(pack(json.loads(response))))
            return response
        m.read=observed
        row=doc['row']
        try:m.one(doc,1,row,root,device,tag,kind,runtime,plan,m.budget(1240,160))
        finally:m.read=read
        doc['phase']=8
        require(m._test_plan(m.scratch)==plan)
        m.check_created(m.sim,device,tag,kind,runtime,booted=True)
        require(len(doc['native'])==2)
        m.prove(row,1)
    finally:
        # Retire only the simulator just created for this exact check.
        m.check_created(m.sim,device,tag,kind,runtime)
        m.sim('shutdown',device,timeout=40)
        m.check_created(m.sim,device,tag,kind,runtime)
        m.sim('delete',device,timeout=40)
        doc['retired']=True
    doc['phase']=9
def base(e,m,cfg,worker):
    return dict(v=1,origin='codemagic',version='1.3.12',number=17,app=ENGINE,branch=BRANCH,
            flow=FLOW,family='iPad',ordinals=[1],model=MODEL,runtime=RUNTIME,build=e['CM_BUILD_ID'],
            commit=e['CM_COMMIT'],inputs=INPUTS,driver=DRIVER,fixture=FIXTURE,ui=UI,workflow=cfg,worker=worker,
            phase=0,selection=0,sdk='',device='',kind='',xctest='',compile=-1,buildLines=[],boot=[0,0],native=[],
            retired=False,row=m.row(1),status='incomplete',elapsed=0,admitted=0)
def main():
    e=os.environ
    start=time.monotonic()
    guard(e)
    require(platform.system()=='Darwin' and platform.machine()=='arm64' and not sys.argv[1:])
    require(subprocess.check_output(['git','rev-parse','HEAD'],cwd=ROOT,timeout=12,
             stderr=subprocess.DEVNULL,text=True).strip()==e['CM_COMMIT'])
    m,project,cfg,worker=inputs(ROOT)
    doc=base(e,m,cfg,worker)
    m.end=start+1590
    try:
        with tempfile.TemporaryDirectory(prefix='menu1cm-')as td,contextlib.redirect_stdout(io.StringIO()),contextlib.redirect_stderr(io.StringIO()):
            m.scratch=Path(td).resolve()
            m.OUTPUT=m.scratch/'numeric.json'
            root=m.scratch/'neutral'
            for key,b in project.items():
                path=root/key
                require(path.resolve()==path and path.is_relative_to(root))
                path.parent.mkdir(parents=True,exist_ok=True)
                with path.open('xb') as f:f.write(b)
                require(sha(path.read_bytes())==sha(b))
            run(doc,m,root)
            require(inputs(ROOT)[1:]==(project,cfg,worker))
        doc['status']='passed' if doc['row']['xc']==1 else 'failed'
    except subprocess.TimeoutExpired:doc['status']='timeout'
    except Exception:doc['status']='incomplete'
    doc['elapsed']=max(1,round((time.monotonic()-start)*1000))
    data=pack(dict(receipt=doc,digest=sha(pack(doc))))
    require(len(data)<32768)
    output=Path('/tmp/menu1-pad-1312.json')
    with output.open('xb') as target:target.write(data+b'\n')
    print('P12MENU1 '+data.decode('ascii'),flush=True)
    return 0 if doc['status']=='passed' else 1
if __name__=='__main__':
    try:rc=main()
    except Exception:print('Menu check preflight stopped',flush=True);rc=2
    raise SystemExit(rc)
