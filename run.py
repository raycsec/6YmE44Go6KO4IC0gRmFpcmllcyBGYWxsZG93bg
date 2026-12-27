"""One isolated CPU comparison. No model execution outside the temporary worker."""
from __future__ import annotations
import concurrent.futures
import hashlib
import json
import math
import os
from pathlib import Path
import platform
import re
import shutil
import statistics
import struct
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request
from urllib.parse import urlparse

ROOT=Path(__file__).resolve().parent
MODEL_URL="https://huggingface.co/tinytrashlabs/Qwen3-TTS-0.6B-Base-ANE/resolve/551e82a5618b4804a51559bc508fece40d63b6a7/"
QWEN_URL="https://huggingface.co/Qwen/Qwen3-TTS-12Hz-0.6B-Base/resolve/5d83992436eae1d760afd27aff78a71d676296fc/model.safetensors"
OFFICIAL="180b3b10eb1c9f1b4db7806d5475bae3071c0243c299d49926bab1da3b6946f6"
CANDIDATE="b99e21e64c60ef47ce419337cb420cc49a4f92226778864114ad757020f6e06c"
PREDICTOR="coreml/cp_ane.mlmodelc/weights/weight.bin"
BASE={
    "LICENSE":(11358,"cfc7749b96f63bd31c3c42b5c471bf756814053e847c10f3eb003417bc523d30"),
    "README.md":(3982,"9577778923381672fc3d1082b91867ee2e6ab6723321d4e72eda85ffde502b6b"),
    PREDICTOR:(278996160,"c2fd2d5dc49c5bb0d5df46cf1dd61b22056765638158aa3fd17e1ae82ac178bd"),
    "host/cp_codec_embedding.npy":(125829248,"79c15c37c4907427c48129bc08c1746f5496430f15d7745aa3899aaba5158012"),
    "host/talker_codec_embedding.npy":(12583040,"47fa9e30f98b1528fc9b332d314f22a32fa33e187509a4d3537f8b2c31199e39")}
FLOW=".github/workflows/speech-predictor.yml"
SWIFT=("Decoder.swift","Memory.swift","Widen.swift","Probe.swift")
FILES={FLOW,*SWIFT,"run.py","requirements.txt","NOTICE.txt","precision.py","HalfRows.h"}


def require(ok,message):
    if not ok:
        raise ValueError(message)


def verify_sources():
    pins=json.loads((ROOT/"inputs.json").read_bytes())
    names={p.relative_to(ROOT).as_posix() for p in ROOT.rglob("*")
           if (p.is_file() or p.is_symlink()) and ".git" not in p.relative_to(ROOT).parts}
    require(names==FILES|{"inputs.json"} and pins.keys()==FILES,"unexpected sources")
    for name,sha in pins.items():
        path=ROOT/name
        require(path.resolve()==path and not path.is_symlink() and path.stat().st_size<100_000
                and hashlib.sha256(path.read_bytes()).hexdigest()==sha,"source digest")


class PublicRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self,req,fp,code,msg,headers,newurl):
        url=urlparse(newurl)
        allowed={"huggingface.co"}
        require(url.scheme=="https" and url.hostname and url.netloc==url.hostname
                and (url.hostname in allowed or url.hostname.endswith(".hf.co")),"redirect target")
        return super().redirect_request(req,fp,code,msg,headers,newurl)


def consume(stream,dest,size,sha):
    check=hashlib.sha256()
    total=0
    with dest.open("xb") as out:
        while data:=stream.read(1<<20):
            total+=len(data)
            require(total<=size,"oversized input")
            check.update(data)
            out.write(data)
    require(total==size and check.hexdigest()==sha,"incorrect model data")


def fetch(url,file,size,sha):
    require(url==QWEN_URL or url in {MODEL_URL+k for k in BASE},"unexpected remote")
    file.parent.mkdir(exist_ok=True,parents=True)
    part=file.with_suffix(file.suffix+".part")
    opener=urllib.request.build_opener(PublicRedirect())
    for attempt in range(3):
        delay=3*(attempt+1)
        try:
            with opener.open(urllib.request.Request(url),timeout=90) as response:
                require(response.status==200,"missing model input")
                consume(response,part,size,sha)
            part.rename(file)
            return
        except urllib.error.HTTPError as error:
            if error.code not in (429,500,502,503,504):
                raise ValueError("remote refused input "+str(error.code)) from None
            if error.code==429:
                retry=error.headers.get("Retry-After","60")
                delay=int(retry) if retry.isdigit() else 60
                if delay>120:
                    raise ValueError("remote rate limit") from None
        except (urllib.error.URLError,TimeoutError,ConnectionError):
            pass
        finally:
            part.unlink(missing_ok=True)
        if attempt<2:
            time.sleep(delay)
    raise ValueError("public input temporarily unavailable")


