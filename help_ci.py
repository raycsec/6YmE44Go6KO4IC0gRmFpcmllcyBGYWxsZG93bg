"""Isolated help/rewind regression on one fresh iPhone simulator."""
from __future__ import annotations
import contextlib,hashlib,io,json,math,os,platform,re,signal,subprocess,sys,tempfile,time,uuid
from pathlib import Path
BASE=Path(__file__).resolve().parent
OUT=Path('/tmp/help1310')
CLOCK=Path('/tmp/help1310-clock')
DEVELOPER='/Applications/Xcode-26.6.app/Contents/Developer'
BRANCH='ci/circle-help-1310'
SCHEMA='circleci.help1310.v1'
MODELS={'iPhone':'iPhone 17 Pro'}
RUNTIME='com.apple.CoreSimulator.SimRuntime.iOS-26-5'
IDS={'iPhone':[3]}
ORDER={3:[307, 308, 309, 312, 313, 314, 321, 324]}
PHASES='source xcode metal model create boot marker test summary tests native nt1 complete'.split()
PLAN='4df5d282d303639c6360f14e5a99df40da1a374bfbb7886dbca56f2e3b4f3c3d'
INPUTS='6b72fda25cd562b98845146c94e37b1ff96f48998a410c32b66131cd4e4c74fa'
FIXTURE='428ed3065465ea153bb069683af85cafe703599cb4e6e71883c4d0514ac44740'
UI='cfb922b49140e4a9bbac641e9f232b52ebc8acdbab210fda504fa1439e032cd4'
ENGINE='72893d20c4543dacda19ac406a6fce22c4c6ce27'
RUNNER='6a79e0c7307b729b185406e2ab7d23c3e241bcd5ddf1b7e3448214b481dfbbb0'
def require(value):
    if not value:raise ValueError('unexpected input')
def compact(x):
    return json.dumps(x,ensure_ascii=True,sort_keys=True,separators=(',',':'),allow_nan=False)
def sha(b):return hashlib.sha256(b).hexdigest()
def digest(x):return sha(compact(x).encode('ascii'))

def gate(env):
    require(env.get('CIRCLECI')=='true' and env.get('SW_EVENT')=='api')
    require(env.get('CIRCLE_BRANCH')==env.get('SW_BRANCH')==BRANCH)
    require(not any(env.get(k) for k in ('CIRCLE_TAG','CIRCLE_PULL_REQUEST','CIRCLE_PULL_REQUESTS')))
    require(env.get('SW_SHA')==env.get('CIRCLE_SHA1') and re.fullmatch('[a-f0-9]{40}',env['SW_SHA']))
    require(re.fullmatch('[1-9][0-9]{0,17}',env['CIRCLE_BUILD_NUM']))
    require(re.fullmatch('[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}',env['CIRCLE_WORKFLOW_ID']))
    selection=env['SW_DEVICE']
    require(selection=='iPhone')
    return dict(origin='circleci',schema=SCHEMA,job=int(env['CIRCLE_BUILD_NUM']),
                workflow=env['CIRCLE_WORKFLOW_ID'],commit=env['SW_SHA'],branch=BRANCH,selection=selection)

def families(selection):
    require(selection=='iPhone')
    return (selection,)

def packet(ctx,family):
    require(family in families(ctx['selection']))
    return dict(ctx,family=family,selected=IDS[family],model=MODELS[family],runtime=RUNTIME,plan=PLAN,
                inputs=INPUTS,fixture=FIXTURE,driver=RUNNER,ui=UI,engine=ENGINE,version='1.3.10',
                config=sha((BASE/'.circleci/config.yml').read_bytes()),adapter=sha(Path(__file__).read_bytes()),
                phase='source',status='failed')

def stage(repo,root,family):
    # Include the tracked GitHub workflow in the 118 hashes without ever running it.
    files={}
    for top in repo.iterdir():
        require(top.name not in (".git","codemagic.yaml"))
        for path in (top,*top.rglob("*")):
            require(not path.is_symlink() and path.resolve()==path)
            if path.is_dir():continue
            key=path.relative_to(repo).as_posix()
            require(path.is_file() and re.fullmatch("[A-Za-z0-9_./-]+",key)
                    and 0<path.stat().st_size<300000 and len(files)<118)
            files[key]=path.read_bytes()
    require(len(files)==118 and digest({k:sha(b) for k,b in files.items()})==INPUTS)
    for k,b in files.items():
        path=root/k
        path.parent.mkdir(parents=True,exist_ok=True)
        with path.open("xb") as handle:handle.write(b)
    script=root/"run_r8controls.py"
    require(sha(files[script.name])==RUNNER)
    env=dict(__name__="neutral_library",__file__=str(script))
    exec(compile(files[script.name],str(script),"exec"),env)
    env["ACTIVE_FAMILY"]=family
    require(env["verify"](root)==FIXTURE and env["NT1_UI"]==UI
            and sorted(env["ordinals"]())==IDS[family]
            and {i:env["NT1_ORDERS"][i] for i in IDS[family] if i in env["NT1_ORDERS"]}==
                {i:ORDER[i] for i in IDS[family] if i in ORDER})
    return env

