"""One manually approved CM build. Four fresh simulators, two at a time, each test with its own result."""
from __future__ import annotations
import hashlib,io,json,os,platform,re,subprocess,sys,tempfile,time,types,uuid,contextlib,threading
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
ROOT=Path(__file__).resolve().parent
SDK='26.5'
def require(ok):
    if not ok:raise ValueError('controlled run only')
BRANCH='ci/cm-keyfour-1313'
FLOW='keyfour-1313'
ENGINE='2de4e0850289e5e34ed70666d04cae56c1e652bf'
NEUTRAL='93c7ca79f0b778709933bc540b5049eef1f01fc0069261e9da81d556f539cd9e'
MODELS={'iPhone': 'iPhone 17 Pro', 'iPad': 'iPad Pro 11-inch (M5)'}
CASES=[('iPhone', 4), ('iPad', 4), ('iPhone', 9), ('iPad', 9)]
ROUTES={'iPhone': [4, 9], 'iPad': [4, 9]}
DRIVER='8d3b48d835b123a935cfbedff517e2308694ebaf4b38a0af879ff04d07dcf928'
FIXTURE='9be4768b1734320ffe1092fce395f2d172bb83a91a9d67700135cc1e4f878c28'
UI='1f9a93cfac487f69c4e53912dcf30178b8577aa35fa332a8d6a15b2f5f0cd0ef'
INPUTS='2243d5a6e5cf54eaa9b8680b7a11a7da24ca7436d44bab281f3995a1a3a1b72d'
WORKFLOW_TEMPLATE='eaa3e615b7ac43653d80dc9e7d2e42524b62700ba75c6d4bea0e251e530dbd6f'
XCODE='Xcode 26.6\nBuild version 17F113'
RUNTIME='com.apple.CoreSimulator.SimRuntime.iOS-26-5'
PAD_TYPE='b2da1f40c51e660dd8d46a4c3531279abdf7434b3e563ef7cacd8f0033b7569a'
def pack(x):return json.dumps(x,sort_keys=True,separators=(',',':'),allow_nan=False).encode('ascii')
def sha(b):return hashlib.sha256(b).hexdigest()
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
def guard(e):
    require(e.get('CM_TRIGGER_SOURCE','').lower()=='api' and e.get('KF_MANUAL')=='true'
        and e.get('KF_FREE_ONLY')=='true' and e.get('KF_DEVICE')=='both'
        and not e.get('CM_TAG') and e.get('CM_PULL_REQUEST','').lower() in ('','false')
        and not e.get('CM_PULL_REQUEST_NUMBER') and e.get('CM_BRANCH')==BRANCH
        and e.get('KF_WORKFLOW')==FLOW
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
    worker=data.pop('keyfourcm.py');config=data.pop('codemagic.yaml')
    token=sha(worker).encode()
    require(config.count(token)==1 and sha(config.replace(token,b'@@WORKER@@'))==WORKFLOW_TEMPLATE)
    require(sha(pack({k:sha(v)for k,v in data.items()}))==INPUTS)
    src=data.pop('keyfour.py')
    require(sha(src)==DRIVER and sha(data['keyfour.json'])==FIXTURE)
    spec=json.loads(data.pop('keyfour.json'))
    project={k[8:]:v for k,v in data.items() if k.startswith('neutral/')}
    require(len(project)==len(data)==115 and spec['files']=={k:sha(v)for k,v in project.items()}
        and spec['files']['Tests/FairiesUITests.swift']==UI and spec['engine']==ENGINE and spec['release']==NEUTRAL and
        spec['targets']==ROUTES and pack(spec['cases'])==pack(CASES))
    return src,project,sha(config),sha(worker)
def engine(source,scratch,deadline):
    require(sha(source)==DRIVER)
    m=types.ModuleType('keyfour_isolated')
    m.__file__=str(ROOT/'keyfour.py')
    exec(compile(source,m.__file__,'exec'),vars(m))
    require(m.ENGINE==ENGINE and m.CASES==CASES and m.TARGETS==ROUTES and m.NEUTRAL==NEUTRAL)
    m.scratch=scratch
    m.end=deadline
    return m
def device_types(m,inventory):
    rows=inventory['devices'][RUNTIME]
    kinds={}
    for f,model in MODELS.items():
        title,kind,runtime=m.select_hardware({'devices':{RUNTIME:rows}},f)
        require((title,runtime)==(model,RUNTIME) and {x['deviceTypeIdentifier'] for x in rows if
                 x.get('name')==model and x.get('isAvailable') is True}=={kind})
        kinds[f]=kind
    require(sha(kinds['iPad'].encode())==PAD_TYPE)
    return kinds
def identity(e,cfg,worker):
    return dict(schema=1,origin='codemagic',version='1.3.13',build=18,app=ENGINE,release=NEUTRAL,branch=BRANCH,
         workflow=FLOW,job=e['CM_BUILD_ID'],commit=e['CM_COMMIT'],driver=DRIVER,fixture=FIXTURE,ui=UI,inputs=INPUTS,
         config=cfg,worker=worker,admitted=0,targets=ROUTES,mode='both')
def run(doc,source,root,scratch,start):
    deadline=start+1930
    head=engine(source,scratch,deadline)
    head.ACTIVE=4
    doc['selection']=configure(head.read)
    doc['xcode']='26.6'
    doc['sdk']=head.read('xcrun','--sdk','iphonesimulator','--show-sdk-version')
    require(doc['sdk'] in ('26.5','26.5.0','26.6','26.6.0'))
    head.require_metal(head.component)
    check_runtime(json.loads(head.sim('list','runtimes','-j',timeout=150)))
    before=head.available_devices(head.sim)
    kinds=device_types(head,before)
    doc['types']={f:sha(v.encode()) for f,v in kinds.items()}
    claimed={v['udid'].upper() for rows in before['devices'].values()for v in rows}
    lock=threading.Lock()
    doc['rows']=[head.empty(f,n) for f,n in CASES]
    # The same immutable xctestrun is used for each invocation. Never share mutable ACTIVE or user defaults.
    def make(m,f):
        tag='Inputs-'+str(uuid.uuid4())
        with lock:
            key=str(uuid.UUID(m.sim('create',tag,kinds[f],RUNTIME))).upper()
            require(key not in claimed)
            claimed.add(key)
        return key,tag,kinds[f],RUNTIME,MODELS[f]
    def selector(i,m,unit,build):
        f,n=CASES[i]
        row=doc['rows'][i]
        begin=time.monotonic()
        m.ACTIVE=n
        try:
            row['phase']=1
            m.budget(10,200)
            if unit is None:unit=make(m,f)
            m.check_created(m.sim,*unit[:4])
            m.wait_boot(row,unit[0])
            plan=build.result()
            left=deadline-time.monotonic()
            maximum=max(1,int(left-(865 if n==4 else 140)))
            m.one(row,unit,root,plan,maximum)
        except subprocess.TimeoutExpired:m.incomplete(row,1)
        except (KeyError,ValueError,TypeError,AssertionError):m.incomplete(row,2)
        except subprocess.CalledProcessError:m.incomplete(row,3)
        except Exception:m.incomplete(row,4)
        finally:
            if unit is not None:
                if i==0:build.exception() # Never retire the compile destination while a build still owns it.
                try:
                    m.release(unit)
                    row['clean']=True
                except Exception:m.incomplete(row,5)
        row['elapsed']=max(1,int(1000*(time.monotonic()-begin)))
        try:
            if not row['reason']:m.prove(row,f,n)
        except Exception:m.incomplete(row,6)
        try:m.numeric(row,f,n)
        except Exception:
            blank=m.empty(f,n)
            m.incomplete(blank,7)
            doc['rows'][i]=blank
    def lane(i,initial,build):
        m=engine(source,scratch,deadline)
        selector(i,m,initial,build)
        if build.exception() is None:selector(i+2,m,None,build)
        else:m.incomplete(doc['rows'][i+2],4)
    first=make(head,'iPhone')
    try:head.check_created(head.sim,*first[:4])
    except Exception:
        head.release(first)
        raise
    with ThreadPoolExecutor(max_workers=3) as pool:
        build=pool.submit(head.compile_once,doc,root,first[0])
        a=pool.submit(lane,0,first,build)
        b=pool.submit(lane,1,None,build)
        a.result();b.result()
        require(build.result()==head._test_plan(scratch))
    doc['state']=1 if all(r['exit']==0 and not r['reason'] for r in doc['rows']) else 4
def main():
    start=time.monotonic()
    env=os.environ
    guard(env)
    require(platform.system()=='Darwin' and platform.machine()=='arm64' and not sys.argv[1:])
    require(subprocess.check_output(['git','rev-parse','HEAD'],cwd=ROOT,timeout=12,stderr=subprocess.DEVNULL,text=True).strip()==env['CM_COMMIT'])
    source,project,cfg,worker=inputs(ROOT)
    bound=identity(env,cfg,worker)
    doc=dict(bound,state=0,xcode='',sdk='',selection=0,types={},plan='',buildCode=-1,rows=[],secondsMS=0,failLine=[])
    try:
        with tempfile.TemporaryDirectory(prefix='four-m2-')as td,contextlib.redirect_stdout(io.StringIO()),contextlib.redirect_stderr(io.StringIO()):
            scratch=Path(td).resolve()
            root=scratch/'neutral'
            for key,b in project.items():
                p=root/key
                require(p.resolve()==p and p.is_relative_to(root))
                p.parent.mkdir(parents=True,exist_ok=True)
                with p.open('xb')as target:target.write(b)
                require(p.read_bytes()==b)
            run(doc,source,root,scratch,start)
            require(inputs(ROOT)==(source,project,cfg,worker))
            doc['secondsMS']=max(1,int(1000*(time.monotonic()-start)))
            m=engine(source,scratch,start+1930)
            m.accept(doc,dict(bound,selection=doc['selection'],types=doc['types']))
    except Exception:doc['state']=2
    doc['secondsMS']=max(1,int(1000*(time.monotonic()-start)))
    data=pack(dict(receipt=doc,digest=sha(pack(doc))))
    require(len(data)<32768)
    with Path('/tmp/keyfour-1313.json').open('xb') as file:file.write(data+b'\n')
    print('K4CM13 '+data.decode('ascii'),flush=True)
    return 0 if doc['state']==1 else 1
if __name__=='__main__':
    try:rc=main()
    except Exception:print('Manual input check preflight stopped',flush=True);rc=2
    raise SystemExit(rc)