def validate(work):
    verify_sources()
    require(work.resolve()==work==Path.cwd() and work.name.startswith("speech-matrix-")
            and work.parent==Path(tempfile.gettempdir()).resolve(),"unexpected workspace")
    for name,(size,sha) in BASE.items():
        path=work/"model"/name
        require(path.resolve()==path and path.is_file() and path.stat().st_size==size,"input layout")
        with path.open("rb") as fp:
            require(hashlib.file_digest(fp,"sha256").hexdigest()==sha,"input changed")


def upgrade(work):
    import numpy as np
    sys.path.insert(0,str(ROOT))
    from precision import Official,offsets,matrix_map,digest
    source=Official(work/"official.safetensors")
    old=work/"model"/PREDICTOR
    fresh=work/"candidate.bin"
    require(old.resolve()==old and digest(old)==BASE[PREDICTOR][1] and not fresh.exists(),"incorrect base")
    entries=offsets(old,"cp_ane")
    mapping=matrix_map("cp_ane")
    require(len(mapping)==35,"unknown predictor")
    with old.open("rb") as reader,fresh.open("xb") as out:
        shutil.copyfileobj(reader,out,1024*1024)
        for slot,keys in mapping.items():
            offset,count=entries[slot]
            src=np.concatenate([source.get(k) for k in keys])
            require(src.size==count and np.max(np.abs(src))<=65504,"invalid coefficient")
            with np.errstate(over="raise",invalid="raise",under="ignore"):
                value=src.astype("<f2")
            out.seek(offset)
            require(out.write(memoryview(value).cast("B"))==count*2,"short conversion")
    require(fresh.stat().st_size==BASE[PREDICTOR][0] and digest(fresh)==CANDIDATE,"rebuild mismatch")
    fresh.replace(old)


def sample_matrix(work):
    import numpy as np
    first=np.load(work/"model/host/talker_codec_embedding.npy",mmap_mode="r",allow_pickle=False)
    rest=np.load(work/"model/host/cp_codec_embedding.npy",mmap_mode="r",allow_pickle=False)
    require(first.shape==(3072,1024) and first.dtype==rest.dtype==np.float32
            and rest.shape==(15,2048,1024) and first.offset==rest.offset==128,"sample tables")
    def group(rng,scale,ids):
        noise=(rng.standard_normal((4,1024))*scale).astype("f2").astype("f4")
        values=np.stack([noise,first[ids]],axis=1)
        return np.concatenate([values,values[:1]],axis=0).astype("<f4").tobytes()
    yield group(np.random.default_rng(811),.5,[0,317,789,2020])
    for seed,scales in [(20481333,(.04,.25,1.,2.)),(880521,(.13,1.37)),(184997,(.67,1.175))]:
        rng=np.random.default_rng(seed)
        for scale in scales:
            yield group(rng,scale,rng.choice(2048,4,replace=False))


def invoke(work,kind,raw):
    require(kind in ("serial","parallel") and len(raw)==5*8192,"unexpected fixture")
    exe=work/kind
    # Never pass public job credentials, filenames or content to the executable.
    env={k:os.environ[k] for k in ("PATH","HOME","TMPDIR","LANG","DEVELOPER_DIR") if k in os.environ}
    with tempfile.TemporaryFile(dir=work) as src,tempfile.TemporaryFile(dir=work) as dst:
        src.write(raw)
        src.seek(0)
        with subprocess.Popen([exe,work/"model"],env=env,cwd=work,stdin=src,stdout=dst,
                              stderr=subprocess.DEVNULL) as process:
            until=time.monotonic()+40
            while True:
                pid,status,usage=os.wait4(process.pid,os.WNOHANG)
                if pid:
                    process.returncode=os.waitstatus_to_exitcode(status)
                    break
                if time.monotonic()>until:
                    process.kill()
                    process.wait()
                    raise ValueError("child timeout")
                time.sleep(.02)
            require(process.returncode==0,"prediction failed")
        dst.seek(0)
        result=dst.read(349)
    require(len(result)==348,"unexpected response")
    times=struct.unpack_from("<6Q",result)
    codes=struct.unpack_from("<75i",result,48)
    require(codes[:15]==codes[-15:] and all(0<=n<2048 for n in codes),"invalid recovery")
    require(0<usage.ru_maxrss<4*1024**3 and all(0<n<30_000_000_000 for n in times),"bad timing")
    return codes[:60],dict(setup_ms=times[0]/1e6,frame_ms=[x/1e6 for x in times[1:]],peak_bytes=int(usage.ru_maxrss))