def hardware(env,available,family):
    title,kind,version=env["select_hardware"]({"devices":{RUNTIME:available["devices"][RUNTIME]}},family)
    require(version==RUNTIME and title==MODELS[family])
    return kind

def command(env,device,scratch,family):
    cmd=env["invocation"](device,scratch,1)
    expected=["-only-testing:FairiesUITests/"+env["NT1_GROUPS"][i-1]+"/"+env["TESTS"][i-1] for i in IDS[family]]
    require(cmd[:2]==["xcodebuild","test"] and cmd[cmd.index("-sdk")+1]=="iphonesimulator"
            and cmd[cmd.index("-destination")+1]=="platform=iOS Simulator,id="+device
            and [v for v in cmd if v.startswith(("-only-testing","-skip-testing"))]==expected)
    return cmd

def observe(env,raw,family):
    heads={"Test Case '-[FairiesUITests."+env["NT1_GROUPS"][i-1]+" "+env["TESTS"][i-1]+"]' ":i for i in IDS[family]}
    cases=[]
    for row in raw.splitlines():
        if not row.strip().startswith("Test Case "):continue
        row=row.strip()
        head=next((p for p in heads if row.startswith(p)),None)
        require(head and len(cases)<2*len(heads))
        s=row[len(head):]
        status=re.fullmatch(r"(started|passed|failed)(?: \([0-9.]+ seconds?\))?\.",s)
        require(status)
        cases.append([heads[head],{"started":0,"passed":1,"failed":2}[status[1]]])
    # Forward a compact numeric failure location, never an arbitrary line or label.
    buf=io.StringIO()
    with contextlib.redirect_stdout(buf):
        traces=env["c8_progress"](raw,1)
    extras={}
    for line in buf.getvalue().splitlines():
        if not line.startswith("Retry8 trace-v1 "):continue
        attempt,i,a,z,fault,values=json.loads(line.split(" ",2)[2])
        require(attempt==1 and [a,z,fault]==traces[i][3:6])
        extras[i]=[v[1:] for v in values]
    hints=[]
    for i in sorted(traces):
        t=traces[i]
        if i in IDS[family] and t[2]==2 and [i,2] in cases:
            line=t[15][0] if t[15] else 0
            hints.append([i,t[6],t[7],line,extras.get(i,[])])
    return dict(events=cases,hints=hints,stdout=sha(raw.encode("utf8")),**observation(raw))

"""Numeric markers for the single help/rewind method. Inserted in the adapter."""
def strict_table(value):
    if type(value) is int:
        return 0 <= value <= 10_000_000
    return type(value) is list and all(strict_table(x) for x in value)


def observation(raw):
    keys = {'HT8V1':('turn',4), 'CONTROL8ST':('state',4), 'CONTROL8G':('box',10)}
    values = {key:[] for key, _ in keys.values()}
    for no,row in enumerate(raw.splitlines(),1):
        x=row.strip().split()
        if not x or x[0] not in keys:continue
        field,width=keys[x[0]]
        require(len(x)==1+width or (field=='box' and len(x)==3))
        require(all(re.fullmatch(r'-?[0-9]{1,8}',v) for v in x[1:]))
        require(len(values[field]) < {'turn':128,'state':8,'box':4}[field])
        values[field].append([no,*map(int,x[1:])])
    return values


def counters(summary,rc):
    fields=['passedTests','failedTests','skippedTests','totalTestCount']
    return [rc]+[summary[k] for k in fields]


