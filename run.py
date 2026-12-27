"""Run only fixed public Core ML tests. All downloaded inputs remain in a temporary directory."""
from __future__ import annotations

import concurrent.futures
import hashlib
import json
import os
from pathlib import Path
import platform
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile
import time
import urllib.error
import urllib.request
from urllib.parse import urlparse

ROOT=Path(__file__).resolve().parent
MODEL_URL="https://huggingface.co/tinytrashlabs/Qwen3-TTS-0.6B-Base-ANE/resolve/551e82a5618b4804a51559bc508fece40d63b6a7/"
VOCODER_URL="https://huggingface.co/tinytrashlabs/Qwen3-TTS-1.7B-Base-ANE/resolve/552e9512c4618570df2b1b9c4a34373c018e0674/"
VOCODER_FILES={"coreml/upMall.mlmodelc/"+path for path in ("analytics/coremldata.bin","coremldata.bin","metadata.json","model.mil")}
ASR_URL="https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2024-07-17.tar.bz2"
MODEL_ID="32acdeecf1e08cc7585413eeca865acd9f99d1a461f27f067726420ca509c72c"
BASE_ID="051d83a6a17b0a71cea6d7c495d7c01610f9e2a5047cf16d8801170478918f1b"
QWEN_URL="https://huggingface.co/Qwen/Qwen3-TTS-12Hz-0.6B-Base/resolve/5d83992436eae1d760afd27aff78a71d676296fc/model.safetensors"
OFFICIAL="180b3b10eb1c9f1b4db7806d5475bae3071c0243c299d49926bab1da3b6946f6"
BASE={
    "coreml/cp_ane.mlmodelc/weights/weight.bin":"c2fd2d5dc49c5bb0d5df46cf1dd61b22056765638158aa3fd17e1ae82ac178bd",
    "coreml/talker0.mlmodelc/weights/weight.bin":"eca6f7c3b395e669fdbad8249157badb87e37f710c0cc4a7575c1d23e20a5507",
    "coreml/talker1.mlmodelc/weights/weight.bin":"1b92edd79203f41af1874fa954c06f6f14a5e8a2140bf9cf40d92a9f56dfdf3e",
    "host/text_proj_linear_fc1_w.npy":"dda51d812d48d382a516895e024528f6328105d08c988a06a525ebd68fc404aa",
    "host/text_proj_linear_fc2_w.npy":"622562056e35f97af3266ed9efc187ceef73c38b1cb70829d50721bb52143654",
}
ASR={
    "model.int8.onnx":(239233841,"c71f0ce00bec95b07744e116345e33d8cbbe08cef896382cf907bf4b51a2cd51"),
    "tokens.txt":(315894,"f449eb28dc567533d7fa59be34e2abca8784f771850c78a47fb731a31429a1dc")}
FLOW=".github/workflows/speech-graphs.yml"


def require(ok,reason):
    if not ok:
        raise ValueError(reason)


def verify_inputs():
    pins=json.loads((ROOT/"inputs.json").read_bytes())
    listing={path.relative_to(ROOT).as_posix():path for path in ROOT.rglob("*")
             if (path.is_file() or path.is_symlink()) and ".git" not in path.relative_to(ROOT).parts
             and path!=ROOT/"inputs.json"}
    require(set(listing)==set(pins),"unexpected inputs")
    for name,path in listing.items():
        require(not path.is_symlink() and path.resolve()==path.absolute() and path.stat().st_size<700_000,"input type")
        require(hashlib.sha256(path.read_bytes()).hexdigest()==pins[name],"changed source")
    allowed={FLOW,"run.py","metrics.py","precision.py","requirements.txt","NOTICE.txt","stimulus.json","HalfRows.h"}
    swift=sorted(name for name in pins if re.fullmatch("Sources/[A-Za-z0-9]+[.]swift",name))
    require(set(pins)==allowed.union(swift) and len(swift)==29 and "Sources/VSContour.swift" in pins,
            "source allowlist")
    return [ROOT/name for name in swift]