def summary(data):
    values=sorted(t for record in data for t in record["frame_ms"])
    return dict(setup_ms=round(statistics.median(d["setup_ms"] for d in data),4),
                median_ms=round(statistics.median(values),4),
                p95_ms=round(values[math.ceil(.95*len(values))-1],4),
                peak_bytes=max(d["peak_bytes"] for d in data),
                median_peak_bytes=statistics.median(d["peak_bytes"] for d in data))


def measure(work,trial):
    batches={"parallel":[],"serial":[]}
    matches=[]
    for i,raw in enumerate(sample_matrix(work)):
        methods=("parallel","serial") if (i%2==0)==(trial=="direct") else ("serial","parallel")
        current={}
        for method in methods:
            values,times=invoke(work,method,raw)
            current[method]=values
            batches[method].append(times)
        score=sum(int(a==b) for a,b in zip(current["serial"],current["parallel"]))
        matches.append(score)
    require(len(matches)==9,"missing state comparison")
    detail={"model":trial,"equal":sum(matches),"checked":540,"new_equal":sum(matches[-2:]),"new_checked":120,
            "processes":18,"test_batches":9,"frames_per_method":45,"measurements":batches,
            "serial":summary(batches["serial"]),"parallel":summary(batches["parallel"])}
    print("RECOVERY",json.dumps(detail,separators=(",",":"),sort_keys=True),flush=True)
    return sum(matches)


def execute(work):
    validate(work)
    quantized=measure(work,"quantized")
    upgrade(work)
    direct=measure(work,"direct")
    require(quantized==direct==540,"code mismatch")
    print("PASS 1080 subcodes, 36 cancellation checks, invalid input, replay and bounds",flush=True)


def run():
    verify_sources()
    require(platform.system()=="Darwin" and platform.machine()=="arm64" and sys.version_info[:2]==(3,12),
            "ARM64 macOS CPython 3.12 required")
    with tempfile.TemporaryDirectory(prefix="speech-matrix-") as tmp:
        work=Path(tmp).resolve()
        require(shutil.disk_usage(work).free>6*1024**3,"insufficient storage")
        env={k:os.environ[k] for k in ("PATH","HOME","TMPDIR","LANG","DEVELOPER_DIR") if k in os.environ}
        env.update(OPENBLAS_NUM_THREADS="1",OMP_NUM_THREADS="1",PYTHONDONTWRITEBYTECODE="1")
        def launch(*cmd,seconds=170):
            subprocess.run(cmd,cwd=work,check=True,timeout=seconds,env=env,stdin=subprocess.DEVNULL)
        swift=[ROOT/key for key in SWIFT]
        common=["xcrun","swiftc","-swift-version","5","-parse-as-library","-module-cache-path",work/"Modules"]
        serial=["-import-objc-header",ROOT/"HalfRows.h"]
        dual=["-D","MAPPED_MATRIX",*serial]
        for sdk,target in (("iphoneos","arm64-apple-ios18.0"),("iphonesimulator","arm64-apple-ios18.0-simulator")):
            sdkdir=subprocess.check_output(["xcrun","--sdk",sdk,"--show-sdk-path"],cwd=work,env=env,
                                            timeout=20,text=True).strip()
            for path in (serial,dual):
                launch(*common,*path,"-sdk",sdkdir,"-target",target,"-typecheck",*swift)
        for name,flags in (("parallel",dual),("serial",serial)):
            launch(*common,"-O","-whole-module-optimization","-target","arm64-apple-macosx15.0",
                   *flags,*swift,"-o",work/name)
        print("PASS iOS arm64 device and simulator typechecks, native macOS compilation",flush=True)
        launch(sys.executable,"-I","-B","-m","venv",work/"measure")
        py=work/"measure/bin/python"
        launch(py,"-I","-B","-m","pip","--isolated","--disable-pip-version-check","install",
               "--no-deps","--no-cache-dir","--only-binary=:all:","--require-hashes","-r",ROOT/"requirements.txt")
        def one(name):
            fetch(MODEL_URL+name,work/"model"/name,*BASE[name])
        with concurrent.futures.ThreadPoolExecutor(max_workers=3) as pool:
            list(pool.map(one,tuple(BASE)))
        fetch(QWEN_URL,work/"official.safetensors",1_829_344_272,OFFICIAL)
        print("PASS six fixed public model inputs including license",flush=True)
        launch(py,"-I","-B",ROOT/"run.py","--measure",work,seconds=850)


if __name__=="__main__":
    try:
        if len(sys.argv)==3 and sys.argv[1]=="--measure":
            execute(Path(sys.argv[2]))
        else:
            require(len(sys.argv)==1,"fixed inputs only")
            run()
    except Exception as err:
        print("FAILED",str(err) if isinstance(err,ValueError) else type(err).__name__,flush=True)
        raise SystemExit(1)
