"""Seal only the accepted neutral AAC checks. The receiver is outside the worker."""
from __future__ import annotations
import hashlib
import io
import json
from pathlib import Path
import sys
import tempfile
import zipfile

from nacl.public import PublicKey,SealedBox

ROOT=Path(__file__).resolve().parent
LABELS=("question","rush","pause","linked","narrative")


def require(ok):
    if not ok:
        raise ValueError("unverified neutral result")


def offer(folder,receiver,proof):
    require(folder.is_dir() and folder.resolve()==folder)
    stream=io.BytesIO()
    names=[]
    with zipfile.ZipFile(stream,"w",compression=zipfile.ZIP_STORED) as bundle:
        for name in LABELS:
            record=folder/(name+".json")
            require(record.resolve()==record and record.is_file() and record.stat().st_size<1024)
            data=json.loads(record.read_bytes())
            require(set(data)=={"condition","text","accepted"} and data["condition"]==name
                    and type(data["accepted"])==bool)
            if not data["accepted"]:
                continue
            path=folder/(name+".m4a")
            require(path.resolve()==path and path.is_file() and 4096<=path.stat().st_size<2_000_000)
            raw=path.read_bytes()
            require(raw[4:8]==b"ftyp" and b"mdat" in raw and b"moov" in raw)
            names.append(name)
            bundle.writestr(name+".m4a",raw)
        require(1<=len(names)<=5)
        payload=json.dumps({"inputs":proof,"labels":names},sort_keys=True).encode("ascii")
        bundle.writestr("checks.json",payload)
    body=stream.getvalue()
    box=SealedBox(PublicKey(receiver)).encrypt(body)
    require(len(box)==len(body)+48 and len(box)<10_100_000 and not box.startswith(b"PK"))
    return box,len(names)


def main():
    require(len(sys.argv)==2)
    work=Path(sys.argv[1])
    require(work.resolve()==work==Path.cwd() and work.name.startswith("voice-graph-")
            and work.parent==Path(tempfile.gettempdir()).resolve())
    public=(ROOT/"receiver.txt").read_bytes().strip()
    require(len(public)==64 and set(public)<=set(b"0123456789abcdef"))
    proof=hashlib.sha256((ROOT/"inputs.json").read_bytes()).hexdigest()
    data,count=offer(work/"results",bytes.fromhex(public.decode("ascii")),proof)
    with (ROOT/"delivery.box").open("xb") as f:
        f.write(data)
    print("SEALED",count,len(data),hashlib.sha256(data).hexdigest(),flush=True)


if __name__=="__main__":
    try:
        main()
    except Exception:
        print("FAILED sealed delivery",flush=True)
        raise SystemExit(1)