def validate_markers(data):
    require(data['events']==[[3,0],[3,1]] and data['hints']==[] and
            data['nativeCounts']==[0,1,0,0,1] and data['exit']==0)
    require(strict_table(data['events']) and strict_table(data['nativeCounts']) and
            strict_table(data['exit']) and strict_table(data['lines']))
    require(re.fullmatch('[0-9a-f]{64}',data['native']) and re.fullmatch('[0-9a-f]{64}',data['stdout']))
    row,=data['records']
    method,start,begin,actions,end,finish,ticket=row
    require(strict_table(row[:6]) and method==3 and start<begin<end<finish<=data['lines'] and start>=1)
    require(re.fullmatch('[0-9a-f]{64}',ticket))
    require([[i,code] for _,i,code in actions]==[[i,c] for i in ORDER[3] for c in (1,2,3)])
    def ordered(series):
        return all(x<y for x,y in zip(series,series[1:]))
    require(ordered([begin]+[a[0] for a in actions]+[end]))
    turns,states,boxes=data['turn'],data['state'],data['box']
    require(strict_table(turns) and 2<=len(turns)<=128 and len(turns)%2==0)
    require(ordered([begin]+[t[0] for t in turns]+[actions[0][0]]))
    for k in range(0,len(turns),2):
        _,flag,a,n,r=turns[k]
        _,kind,b,m,s=turns[k+1]
        require(flag==0 and 1<=a<=n<=32 and n==m and 1<=b<=m and r in (0,1) and s in (0,1))
        if k: require(turns[k-1][2:4]==[a,n])
        if k==len(turns)-2:
            require(kind==2 and a==b==n and r==s)
        else:
            require(kind==1 and (b==a+1 or (b==a and (r,s)==(0,1))))
    require(strict_table(states) and len(states)==8 and len(boxes)==4)
    for k in range(2):
        cycle=states[4*k:4*k+4]
        require([r[1:3] for r in cycle]==[[k+1,t] for t in (1,2,3,4)])
        require(cycle[0][3:]==[4,1] and cycle[3][3:]==[4,1])
        require(cycle[1][3] in (2,3) and cycle[1][4] in (0,1))
        # A mere Home press is not an observed suspension.
        require(cycle[2][3:]==[2,1])
    turnpoints=[]
    for i,box in enumerate(boxes,1):
        at,step,valid,x,y,w,h,bx,by,bw,bh=box
        require(all(type(v) is int and abs(v)<=50_000_000 for v in box))
        require(step==i and valid==2 and w>0 and h>0 and bw>0 and bh>0)
        require(bx>=x-1 and by>=y-1 and bx+bw<=x+w+1 and by+bh<=y+h+1)
        turnpoints.append((bx+bw/2-x-w/2,by+bh/2-y,y+h-by-bh/2))
    # Values are rounded to 1/1000 point. XCTest also validates the unrounded frames.
    top,down,restored,up=turnpoints
    require(down[1]-top[1]>29996 and restored[1]-top[1]>29996)
    require(all(abs(down[i]-restored[i])<=3004 for i in (0,2)) and abs(up[1]-top[1])<=3004)
    loc={(a,b):at for at,a,b in actions}
    require(loc[308,2]<boxes[0][0]<loc[308,3])
    require(ordered([loc[309,3],boxes[1][0]]+[s[0] for s in states[:4]]+[boxes[2][0],loc[312,1]]))
    require(loc[312,2]<boxes[3][0]<loc[312,3])
    require(ordered([loc[321,3]]+[s[0] for s in states[4:]]+[loc[324,1]]))
    allrows=[a[0] for a in actions+turns+states+boxes]
    require(len(allrows)==len(set(allrows)))


def proof(env,raw,device,summary,details,family):
    executed=env['verify_result'](summary,details,device,RUNTIME)
    require(family=='iPhone' and executed==env['chosen']() and len(executed)==1)
    if 'devices' in details:
        require(len(details['devices'])==1 and env['matches_device'](details['devices'][0],device,RUNTIME))
    return dict(native=digest([summary,details]),records=env['nt1_parse'](raw),
                lines=len(raw.splitlines()),nativeCounts=counters(summary,0))


