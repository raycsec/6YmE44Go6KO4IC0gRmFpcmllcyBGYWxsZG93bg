"""Offline: compile one fixed, neutral AVAudioFile test. Unsigned Intel host only."""
from __future__ import annotations

import hashlib
import os
from pathlib import Path
import platform
import re
import subprocess
import sys
import tempfile

PIN="322f715166eb7991419b26c26a1c1000e57d53e75282d56f386a3a07ef953da7"
HOME=Path(__file__).resolve().parent
BASE="PASS system AAC-LC encode and decode, partial final packet, duration, cancellation"
CASES=("none","unavailable","truncated","cancelled","unrecognized")


def require(ok,reason):
    if not ok: raise ValueError(reason)


def parse(text):
    lines=text.strip().splitlines()
    require(len(lines)==7 and lines[0]==BASE and lines[1:-1]==["CACHE_CASE "+name for name in CASES],
            "missing codec, fallback or cancellation check")
    values=lines[-1].split()
    require(len(values)==9 and values[0]=="CACHE_PAGE" and
            all(re.fullmatch(r"[0-9]{1,7}",x) for x in values[1:]),"unexpected metrics")
    original,packed,frames,first,last,highest,chosen,attempts=map(int,values[1:])
    require(original-packed==28_672 and 4096<packed<original<=1_200_044 and
            abs(frames-31_227)<=3072 and 0<=first<=last<frames and
            0<chosen<=highest<=144_000 and 1<=attempts<=8,"invalid layout, PCM limits or bitrate")
    return lines


def sources():
    probe=HOME/"Probe.swift"
    require(probe.is_file() and probe.resolve()==probe.absolute() and not probe.is_symlink() and
            hashlib.sha256(probe.read_bytes()).hexdigest()==PIN,"wrong probe revision")
    return probe


def main():
    probe=sources()
    if sys.argv[1:]==["--check"]:
        print("PIN",PIN)
        return
    require(not sys.argv[1:],"no extra inputs")
    arch=platform.machine()
    require(platform.system()=="Darwin" and arch=="x86_64" and
            int(platform.mac_ver()[0].split(".")[0])>=15,"requires macOS 15+")
    with tempfile.TemporaryDirectory(prefix="neutral-aac-") as work:
        env={"PATH":"/usr/bin:/bin:/usr/sbin:/sbin","TMPDIR":work+"/","HOME":work,
             "LC_ALL":"C","LANG":"C"}
        def run(*args):
            answer=subprocess.run(args,cwd=work,env=env,timeout=150,stdin=subprocess.DEVNULL,
                                  stdout=subprocess.PIPE,stderr=subprocess.PIPE)
            if answer.returncode:
                labels=("layoutUnavailable","mismatch","seek","callback","orphan","unsupported","requirements")
                message=answer.stderr.decode("utf8","replace")
                reason=next((label for label in labels if "NativeFailure."+label in message),None)
                if reason is None and "swiftc" in args:
                    # Limit diagnostics to the fixed executable's source line numbers.
                    errors=re.findall(r"Probe\.swift:(\d+):(\d+): error:",message)
                    reason="compile "+" ".join(f"{row}.{col}" for row,col in errors[:8])
                raise RuntimeError(reason or "native probe failed")
            return answer.stdout.decode("utf8").strip()
        sdk=run("/usr/bin/xcrun","--sdk","macosx","--show-sdk-path")
        require(Path(sdk).is_absolute() and Path(sdk).is_dir(),"macOS SDK missing")
        binary=Path(work)/"check-aac"
        run("/usr/bin/xcrun","--sdk","macosx","swiftc","-sdk",sdk,"-target",arch+"-apple-macosx15.0",
            "-swift-version","6","-strict-concurrency=complete","-warnings-as-errors","-parse-as-library",
            "-whole-module-optimization","-O","-module-cache-path",Path(work)/"Modules",probe,"-Xlinker","-no_adhoc_codesign","-o",binary)
        headers=run("/usr/bin/xcrun","--sdk","macosx","otool","-l",binary)
        commands=re.findall(r"(?m)^\s*cmd\s+(LC_[A-Z_0-9]+)\s*$",headers)
        require(commands.count("LC_MAIN")==1 and "LC_CODE_SIGNATURE" not in commands,
                "expected an unsigned Intel console program")
        rows=parse(run(binary))
        require(not list(Path(work).rglob("*.m4a")),"stale media")
        print("PIN",PIN)
        print("UNSIGNED x86_64")
        print(*rows,sep="\n")


if __name__=="__main__": main()
