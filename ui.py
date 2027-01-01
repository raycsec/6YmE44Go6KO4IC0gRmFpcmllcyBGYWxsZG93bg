# Standalone EV14 module for inlining. No command-line handler, uploads, prints or ledger.
import copy,hashlib,json,os,platform,plistlib,re,signal,subprocess,tempfile,time,uuid
from pathlib import Path

_ev14_models={'iPhone':('iPhone 17 Pro',),'iPad':('iPad Pro 11-inch (M5)','iPad Pro 11-inch (M4)','iPad Pro 13-inch (M5)','iPad Pro 13-inch (M4)')}
def _ev14_need(ok):
    if not ok:raise ValueError('EV14 runner')
def _ev14_hash(data):return hashlib.sha256(data).hexdigest()
def _ev14_ms(start):return max(1,(time.monotonic_ns()-start)//1000000)
def _ev14_pack(row):return json.dumps(row,sort_keys=True,separators=(',',':'),allow_nan=False).encode()
def _ev14_id(name):
    _ev14_need(type(name)is str and re.fullmatch(r'test[A-Za-z0-9_]{0,120}(?<!\d)[1-9][0-9]{2}',name))
    return int(name[-3:])
def _ev14_requests(family,groups):
    kinds=list(_ev14_models) if family=='both' else [family]
    data=groups if type(groups)is dict else {k:groups for k in kinds}
    _ev14_need(set(data)==set(kinds) and set(kinds)<=set(_ev14_models))
    result={}
    for k in kinds:
        values=data[k]
        _ev14_need(isinstance(values,(list,tuple)) and values)
        rows=[[x]for x in values] if type(values[0])is str else values
        _ev14_need(all(isinstance(r,(list,tuple)) and r for r in rows))
        ids=[_ev14_id(x) for r in rows for x in r]
        _ev14_need(len(ids)==len(set(ids)))
        result[k]=[list(r)for r in rows]
    return result

def _ev14_blank(family,names):
    return dict(family=family,methods=[_ev14_id(x) for x in names],events=[],eventLines=[],tests=[],failures=[],
                counts=[],nativeCounts=[],cases=[],native='',exit=-1,timeout=False,elapsed=0,lines=0,log='',
                duplicates=0,invalid=False,fault=0)

def _ev14_observe(row,names,raw):
    """Preserve the first complete, method-bound replay only. A repeated individual row is an error."""
    allowed={x:_ev14_id(x)for x in names}
    case=re.compile(rb"Test Case '-\[(?:FairiesUITests\.)?EV14Tests (test[A-Za-z0-9_]+)\]' (started|passed|failed|skipped)(?: \(([0-9]{1,6}(?:\.[0-9]{1,9})?) seconds?\))?\.")
    event=re.compile(rb'FF24 ([1-5])((?: (?:0|[1-9][0-9]{0,8})){15})')
    tally=re.compile(rb'Executed (\d{1,5}) tests?, with (?:(\d{1,5}) tests? skipped and )?(\d{1,5}) failures?(?: \(\d{1,5} unexpected\))?(?: in |$)')
    seen={};sessions=set();active=0;block=None
    def flush(done):
        nonlocal active,block
        if not active:return
        tests,records,errors=block
        sig=([v[1:]for v in tests],[v[1]for v in records],[v[1:]for v in errors])
        if active in seen:
            if done and records and seen[active]==sig:row['duplicates']+=1
            else:row['invalid']=True
        else:
            seen[active]=sig
            row['tests'].extend(tests)
            row['failures'].extend(errors)
            for line,fields in records:
                row['eventLines'].append(line);row['events'].append(fields)
            if records:
                token=records[0][1][0]
                if token in sessions:row['invalid']=True
                sessions.add(token)
        active=0;block=None
    row['log']=_ev14_hash(raw)
    for i,full in enumerate(raw.splitlines(),1):
        row['lines']=i
        s=full.strip()
        if s.startswith(b'Test Case '):
            m=case.fullmatch(s)
            n=allowed.get(m[1].decode('ascii')) if m else None
            if not n:
                flush(False);row['invalid']=True;continue
            phase=(b'started',b'passed',b'failed',b'skipped').index(m[2])
            ms=round(float(m[3])*1000) if m[3] else 0
            if not phase:
                if active:flush(False);row['invalid']=True
                active=n;block=([[i,n,0,0]],[],[])
            elif n!=active:row['invalid']=True
            else:
                block[0].append([i,n,phase,ms])
                flush(True)
        elif s.startswith(b'FF24 ') or s==b'FF24':
            m=event.fullmatch(s)
            if not m or not active or len(block[1])>=64:
                row['invalid']=True;continue
            values=[int(m[1]),*map(int,m[2].split())]
            records=block[1]
            if not valid_sample(values) or values[0]+910!=active or values[1]!=len(records)+1:
                row['invalid']=True
            records.append([i,values])
        elif s.startswith(b'Executed '):
            m=tally.match(s)
            if m:
                total,skip,fail=(int(x or 0) for x in m.groups())
                counts=[total-skip-fail,fail,skip,total]
                if min(counts)<0:row['invalid']=True
                elif counts not in row['counts']:row['counts'].append(counts)
        elif any(k in s for k in (b'error:',b'XCTFail',b'XCTAssert',b'threw error ',b'caught error:')):
            src=re.search(rb'\.swift:([1-9][0-9]{0,5}):',s)
            (block[2] if active else row['failures']).append([i,active,int(src[1]) if src else 0])
    flush(False)

def _ev14_native(row,names,summary,details,device,runtime):
    """Bind the device and all actual native cases. Truncated groups retain their real subset."""
    version=runtime.split('.iOS-',1)[1].replace('-','.')
    entry,=summary['devicesAndConfigurations']
    machine=entry['device']
    _ev14_need(machine['platform']=='iOS Simulator' and machine['deviceId'].upper()==device and
               (machine['osVersion']==version or machine['osVersion'].startswith(version+'.')))
    if 'devices' in details:
        item,=details['devices']
        _ev14_need(item['deviceId'].upper()==device and item['platform']=='iOS Simulator' and item['osVersion']==machine['osVersion'])
    keys=('passedTests','failedTests','skippedTests')
    nums=[summary[k] for k in (*keys,'totalTestCount')]
    _ev14_need(all(type(n)is int and 0<=n<=len(names)for n in nums) and sum(nums[:3])==nums[3])
    _ev14_need(_ev14_pack([entry[k]for k in keys])==_ev14_pack(nums[:3]))
    _ev14_need(type(entry.get('expectedFailures'))is int and entry['expectedFailures']==0 and
               _ev14_pack(summary.get('expectedFailures',0))==b'0')
    found=[]
    def visit(node):
        if node.get('nodeType')=='Test Case':
            owner,_,name=node['name'].rpartition('/')
            _ev14_need(not owner or owner.rsplit('/',1)[-1].split('.')[-1]=='EV14Tests')
            name=name.removesuffix('()')
            _ev14_need(name in names)
            found.append([_ev14_id(name),('Passed','Failed','Skipped').index(node['result'])+1])
        _ev14_need(node.get('result')!='Expected Failure')
        if not nums[1] and (node.get('nodeType')=='Failure Message' or node.get('result')=='Failed'):row['invalid']=True
        for child in node.get('children',[]):visit(child)
    for test in details['testNodes']:visit(test)
    _ev14_need(len(set(n for n,_ in found))==len(found)==nums[3] and [sum(v==phase for _,v in found)for phase in (1,2,3)]==nums[:3])
    row.update(nativeCounts=nums,cases=found,native=_ev14_hash(_ev14_pack([summary,details])))
    for obj in (summary,entry,details):
        if any(obj.get(k)for k in ('errors','crashes','testErrors')) or (not nums[1] and (obj.get('testFailures') or obj.get('failures'))):
            row['invalid']=True
    completed=[[n,s] for _,n,s,_ in row['tests']if s]
    if (sorted(found)!=sorted(completed) or summary['result']!=('Failed'if nums[1] else 'Passed') or
            (not row['timeout'] and row['exit']!=(65 if nums[1] else 0)) or any(t!=nums for t in row['counts'])):
        row['invalid']=True

def _ev14_plan(folder,read,first=False):
    """Single enabled plan, no skip filter. Bind both binaries and plists, not just the plan."""
    products=folder/'DerivedData/Build/Products'
    path,=products.glob('*.xctestrun')
    _ev14_need(path.resolve()==path and path.stat().st_nlink==1 and 0<path.stat().st_size<4194304)
    raw=path.read_bytes();plan=plistlib.loads(raw)
    version=str(plan['__xctestrun_metadata__']['FormatVersion'])
    target='FairiesUITests'
    if version=='1':
        _ev14_need(set(plan)-{'__xctestrun_metadata__','CodeCoverageBuildableInfos','ContainerInfo'}=={target})
        test=plan[target]
    else:
        conf,=plan['TestConfigurations']
        test,=conf['TestTargets']
        _ev14_need(version=='2' and target not in plan and conf.get('IsEnabled',True)is True and test['BlueprintName']==target)
    _ev14_need(test.get('BlueprintName',target)==target and test.get('IsEnabled',True)is True and
               test['IsUITestBundle']is True and not test.get('OnlyTestIdentifiers') and not test.get('SkipTestIdentifiers'))
    debug=products/'Debug-iphonesimulator'
    app=debug/'Fairies.app'
    plugin=debug/'FairiesUITests-Runner.app/PlugIns/FairiesUITests.xctest'
    hashes={path.name:_ev14_hash(raw)}
    for f in (app/'Info.plist',app/'Fairies',plugin/'Info.plist',plugin/target):
        _ev14_need(f.resolve()==f and f.is_file() and f.stat().st_size>0)
        if first and f.suffix!='.plist':_ev14_need(read('/usr/bin/lipo','-archs',str(f))=='arm64')
        h=hashlib.sha256()
        with f.open('rb')as stream:
            for chunk in iter(lambda:stream.read(1048576),b''):h.update(chunk)
        hashes[f.relative_to(products).as_posix()]=h.hexdigest()
    cfg=plistlib.loads((app/'Info.plist').read_bytes())
    _ev14_need(cfg['CFBundleIdentifier']=='local.fairies.reader' and cfg['CFBundleSupportedPlatforms']==['iPhoneSimulator'])
    return path,hashes[path.name],_ev14_hash(_ev14_pack(hashes))

def _ev14_command(argv,cwd,env,seconds):
    """A deadline kills only the process group we created. Its output is read once, including timeout prefixes."""
    _ev14_need(seconds>=1)
    started=time.monotonic_ns()
    timeout=False
    with tempfile.TemporaryFile(dir=cwd.parent) as output:
        with subprocess.Popen(argv,cwd=cwd,env=env,stdin=subprocess.DEVNULL,stdout=output,
                              stderr=subprocess.STDOUT,start_new_session=True) as child:
            try:child.wait(timeout=seconds)
            except subprocess.TimeoutExpired:
                timeout=True
                try:os.killpg(child.pid,signal.SIGKILL)
                except ProcessLookupError:pass
                child.wait(timeout=12)
        elapsed=_ev14_ms(started)
        output.seek(0)
        return child.returncode,timeout,elapsed,output.read(67108865)

def _ev14_select(before,family):
    choices=[]
    for runtime,items in before['devices'].items():
        if not re.fullmatch(r'com\.apple\.CoreSimulator\.SimRuntime\.iOS-26(?:-\d+)+',runtime):continue
        for item in items:
            name=item['name'];kind=item.get('deviceTypeIdentifier','')
            if item.get('isAvailable')is True and name in _ev14_models[family] and re.fullmatch(
                    r'com\.apple\.CoreSimulator\.SimDeviceType\.'+family+r'[A-Za-z0-9.-]+',kind):
                choices.append((tuple(map(int,re.findall(r'\d+',runtime))),-_ev14_models[family].index(name),name,kind,runtime))
    return max(choices)[2:]

def _ev14_owner(sim,key,tag,kind,runtime):
    inv=json.loads(sim('list','devices','-j',seconds=120))['devices']
    (ver,item),=[(v,x)for v,items in inv.items()for x in items if x['udid'].upper()==key]
    _ev14_need(ver==runtime and item['name']==tag and item['deviceTypeIdentifier']==kind and item['isAvailable']is True)
    return item['state']

def _ev14_group(family,names,project,tmp,idx,bound,key,runtime,read,env,timeout):
    row=_ev14_blank(family,names)
    result=tmp/('Group'+str(idx)+'.xcresult')
    try:
        row['fault']=4
        _ev14_need(not result.exists() and _ev14_plan(tmp,read)==bound)
        args=['xcodebuild','test-without-building','-xctestrun',str(bound[0]),'-destination',
              'platform=iOS Simulator,id='+key,'-destination-timeout','300','-parallel-testing-enabled','NO',
              *['-only-testing:FairiesUITests/EV14Tests/'+name for name in names],'-resultBundlePath',str(result)]
        row['fault']=7
        row['exit'],row['timeout'],row['elapsed'],raw=_ev14_command(args,project,env,timeout)
        row['invalid']=len(raw)>67108864
        _ev14_observe(row,names,raw)
        row['fault']=8
        def xc(kind):
            return json.loads(read('xcrun','xcresulttool','get','test-results',kind,'--path',str(result),seconds=100))
        _ev14_need(result.is_dir() and result.resolve()==result)
        summary,details=xc('summary'),xc('tests')
        row['fault']=9
        _ev14_native(row,names,summary,details,key,runtime)
        row['fault']=0
    except Exception:pass
    try:_ev14_need(_ev14_plan(tmp,read)==bound)
    except Exception:row.update(invalid=True,fault=4)
    return row

def run(project,family,groups,*,budget=5400,build_limit=1800,group_limit=720,emit=None):
    """Use a pre-approved neutral checkout only. Return evidence, never an eligibility or progress decision."""
    targets=_ev14_requests(family,groups)
    _ev14_need(all(type(n)is int and 0<n<=21600 for n in [budget,build_limit,group_limit]))
    _ev14_need(emit is None or callable(emit))
    doc=dict(xcode='',sdk='',plan='',product='',buildCode=-1,buildMS=0,buildTimeout=False,failLines=[],
             devices=[],groups=[],elapsed=0,fault=1)
    start=time.monotonic_ns()
    end=time.monotonic()+budget
    def limit(n,reserve=0):
        available=min(n,end-time.monotonic()-reserve)
        if available<1:raise subprocess.TimeoutExpired('deadline',0)
        return available
    try:
        _ev14_need(platform.system()=='Darwin' and platform.machine()=='arm64' and os.environ.get('RUNNER_ARCH')=='ARM64'
                   and os.environ.get('RUNNER_OS')=='macOS')
        source=Path(project).resolve(strict=True)
        _ev14_need(not Path(project).is_symlink() and source.is_dir())
        versions=[]
        for x in Path('/Applications').glob('Xcode*.app'):
            v=re.fullmatch(r'Xcode[_-](26(?:\.\d+){0,2})\.app',x.name)
            if v and (x/'Contents/Developer/usr/bin/xcodebuild').is_file():
                versions.append((tuple(map(int,v[1].split('.'))),str(x/'Contents/Developer')))
        env=os.environ.copy()
        if versions:env['DEVELOPER_DIR']=max(versions)[1]
        with tempfile.TemporaryDirectory(prefix='EV14-')as td:
            tmp=Path(td).resolve()
            dest=tmp/'neutral'
            _ev14_need(not tmp.is_relative_to(source))
            for p in source.rglob('*'):
                _ev14_need(p.resolve()==p and not p.is_symlink())
                if p.is_dir():continue
                _ev14_need(p.is_file() and 0<p.stat().st_size<2000000)
                dst=dest/p.relative_to(source)
                dst.parent.mkdir(parents=True,exist_ok=True)
                raw=p.read_bytes()
                with dst.open('xb')as f:f.write(raw)
                _ev14_need(dst.read_bytes()==raw)
            ui=(dest/'Tests/FairiesUITests.swift').read_text('utf8')
            declared=re.findall(r'\bfunc\s+(test[A-Za-z0-9_]+)\s*\(',ui)
            _ev14_need('EV14Tests' in ui and all(declared.count(name)==1 for rows in targets.values()for names in rows for name in names))
            reserve=0
            def read(*args,seconds=100):
                proc=subprocess.run(args,env=env,cwd=tmp,stdin=subprocess.DEVNULL,stdout=subprocess.PIPE,
                       stderr=subprocess.STDOUT,timeout=limit(seconds,reserve),check=True)
                return proc.stdout.decode('utf8','replace').strip()
            def sim(*args,seconds=180):return read('xcrun','simctl',*args,seconds=seconds)
            doc['xcode']=re.search(r'(?m)^Xcode (26(?:\.\d+){0,2})$',read('xcodebuild','-version'))[1]
            sdk=read('xcrun','--sdk','iphonesimulator','--show-sdk-version')
            _ev14_need(re.fullmatch(r'26(?:\.\d+){0,2}',sdk))
            doc['sdk']=sdk
            probe=('xcrun','--no-cache','--sdk','iphonesimulator','metal','--version')
            try:read(*probe)
            except subprocess.CalledProcessError as e:
                _ev14_need(any(s in (e.stdout or b'').lower()for s in
                    (b'missing metal toolchain',b'unable to find utility "metal"',b"unable to find utility 'metal'",b'metal toolchain is not installed')))
                try:read('xcodebuild','-downloadComponent','metalToolchain',seconds=600)
                except subprocess.CalledProcessError:pass
                read(*probe)
            doc['fault']=0
            bound=None
            built=False
            used=set()
            for fam,batches in targets.items():
                d=dict(family=fam,model='',runtime='',device='',bootMS=0,clean=False,fault=2)
                doc['devices'].append(d)
                owner=None
                reserve=110
                try:
                    try:before=json.loads(sim('list','devices','available','-j',seconds=240))
                    except subprocess.TimeoutExpired:before=json.loads(sim('list','devices','available','-j',seconds=360))
                    model,kind,runtime=_ev14_select(before,fam)
                    d.update(model=model,runtime=runtime)
                    tag='EV14-'+str(uuid.uuid4())
                    key=str(uuid.UUID(sim('create',tag,kind,runtime))).upper()
                    _ev14_need(key not in used and not any(i['udid'].upper()==key for v in before['devices'].values()for i in v))
                    used.add(key);d['device']=_ev14_hash(key.encode())
                    owner=(key,tag,kind,runtime)
                    _ev14_need(_ev14_owner(sim,*owner)=='Shutdown')
                    if bound is None:
                        d['fault']=3
                        _ev14_need(not built)
                        built=True
                        args=['xcodebuild','build-for-testing','-project','Fairies.xcodeproj','-scheme','FairiesChecks',
                              '-configuration','Debug','-sdk','iphonesimulator','-destination','platform=iOS Simulator,id='+key,
                              '-destination-timeout','420','-parallel-testing-enabled','NO','-disableAutomaticPackageResolution',
                              '-skipPackageUpdates','-derivedDataPath',str(tmp/'DerivedData'),'-resultBundlePath',str(tmp/'Build.xcresult'),
                              '-jobs','3','COPY_PHASE_STRIP=NO','STRIP_INSTALLED_PRODUCT=NO','COMPILER_INDEX_STORE_ENABLE=NO',
                              'ARCHS=arm64','ONLY_ACTIVE_ARCH=YES']
                        doc['buildCode'],doc['buildTimeout'],doc['buildMS'],raw=_ev14_command(args,dest,env,limit(build_limit,150))
                        if doc['buildCode'] or doc['buildTimeout']:
                            doc['failLines']=[int(n)for n in re.findall(rb'\.swift:(\d{1,6}):\d+: error:',raw)[:12]]
                            raise ValueError('build')
                        d['fault']=4
                        bound=_ev14_plan(tmp,read,True)
                        doc.update(plan=bound[1],product=bound[2])
                    d['fault']=5
                    began=time.monotonic_ns()
                    try:sim('bootstatus',key,'-b',seconds=limit(780,130))
                    finally:d['bootMS']=_ev14_ms(began)
                    for names in batches:
                        d['fault']=6
                        _ev14_need(_ev14_owner(sim,*owner)=='Booted')
                        d['fault']=11
                        seconds=limit(group_limit,120)
                        row=_ev14_group(fam,names,dest,tmp,len(doc['groups']),bound,key,runtime,read,env,seconds)
                        doc['groups'].append(row)
                        if emit is not None:
                            try:emit(copy.deepcopy(row))
                            except Exception:doc['fault']=12
                        if row['fault']==4:
                            d['fault']=4
                            break
                    else:d['fault']=0
                except subprocess.TimeoutExpired:
                    if end-time.monotonic()<=reserve+1:d['fault']=11
                except Exception:pass
                finally:
                    reserve=0
                    if owner is not None:
                        try:
                            if _ev14_owner(sim,*owner)!='Shutdown':sim('shutdown',key,seconds=45)
                            _ev14_need(_ev14_owner(sim,*owner)=='Shutdown')
                            sim('delete',key,seconds=45)
                            d['clean']=True
                        except Exception:d['fault']=d['fault'] or 10
                if d['fault']:doc['fault']=doc['fault'] or d['fault']
                if (built and bound is None) or d['fault'] in (4,11):break
    except Exception:doc['fault']=doc['fault'] or 1
    doc['elapsed']=_ev14_ms(start)
    return doc


from collections import Counter
import re
_MODELS = {'iPhone': ('iPhone 17 Pro',),
           'iPad': ('iPad Pro 11-inch (M5)', 'iPad Pro 11-inch (M4)',
                    'iPad Pro 13-inch (M5)', 'iPad Pro 13-inch (M4)')}

_DOC = 'xcode sdk plan product buildCode buildMS buildTimeout failLines devices groups elapsed fault'

_DEVICE = 'family model runtime device bootMS clean fault'

_GROUP = ('family methods events eventLines tests failures counts nativeCounts cases native '
          'exit timeout elapsed lines log duplicates invalid fault')

def _need(ok, why):
    if not ok:
        raise ValueError('EV14 receiver: ' + why)

def _integer(n, low=0, high=2**31-1):
    return type(n) is int and low <= n <= high

def _fields(obj, keys):
    _need(type(obj) is dict and set(obj) == set(keys.split()), 'unexpected fields')

def _digest(s):
    return type(s) is str and re.fullmatch('[0-9a-f]{64}', s) is not None and len(set(s)) > 1

def _list(v, n):
    return type(v) is list and len(v) == n and all(type(i) is int for i in v)

def _devices(doc, schedule):
    _fields(doc, _DOC)
    _need(type(doc['groups']) is list and type(doc['devices']) is list and
          _integer(doc['elapsed']) and _integer(doc['buildMS']) and _integer(doc['buildCode'], -255, 255)
          and type(doc['buildTimeout']) is bool and _integer(doc['fault'], 0, 12)
          and type(doc['failLines']) is list and len(doc['failLines']) <= 12
          and all(_integer(n, 0, 999999) for n in doc['failLines']), 'runtime')
    _need(all(type(doc[k]) is str for k in ('xcode','sdk','plan','product')), 'runtime identity')
    ready = (doc['fault'] != 1 and doc['buildCode'] == 0 and not doc['buildTimeout'] and not doc['failLines']
             and 0 < doc['buildMS'] <= doc['elapsed'] and _digest(doc['plan']) and _digest(doc['product'])
             and doc['plan'] != doc['product'] and all(re.fullmatch(r'26(?:\.\d+){0,2}', doc[k])
                                                    for k in ('xcode','sdk')))
    usable, devices, hashes = {}, {}, set()
    for i, d in enumerate(doc['devices']):
        _fields(d, _DEVICE)
        f = d['family']
        _need(i < len(schedule) and f == list(schedule)[i] and _integer(d['bootMS'])
              and type(d['clean']) is bool and _integer(d['fault'], 0, 12)
              and all(type(d[k]) is str for k in ('model','runtime','device')), 'device order')
        _need(not d['device'] or d['device'] not in hashes, 'device reused')
        hashes.add(d['device'])
        devices[f] = d
        usable[f] = (ready and d['clean'] and d['fault'] in (0, 6, 11, 12)
                     and 0 < d['bootMS'] <= doc['elapsed'] and _digest(d['device'])
                     and d['model'] in _MODELS[f] and bool(re.fullmatch(
                        r'com\.apple\.CoreSimulator\.SimRuntime\.iOS-26(?:-\d+)+', d['runtime'])))
    first = next((d['fault'] for d in devices.values() if d['fault']), 0)
    if doc['fault'] != first:
        usable = dict.fromkeys(devices, False)
    return devices, usable

def _split(g, methods):
    """Recover strict XCTest windows without assuming method execution order."""
    nlines = g['lines']
    ids = {m['method'] for m in methods}
    _need(len(g['eventLines']) == len(g['events']) and len(g['tests']) <= 2*len(ids), 'line cardinality')
    used = set()
    for lines in ([x[0] for x in g['tests']], g['eventLines'], [x[0] for x in g['failures']]):
        previous = 0
        for line in lines:
            _need(_integer(line, previous+1, nlines) and line not in used, 'overlapping log records')
            used.add(line)
            previous = line
    parsed, active = {}, None
    for line, n, phase, ms in g['tests']:
        _need(n in ids and _integer(ms), 'foreign method')
        if phase == 0:
            _need(active is None and n not in parsed and ms == 0, 'duplicate or overlapping start')
            active = n
            parsed[n] = dict(start=line, end=0, terminal=0, traces=[], lines=[], faults=[])
        else:
            _need(phase in (1, 2, 3) and n == active, 'orphan XCTest terminal')
            parsed[n].update(end=line, terminal=phase)
            active = None

    def inside(s, line):
        return s['start'] < line and (not s['end'] or line < s['end'])

    for line, event in zip(g['eventLines'], g['events']):
        _need(valid_sample(event) and event[0]+910 in parsed, 'event fields')
        test = parsed[event[0]+910]
        _need(inside(test, line), 'event outside method')
        test['traces'].append(event)
        test['lines'].append(line)
    for line, n, src in g['failures']:
        _need(_integer(src, 0, 999999) and n in parsed and inside(parsed[n], line), 'unattributed failure')
        parsed[n]['faults'].append(src)
    # A replay is only coalesced for a complete method with at least one event.
    block_lengths = [2 + len(s['lines']) + len(s['faults']) for s in parsed.values()
                     if s['end'] and s['lines']]
    if g['duplicates']:
        _need(block_lengths and len(used) + len(g['counts']) + min(block_lengths)*g['duplicates'] <= nlines,
              'impossible duplicate count')
    return parsed

def _native(g, tests):
    if g['timeout'] or g['invalid'] or g['fault']:
        return 'timeout' if g['timeout'] else 'invalid' if g['invalid'] else 'group_fault'
    if not (_digest(g['native']) and _digest(g['log']) and g['lines'] and g['elapsed']):
        return 'missing_native' if not g['native'] else 'incomplete_group'
    terminal = {n:s['terminal'] for n,s in tests.items() if s['terminal']}
    cases = g['cases']
    counts = [sum(s == phase for s in terminal.values()) for phase in (1, 2, 3)] + [len(terminal)]
    if not (_list(g['nativeCounts'], 4) and g['nativeCounts'] == counts
            and len(cases) == len(terminal) and all(_list(c, 2) for c in cases) and dict(cases) == terminal
            and (not g['counts'] or len(g['counts']) == 1 and _list(g['counts'][0], 4) and g['counts'][0] == counts)
            and g['exit'] == (65 if counts[1] else 0)):
        return 'native_conflict'
    return ''

def _bind_groups(doc, schedule, devices):
    batches, offset = {}, Counter()
    nonces, native_ids, logs = Counter(), Counter(), Counter()
    index = 0
    for g in doc['groups']:
        _fields(g, _GROUP)
        f = g['family']
        _need(type(f) is str and f in devices and list(schedule).index(f) >= index, 'group device')
        index = list(schedule).index(f)
        pos = offset[f]
        _need(pos < len(schedule[f]), 'extra group')
        methods = schedule[f][pos]
        ids = [m['method'] for m in methods]
        _need(_list(g['methods'], len(ids)) and g['methods'] == ids, 'group method order')
        _need(type(g['timeout']) is bool and type(g['invalid']) is bool and
              _integer(g['exit'], -255, 255) and _integer(g['lines'], 0, 67108865)
              and _integer(g['duplicates'], 0, g['lines']) and _integer(g['elapsed'], 0, doc['elapsed'])
              and _integer(g['fault'], 0, 12) and type(g['native']) is str and type(g['log']) is str
              and all(type(g[k]) is list for k in ('tests','events','eventLines','failures','cases','counts','nativeCounts'))
              and all(_list(x,4) for x in g['tests']) and all(_list(x,3) for x in g['failures']), 'group shape')
        offset[f] += 1
        if g['native']:
            native_ids[g['native']] += 1
        if g['log']:
            logs[g['log']] += 1
        for row in g['events']:
            if valid_sample(row) and row[1] == 1:
                nonces[row[0]] += 1
        batches[f, pos] = g
    return batches, nonces, native_ids, logs


"""FF24 completion refers to numeric diagnostics, never feature or ledger credit."""
IDS = (911, 912, 913, 914, 915)
PHASES = set(range(9)) | set(range(12,17)) | set(range(22,27))

def valid_sample(r):
    return (type(r) is list and len(r) == 16 and all(type(x) is int and x>=0 for x in r)
            and 1<=r[0]<=5 and 1<=r[1]<=64 and r[2]<=3600000 and r[3] in PHASES
            and (r[0]==5 or r[3]<=8) and r[4]<=999 and r[5]<=8191
            and max(r[6:10])<=50000 and max(r[10:12])<=999 and max(r[12:14])<=255
            and r[14]<=999 and r[15]<=511)

def trace_ok(n, rows):
    if not rows or any(not valid_sample(r) or r[0] != n-910 or r[1] != i+1 or
                       (i>0 and r[2]<rows[i-1][2]) for i,r in enumerate(rows)):
        return False
    phases = [r[3] for r in rows]
    if phases[0] != 0 or phases[-1] != 7 or phases.count(7) != 1 or phases.count(0)!=1:
        return False
    # An unsafe target can stop a method without attempting an arbitrary coordinate.
    if 8 in phases or phases[1:2] != [1]:
        return False
    pos = 2
    for base in ((0,10,20) if n==915 else (0,)):
        start = pos
        while phases[pos] == base+2:
            pos += 1
        if not 2<=pos-start<=5 or phases[pos:pos+2] != [base+3,base+4]:
            return False
        tap = rows[pos]
        if tap[4]!=1 or tap[5]&105!=105 or tap[5]&1024 or tap[11] or rows[pos-1][4:]!=tap[4:]:
            return False
        if rows[pos+1][4:] != [1,tap[5]|1024]+tap[6:]:
            return False
        pos += 2
        start = pos
        while phases[pos] == base+5:
            if not rows[pos][5]&1024:
                return False
            pos += 1
        if not 1<=pos-start<=5 or phases[pos]!=base+6 or rows[pos][4:]!=rows[pos-1][4:]:
            return False
        pos += 1
    return pos == len(phases)-1 and rows[-1][4:]==rows[-2][4:]

def details(n, rows):
    """Separate AX response, coordinate dispatch, hit testing, handlers and destination."""
    controls = []
    for i in range(3 if n==915 else 1):
        group = [r for r in rows if 10*i+2<=r[3]<=10*i+6]
        pre = [r for r in group if r[3]%10 in (2,3)]
        final = [r for r in group if r[3]%10==6]
        before = pre[-1] if pre else None
        fresh = [r for r in group if r[3]%10 in (5,6) and r[5]&2048]
        after = fresh[-1] if fresh else None
        flags = before[5] if before else 0
        controls.append(dict(
            index=i+1, flags=flags, axHit=bool(flags&4) if before else None,
            readyCount=before[4] if before else None, frame=before[6:10] if before else None,
            attempting=any(r[3]%10==3 for r in group), returned=any(r[3]%10==4 for r in group),
            touchDelta=after[14]-before[14] if before and after and flags&2048 and after[5]&2048 else None,
            actionDelta=after[15]&~before[15] if before and after and flags&2048 and after[5]&2048 else None,
            app=after[12:16] if after and after[5]&2048 else None,
            transitioned=bool(final[0][5]&4096) if len(final)==1 else None))
    return controls

def diagnostic(doc):
    schedule = {'iPhone': [[{'method':n} for n in IDS]]}
    devices, usable = _devices(doc, schedule)
    batches, _, _, _ = _bind_groups(doc, schedule, devices)
    g = batches.get(('iPhone',0))
    tests, reason = {}, 'missing_group'
    if g:
        try:
            tests = _split(g,schedule['iPhone'][0])
            reason = _native(g,tests)
        except ValueError:
            reason = 'invalid_trace'
        if not usable.get('iPhone') or doc['fault']:
            reason = 'build_or_device'
    out=[]
    for n in IDS:
        test=tests.get(n,{})
        traces=test.get('traces',[])
        phase=test.get('terminal',0)
        complete = not reason and phase==1 and not test['faults'] and trace_ok(n,traces)
        out.append(dict(method=n, native=phase, samples=len(traces), reason=reason,
                        complete=bool(complete), stage=traces[-1][3] if traces else -1,
                        safeStop=any(r[3]==8 for r in traces),
                        milliseconds=traces[-1][2] if traces else 0, controls=details(n,traces)))
    return out

def all_pass(doc):
    """The workflow exit status distinguishes complete observations from incomplete ones."""
    try:
        return (not doc['fault'] and not doc['failLines'] and len(doc['groups'])==1
                and len(doc['devices'])==1 and doc['devices'][0]['clean']
                and all(not any((g['exit'],g['invalid'],g['fault'],g['timeout'],g['failures']))
                        and g['nativeCounts']==[5,0,0,5] for g in doc['groups'])
                and all(test['complete'] for test in diagnostic(doc)))
    except (ValueError, TypeError, KeyError, IndexError):
        return False


# This source is concatenated to the audited, standalone simulator runner.
import base64
import zlib

def _payload():
    directory = Path(__file__).resolve().parent
    require = _ev14_need
    digest = _ev14_hash
    env = os.environ
    descriptor = (directory / "ui.json").read_bytes()
    require(digest(descriptor) == "7ec11074cfee02d7a6a4422eb7d02bdbc96093c33f126e26a800ab41a50a248a")
    plan = json.loads(descriptor)
    require(env["GITHUB_EVENT_NAME"] == 'push' and env["GITHUB_RUN_ATTEMPT"] == '1')
    require(env["GITHUB_REF"] == 'refs/heads/' + plan['branch'])
    require(env["GITHUB_JOB"] == "events" and re.fullmatch('[0-9a-f]{40}', env["GITHUB_SHA"]))
    require(env['RUNNER_OS'] == 'macOS' and env['RUNNER_ARCH'] == 'ARM64')
    require(digest(Path(__file__).read_bytes()) == env['APPROVED_DRIVER'])
    neutral = directory / "neutral"
    require(not neutral.is_symlink() and neutral.is_dir())
    source = {p.relative_to(neutral).as_posix(): digest(p.read_bytes())
              for p in neutral.rglob('*') if p.is_file() and not p.is_symlink()}
    require(source == plan['files'] and len(source) == 115)
    request = plan['groups']
    flags = "both" if len(request) == 2 else next(iter(request))
    def step(row):
        # No names, paths, image or audio data are included in diagnostics.
        print("EVPHASE", 1 if row['family'] == "iPhone" else 2, *row['methods'],
              "/", row['elapsed'], row['fault'], len(row['tests']), len(row['events']), flush=True)
    doc = run(neutral, flags, request, budget=plan['budget'], build_limit=900, group_limit=plan['groupLimit'], emit=step)
    passed = not doc['fault'] and doc['buildCode'] == 0 and not doc['buildTimeout']
    passed = passed and len(doc['devices']) == len(request) and all(d['clean'] and not d['fault'] for d in doc['devices'])
    expect = [(family, [_ev14_id(m) for m in group]) for family in _ev14_models for group in request.get(family, ())]
    passed = passed and [(g['family'], g['methods']) for g in doc['groups']] == expect
    for g in doc['groups']:
        n = len(g['methods'])
        passed = passed and not any((g['exit'], g['invalid'], g['fault'], g['timeout'], g['failures']))
        passed = passed and g['nativeCounts'] == [n,0,0,n] and bool(g['events'])
    passed = passed and all_pass(doc)
    raw = _ev14_pack(doc)
    require(0 < len(raw) < 4000000)
    payload = base64.b64encode(zlib.compress(raw, 8)).decode('ascii')
    chunks = [payload[i:i+2400] for i in range(0,len(payload),2400)]
    require(0 < len(chunks) <= 450)
    evidence = dict(schema=1, app=plan['app'], version=plan['version'], build=plan['build'],
        branch=plan['branch'], commit=env['GITHUB_SHA'], attempt=1,
        run=int(env['GITHUB_RUN_ID']), driver=env['APPROVED_DRIVER'], config=digest(descriptor),
        size=len(raw), body=digest(raw), count=len(chunks), complete=bool(passed))
    envelope = dict(receipt=evidence, digest=digest(_ev14_pack(evidence)))
    for i, chunk in enumerate(chunks):
        print('EVDOC', i, chunk, flush=True)
    print('ARMRECEIPT', _ev14_pack(envelope).decode("ascii"), flush=True)
    return 0 if passed else 1

if __name__ == "__main__":
    try:
        exit_status = _payload()
    except Exception:
        print("EV14 runner rejected configuration or output", flush=True)
        exit_status = 2
    raise SystemExit(exit_status)