def run_tests(repo,temp,receipt,end):
    family=receipt["family"]
    root=temp/"inputs"
    env=stage(repo,root,family)
    def read(*args,timeout=90):
        budget=min(timeout,end-time.monotonic())
        if budget<=0:raise subprocess.TimeoutExpired(args,0)
        return subprocess.check_output(args,cwd=root,timeout=budget,stderr=subprocess.DEVNULL,text=True).strip()
    def sim(*args,timeout=90):
        return read("xcrun","simctl",*args,timeout=timeout)
    receipt["phase"]="xcode"
    require(platform.system()=="Darwin" and platform.machine()=="arm64")
    require(read("xcodebuild","-version")=="Xcode 26.6\nBuild version 17F113")
    require(read("xcrun","--sdk","iphonesimulator","--show-sdk-version").startswith("26."))
    receipt["phase"]="metal"
    try:read("xcrun","--no-cache","--sdk","iphonesimulator","metal","--version")
    except subprocess.CalledProcessError:
        read("xcodebuild","-downloadComponent","MetalToolchain",timeout=240)
        read("xcrun","--no-cache","--sdk","iphonesimulator","metal","--version")
    receipt["phase"]="model"
    before=env["available_devices"](sim)
    kind=hardware(env,before,family)
    tag="R8Neutral-"+str(uuid.uuid4())
    receipt["phase"]="create"
    device=str(uuid.UUID(sim("create",tag,kind,RUNTIME))).upper()
    require(not any(r["udid"].upper()==device for rows in before["devices"].values() for r in rows))
    env["check_created"](sim,device,tag,kind,RUNTIME)
    try:
        receipt["phase"]="boot"
        sim("bootstatus",device,"-b",timeout=360)
        env["check_created"](sim,device,tag,kind,RUNTIME,booted=True)
        receipt["phase"]="marker"
        marker="INPUT8_DISPOSABLE_SIMULATOR"
        sim("spawn",device,"launchctl","setenv",marker,device)
        require(sim("spawn",device,"launchctl","getenv",marker)==device)
        cmd=command(env,device,temp,family)
        bundle=cmd[cmd.index("-resultBundlePath")+1]
        require(not Path(bundle).exists())
        receipt["phase"]="test"
        remaining=min(end-time.monotonic()-120,29*60)
        if remaining<=60:raise subprocess.TimeoutExpired(cmd,0)
        try:
            outcome=subprocess.run(cmd,cwd=root,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,timeout=remaining)
        except subprocess.TimeoutExpired as ex:
            with contextlib.suppress(Exception):
                receipt.update(observe(env,(ex.stdout or b"").decode("utf8","replace"),family))
            raise
        raw=outcome.stdout.decode("utf8","replace")
        receipt["exit"]=outcome.returncode
        receipt.update(observe(env,raw,family))
        def report(phase):
            receipt["phase"]=phase
            return json.loads(read("xcrun","xcresulttool","get","test-results",phase,"--path",bundle))
        summary=report("summary")
        receipt["nativeCounts"]=counters(summary,outcome.returncode)
        details=report("tests")
        if outcome.returncode!=0:
            receipt["phase"]="test"
            return
        receipt["phase"]="native"
        env["verify_result"](summary,details,device,RUNTIME)
        receipt["phase"]="nt1"
        receipt.update(proof(env,raw,device,summary,details,family))
        validate_markers(receipt)
        receipt.update(phase="complete",status="passed")
    finally:
        for action in ("shutdown","delete"):
            with contextlib.suppress(Exception):
                subprocess.run(["xcrun","simctl",action,device],timeout=40,
                               stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,check=True)



def execute(ctx,family,deadline):
    data=packet(ctx,family)
    def timeout(*_):raise subprocess.TimeoutExpired('guard',0)
    original=signal.signal(signal.SIGALRM,timeout)
    try:
        allowance=deadline-time.monotonic()
        if allowance<90:raise subprocess.TimeoutExpired('guard',0)
        signal.alarm(max(1,int(allowance)))
        with tempfile.TemporaryDirectory(prefix='help1310-') as td:
            with contextlib.redirect_stdout(io.StringIO()),contextlib.redirect_stderr(io.StringIO()):
                run_tests(BASE/'neutral',Path(td).resolve(),data,deadline-60)
    except subprocess.TimeoutExpired:
        if data.get('phase')!='complete':data['status']='timeout'
    except Exception:
        if data.get('phase')!='complete':data['status']='failed'
    finally:
        signal.alarm(0)
        signal.signal(signal.SIGALRM,original)
    return data

def main():
    require(len(sys.argv)==1 and sys.platform=='darwin')
    ctx=gate(os.environ)
    require(Path(DEVELOPER).is_dir())
    os.environ['DEVELOPER_DIR']=DEVELOPER
    require(subprocess.check_output(['/usr/bin/git','rev-parse','HEAD'],text=True,timeout=10).strip()==ctx['commit'])
    started=float(CLOCK.read_text())
    require(math.isfinite(started) and 0<=time.monotonic()-started<2300)
    OUT.mkdir(mode=0o700)
    codes=[]
    for family in families(ctx['selection']):
        limit=started+2330
        data=execute(ctx,family,limit)
        body=compact(dict(receipt=data,digest=digest(data))).encode('ascii')
        require(len(body)<16000)
        with (OUT/(family+'.json')).open('xb') as stream:stream.write(body+b'\n')
        print('Help',family,data['phase'],data['status'],flush=True)
        codes.append(int(data['status']!='passed'))
    return max(codes)

if __name__=='__main__':
    try:sys.exit(main())
    except Exception:sys.exit(2)
