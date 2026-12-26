"""Rebuild only explicitly mapped quantized matrices from the pinned official BF16 model.
All inputs are public tensors. No model code, installation, download, training or audio I/O.
"""
from __future__ import annotations
from collections import defaultdict
import hashlib
import json
import math
from pathlib import Path
import shutil
import struct

import numpy as np

OFFICIAL="180b3b10eb1c9f1b4db7806d5475bae3071c0243c299d49926bab1da3b6946f6"
REVISION="5d83992436eae1d760afd27aff78a71d676296fc"
SIZE=1_829_344_272
TALK="talker.model."
CODE="talker.code_predictor."
CP=CODE+"model."
DIMS={"talker0":115,"talker1":118,"cp_ane":106}
FC={f"host/text_proj_linear_fc{i}_w.npy":f"talker.text_projection.linear_fc{i}.weight" for i in (1,2)}
GRAPHS={f"coreml/{name}.mlmodelc/weights/weight.bin":name for name in DIMS}


def require(ok,message):
    if not ok:
        raise ValueError(message)


def digest(path:Path):
    with path.open("rb") as reader:
        return hashlib.file_digest(reader,"sha256").hexdigest()


class Official:
    def __init__(self,path):
        require(path.is_file() and path.resolve()==path and path.stat().st_size==SIZE and digest(path)==OFFICIAL,
                "official model mismatch")
        with path.open("rb") as stream:
            n=struct.unpack("<Q",stream.read(8))[0]
            require(0<n<8_000_000,"header size")
            self.rows=json.loads(stream.read(n))
        self.start=8+n
        self.data=np.memmap(path,dtype=np.uint8,mode="r")

    def get(self,key):
        entry=self.rows[key]
        a,b=entry["data_offsets"]
        require(entry["dtype"]=="BF16" and 0<=a<b<=SIZE-self.start and a%2==b%2==0
                and (b-a)//2==math.prod(entry["shape"]),"data layout")
        # Widen bfloat16 by restoring its sixteen low zero bits.
        words=self.data[self.start+a:self.start+b].view("<u2")
        result=words.astype("<u4")
        result <<= np.uint32(16)
        value=result.view("<f4")
        require(np.isfinite(value).all(),"non-finite parameter")
        return value


def offsets(path,name):
    require(path.resolve()==path and path.is_file(),"input path")
    size=path.stat().st_size
    with path.open("rb") as stream:
        n,version=struct.unpack("<II",stream.read(8))
        require(n==DIMS[name] and version==2,"graph layout")
        raw=[]
        p=64
        for _ in range(n):
            stream.seek(p)
            marker,kind,length,base=struct.unpack("<IIQQ",stream.read(24))
            require(marker==0xdeadbeef and kind==1 and length>0 and length%2==0 and base==p+64
                    and base+length<=size,"matrix layout")
            raw.append((base,length//2))
            p=(base+length+63)&~63
        require(p==size,"inconsistent matrix file length")
        return raw


def matrix_map(name):
    require(name in DIMS,"unsupported graph")
    predictor=name=="cp_ane"
    base=CP if predictor else TALK
    mapping={}
    for layer in range(5 if predictor else 14):
        index=layer+(14 if name=="talker1" else 0)
        prefix=base+"layers."+str(index)+"."
        if layer==0:
            indices=(1,7,10,12) if predictor else (1,5,8,10)
        else:
            start=(13 if predictor else 11)+8*(layer-1)
            indices=(start+1,start+4,start+6,start+7)
        parts=(("self_attn.q_proj","self_attn.k_proj","self_attn.v_proj"),
               ("self_attn.o_proj",),("mlp.gate_proj","mlp.up_proj"),("mlp.down_proj",))
        for slot,keys in zip(indices,parts):
            mapping[slot]=tuple(prefix+key+".weight" for key in keys)
    if predictor:
        for i in range(15):
            mapping[46 if i==0 else 53+4*(i-1)]=(CODE+f"lm_head.{i}.weight",)
    elif name=="talker1":
        mapping[116]=("talker.codec_head.weight",)
    return mapping


def compare(acc,base,old,new,require_quantized=True):
    require(base.shape==old.shape==new.shape and np.isfinite(old).all() and np.isfinite(new).all(),
            "non-finite or unexpected tensor size")
    acc["count"]+=base.size
    acc["matrices"]+=1
    scale=float(np.sum(np.square(base),dtype=np.float64))
    require(scale>0,"zero matrix")
    acc["energy"]+=scale
    for key,x in (("old",old),("candidate",new)):
        delta=x-base
        energy=float(np.sum(np.square(delta),dtype=np.float64))
        if key=="old" and require_quantized:
            require(0.002<math.sqrt(energy/scale)<0.16,"matrix partition or orientation")
        acc[key+"Energy"]+=energy
        acc[key+"MaxAbs"]=max(acc[key+"MaxAbs"],float(np.max(np.abs(delta))))
        acc[key+"Changed"]+=int(np.count_nonzero(delta))
        acc[key+"Zeroed"]+=int(np.count_nonzero((base!=0)&(x==0)))
    absbase=np.abs(base)
    acc["nonzero"]+=int(np.count_nonzero(base))
    acc["overflow"]+=int(np.count_nonzero(absbase>np.finfo(np.float16).max))
    acc["belowNormal"]+=int(np.count_nonzero((absbase>0)&(absbase<2**-14)))
    acc["belowSmallest"]+=int(np.count_nonzero((absbase>0)&(absbase<2**-24)))
    acc["candidateSubnormal"]+=int(np.count_nonzero((new!=0)&(np.abs(new)<2**-14)))
    # Verify the old grid empirically without assuming the source quantizer.
    groups=old.reshape(-1,64)
    sample=groups[::max(1,len(groups)//128)][:128].copy()
    sample.sort(axis=1)
    levels=np.count_nonzero(np.diff(sample,axis=1),axis=1)+1
    acc["sampledBlocks"]+=int(len(levels))
    acc["over16"]+=int(np.count_nonzero(levels>16))
    acc["maxLevels"]=max(acc["maxLevels"],int(levels.max()))


def summarize(acc):
    out={k:v for k,v in sorted(acc.items()) if k not in ("energy","oldEnergy","candidateEnergy")}
    for key in ["old","candidate"]:
        out[key+"RelL2"]=math.sqrt(acc[key+"Energy"]/acc["energy"])
        out[key+"ChangedRatio"]=acc[key+"Changed"]/acc["count"]
        out[key+"ZeroedRatio"]=acc[key+"Zeroed"]/acc["count"]
    return out


def emit(source:Path,target:Path|None,official:Official):
    reports={}
    for rel in [*GRAPHS,*FC]:
        src=source/rel
        require(src.is_file() and src.resolve()==src,"source missing")
        dst=target/rel if target else None
        if dst:
            require(dst.resolve()==dst and not dst.exists(),"refusing to overwrite")
            dst.parent.mkdir(parents=True,exist_ok=True)
            with dst.open("xb") as stream,src.open("rb") as data:
                shutil.copyfileobj(data,stream,1024*1024)
        if rel in GRAPHS:
            name=GRAPHS[rel]
            layout=offsets(src,name)
            mapping=matrix_map(name)
            old=np.memmap(src,mode="r",dtype=np.uint8)
            acc=defaultdict(int)
            for slot,keys in mapping.items():
                base,count=layout[slot]
                array=old[base:base+2*count].view("<f2").astype("<f4")
                fresh=np.concatenate([official.get(k) for k in keys])
                # Small subnormal rounding is recorded, including actual underflow to zero.
                with np.errstate(over="raise",invalid="raise",under="ignore"):
                    converted=fresh.astype("<f2")
                compare(acc,fresh,array,converted.astype("<f4"))
                if dst:
                    with dst.open("r+b") as stream:
                        stream.seek(base)
                        written=stream.write(memoryview(converted).cast("B"))
                        require(written==count*2,"short matrix write")
            reports[name]=summarize(acc)
        else:
            old=np.load(src,mmap_mode="r",allow_pickle=False)
            require(old.dtype==np.float32 and old.flags.c_contiguous,"host matrix format")
            fresh=official.get(FC[rel])
            require(fresh.size==old.size,"host tensor shape")
            acc=defaultdict(int)
            compare(acc,fresh,old.reshape(-1),fresh)
            if dst:
                with dst.open("r+b") as stream:
                    stream.seek(old.offset)
                    written=stream.write(memoryview(fresh).cast("B"))
                    require(written==old.nbytes,"short host write")
            reports[Path(rel).stem]=summarize(acc)
        if dst:
            require(src.stat().st_size==dst.stat().st_size and not src.samefile(dst),"write layout")
    return reports