def model_rows():
    body=(ROOT/"Sources"/"VSWeights.swift").read_text("utf8")
    rows=re.findall(r"^([a-f0-9]{64}) ([0-9]+) ([A-Za-z0-9_./-]+)$",body,re.M)
    table="\n".join(" ".join(row) for row in rows).encode("ascii")
    require(len(rows)==158 and hashlib.sha256(table).hexdigest()==MODEL_ID,"unexpected model manifest")
    require(len({r[2] for r in rows})==158 and sum(int(r[1]) for r in rows)==1841005738,"model totals")
    require(VOCODER_FILES<={r[2] for r in rows} and
            sum(int(n) for _,n,path in rows if path in VOCODER_FILES)==185596,"fixed vocoder descriptors")
    require(all(not {"",".",".."}.intersection(r[2].split("/")) for r in rows),"model paths")
    before="\n".join(" ".join((BASE.get(path,sha),n,path)) for sha,n,path in rows)
    require(hashlib.sha256(before.encode("ascii")).hexdigest()==BASE_ID,"unapproved base")
    return rows


def upgrade(work):
    # Runs only in the isolated environment with the pinned numerical library.
    # No file from the user's workstation or a signed bundle is an input here.
    verify_inputs()
    rows=model_rows()
    require(work.is_absolute() and work.resolve()==work==Path.cwd() and
            work.name.startswith("voice-graph-") and work.parent==Path(tempfile.gettempdir()).resolve(),
            "unexpected temporary workspace")
    require((work/"model").resolve()==work/"model" and not (work/"upgraded").exists(),"unsafe staging path")
    sys.path.insert(0,str(ROOT))
    from precision import Official,emit,digest,GRAPHS,FC
    require(set(GRAPHS)|set(FC)==set(BASE),"parameter map")
    for rel,sha in BASE.items():
        path=work/"model"/rel
        require(path.resolve()==path and path.is_file() and digest(path)==sha,"unknown conversion source")
    official=work/"official.safetensors"
    reports=emit(work/"model",work/"upgraded",Official(official))
    for value in reports.values():
        require(value["overflow"]==0 and value["candidateZeroedRatio"]<1e-4
                and value["candidateRelL2"]<1e-5,"unacceptable conversion")
    for sha,n,key in rows:
        if key in BASE:
            patched=work/"upgraded"/key
            require(patched.resolve()==patched and patched.is_file() and patched.stat().st_size==int(n)
                    and digest(patched)==sha,"modified tensor mismatch")
    # Replace only the disposable VM files, after every replacement passed.
    for key in BASE:
        (work/"upgraded"/key).replace(work/"model"/key)
    print("PASS five restored tensors, byte-identical projection",flush=True)


class PublicRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self,req,fp,code,msg,headers,newurl):
        url=urlparse(newurl)
        allowed={"huggingface.co","github.com","release-assets.githubusercontent.com","objects.githubusercontent.com"}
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
    require(url in {ASR_URL,QWEN_URL} or url.startswith(MODEL_URL)
            or url in {VOCODER_URL+path for path in VOCODER_FILES},"unexpected remote")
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


def unpack_asr(folder):
    archive=folder/"recognizer.tar.bz2"
    fetch(ASR_URL,archive,163002883,"7d1efa2138a65b0b488df37f8b89e3d91a60676e416f515b952358d83dfd347e")
    dest=folder/"asr"
    dest.mkdir()
    seen=set()
    with tarfile.open(archive,"r|bz2") as tar:
        for item in tar:
            name=Path(item.name).name
            if name not in ASR:
                continue
            size,sha=ASR[name]
            require(item.isfile() and item.size==size and name not in seen,"unexpected ASR member")
            with tar.extractfile(item) as content:
                consume(content,dest/name,size,sha)
            seen.add(name)
    require(seen==ASR.keys(),"incomplete ASR model")
    archive.unlink()


