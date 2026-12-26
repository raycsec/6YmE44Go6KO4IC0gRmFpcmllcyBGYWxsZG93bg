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
MODEL_ID="051d83a6a17b0a71cea6d7c495d7c01610f9e2a5047cf16d8801170478918f1b"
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
    allowed={FLOW,"run.py","metrics.py","requirements.txt","NOTICE.txt","stimulus.json"}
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
    return rows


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
    require(url==ASR_URL or url.startswith(MODEL_URL)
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
        work=Path(directory)
        def launch(*cmd,timeout=300):
            subprocess.run(cmd,cwd=work,check=True,timeout=timeout,env=env,stdin=subprocess.DEVNULL)
        require(shutil.disk_usage(work).free>=6*1024**3,"not enough storage")
        launch("xcrun","swiftc","--version")
        compiler=["xcrun","swiftc","-swift-version","5","-parse-as-library","-O","-whole-module-optimization",
                  "-target","arm64-apple-macosx15.0","-module-cache-path",work/"Modules","-D","VOICE_DIAGNOSTICS"]
        launch(*compiler,"-D","VOICE_CPU_TEST","-D","VERIFY_APPLE_TALKER",*inputs,"-o",work/"probe")
        print("PASS source, public input pinning, CPU-only probe compilation",flush=True)
        def part(row):
            sha,n,key=row
            base=VOCODER_URL if key in VOCODER_FILES else MODEL_URL
            fetch(base+key,work/"model"/key,int(n),sha)
        with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
            for i,_ in enumerate(pool.map(part,rows),start=1):
                if i%25==0:
                    print("Verified model entries",i,flush=True)
        print("PASS 158 pinned inputs including license",flush=True)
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
        print("ENGINE_MODE 0",flush=True)
        full=execute(work/"probe",limit=850)
        print("PRIMARY_STATUS",full,flush=True)
        if full:
            for index in range(10):
                result=execute(work/"probe",str(index),limit=35)
                print("ISOLATE_STATUS",index,result,flush=True)
            # The normal macOS decoder uses Accelerate for the talker.
            # Keep this result separate and never mask full graph failure.
            launch(*compiler,"-D","VOICE_CPU_TEST","-D","REFERENCE_APPLE_TALKER",*inputs,"-o",work/"reference")
            print("ENGINE_MODE 1",flush=True)
            alt=execute(work/"reference",limit=870)
            print("REFERENCE_STATUS",alt,flush=True)
            require(alt==0,"both CPU decoder modes failed")
        print("PASS measured CPU route. No device or Neural Engine measurement.",flush=True)
        # Release model mappings before starting a separate analysis process.
        launch(sys.executable,"-I","-B","-m","venv",work/"metrics")
        python=work/"metrics/bin/python"
        launch(python,"-I","-B","-m","pip","--isolated","--disable-pip-version-check","install",
               "--no-deps","--no-cache-dir","--only-binary=:all:","--require-hashes","-r",ROOT/"requirements.txt")
        unpack_asr(work)
        launch(python,"-I","-B",ROOT/"metrics.py",work)
        print("PASS temporary offline metrics",flush=True)
        require(not (work/"audio-failure").exists(),"AAC codec check failed")
        require(full==0,"full Core ML path failed, measured reference decoder separately")


if __name__=="__main__":
    try:
        run()
    except (ValueError,subprocess.CalledProcessError,subprocess.TimeoutExpired) as cause:
        print("FAILED",str(cause) if isinstance(cause,ValueError) else type(cause).__name__,flush=True)
        raise SystemExit(1)
    except Exception as cause:
        print("FAILED",type(cause).__name__,flush=True)
        raise SystemExit(1)