def run():
    require(platform.system()=="Darwin" and platform.machine()=="arm64","macOS ARM64 expected")
    require(sys.version_info[:2]==(3,12),"CPython 3.12 expected")
    inputs=verify_inputs()
    rows=model_rows()
    env={k:os.environ[k] for k in ("PATH","HOME","TMPDIR","LANG","DEVELOPER_DIR") if k in os.environ}
    env.update(OPENBLAS_NUM_THREADS="1",OMP_NUM_THREADS="1",PYTHONDONTWRITEBYTECODE="1")
    with tempfile.TemporaryDirectory(prefix="voice-graph-") as directory:
        work=Path(directory).resolve()
        def launch(*cmd,timeout=300):
            subprocess.run(cmd,cwd=work,check=True,timeout=timeout,env=env,stdin=subprocess.DEVNULL)
        require(shutil.disk_usage(work).free>=9*1024**3,"not enough storage")
        launch(sys.executable,"-I","-B","-m","venv",work/"metrics")
        python=work/"metrics/bin/python"
        launch(python,"-I","-B","-m","pip","--isolated","--disable-pip-version-check","install",
               "--no-deps","--no-cache-dir","--only-binary=:all:","--require-hashes","-r",ROOT/"requirements.txt")

        launch("xcrun","swiftc","--version")
        compiler=["xcrun","swiftc","-swift-version","5","-parse-as-library","-O","-whole-module-optimization",
                  "-target","arm64-apple-macosx15.0","-module-cache-path",work/"Modules","-D","VOICE_DIAGNOSTICS"]
        native=["-D","MAPPED_MATRIX","-import-objc-header",ROOT/"HalfRows.h"]
        launch(*compiler,"-D","VOICE_CPU_TEST","-D","REFERENCE_APPLE_TALKER","-D","CPU_VECTOR_BASELINE",
               *native,*inputs,"-o",work/"probe")
        launch(*compiler,"-D","VOICE_CPU_TEST","-D","REFERENCE_APPLE_TALKER",*inputs,"-o",work/"expanded")
        print("PASS source, public input pinning, CPU-only probe compilation",flush=True)
        def part(row):
            sha,n,key=row
            base=VOCODER_URL if key in VOCODER_FILES else MODEL_URL
            fetch(base+key,work/"model"/key,int(n),BASE.get(key,sha))
        with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
            for i,_ in enumerate(pool.map(part,rows),start=1):
                if i%25==0:
                    print("Verified model entries",i,flush=True)
        print("PASS 158 pinned inputs including license",flush=True)
        fetch(QWEN_URL,work/"official.safetensors",1_829_344_272,OFFICIAL)
        launch(python,"-I","-B",ROOT/"run.py","--upgrade",work)
        (work/"official.safetensors").unlink()
        def execute(executable,*extra,limit):
            with subprocess.Popen([executable,work,ROOT/"stimulus.json",*extra],cwd=work,
                                  env=env,stdin=subprocess.DEVNULL) as child:
                stop=time.monotonic()+limit
                while time.monotonic()<stop:
                    pid,status,usage=os.wait4(child.pid,os.WNOHANG)
                    if pid:
                        child.returncode=os.waitstatus_to_exitcode(status)
                        if not extra:
                            print(int(usage.ru_maxrss),"maximum resident set size",flush=True)
                        return child.returncode
                    time.sleep(.15)
                child.kill()
                child.wait()
                return 124
        unpack_asr(work)
        for mode,program in ((1,"probe"),(0,"expanded")):
            if not mode:
                print("ENGINE_MODE 1",flush=True)
            print("ENGINE_MODE 2",flush=True)
            print("MATRIX_MODE",mode,flush=True)
            cpu=execute(work/program,limit=850)
            print("REFERENCE_STATUS",cpu,flush=True)
            require(cpu==0,"host decoder failed")
            require(not (work/"audio-failure").exists(),"AAC codec check failed")
            # The measurement process starts only after the model VM exited.
            # Its second pass reads the independent reference-results folder.
            launch(python,"-I","-B",ROOT/"metrics.py",work)
        flags=[]
        for phase in ("before","after","aac"):
            matches=0
            for name in ("question","rush","pause","linked","narrative"):
                file=name+"-"+phase+".raw"
                a,b=(work/k/file for k in ("results","reference-results"))
                if a.is_file() and b.is_file() and 0<a.stat().st_size==b.stat().st_size<=3_000_000:
                    matches+=int(a.read_bytes()==b.read_bytes())
            flags.append(matches)
        print("PCM_MATCH",*flags,flush=True)
        print("PASS paired synthetic CPU measurements",flush=True)


if __name__=="__main__":
    try:
        if len(sys.argv)==3 and sys.argv[1]=="--upgrade":
            upgrade(Path(sys.argv[2]))
        else:
            require(len(sys.argv)==1,"no external inputs")
            run()
    except (ValueError,subprocess.CalledProcessError,subprocess.TimeoutExpired) as cause:
        print("FAILED",str(cause) if isinstance(cause,ValueError) else type(cause).__name__,flush=True)
        raise SystemExit(1)
    except Exception as cause:
        print("FAILED",type(cause).__name__,flush=True)
        raise SystemExit(1)
