"""Offline metrics on temporary synthetic tones and synthetic speech. No audio is logged."""
from __future__ import annotations

from pathlib import Path
import json
import math
import re
import sys

import numpy as np
from opencc import OpenCC
import parselmouth
from pypinyin import lazy_pinyin,Style
from scipy.ndimage import gaussian_filter1d
from scipy.signal import resample_poly
import sherpa_onnx

RATE=24_000
CC=OpenCC("t2s")
FIELDS=("duration_abs_s","pause_abs_s","pitch_rmse_st","energy_rmse_db","character_edits","pinyin_edits")


def open_recognizer(folder):
    return sherpa_onnx.OfflineRecognizer.from_sense_voice(model=str(folder/"model.int8.onnx"),
        tokens=str(folder/"tokens.txt"),language="zh",num_threads=2,use_itn=False)


def description(pcm):
    if not (pcm.ndim==1 and RATE//2<=len(pcm)<=RATE*25 and np.isfinite(pcm).all()):
        raise ValueError("invalid waveform")
    f0=parselmouth.Sound(pcm,sampling_frequency=RATE).to_pitch_ac(
        time_step=.01,pitch_floor=72,pitch_ceiling=500).selected_array["frequency"]
    pitch=f0[f0>0]
    if len(pitch)<8:
        raise ValueError("no measurable pitch")
    t=np.arange(len(f0))
    semitones=12*np.log2(np.interp(t,t[f0>0],pitch)/np.median(pitch))
    def contour(values):
        smoothed=gaussian_filter1d(values,sigma=21)
        return np.interp(np.linspace(0,len(values)-1,20),np.arange(len(values)),smoothed)
    power=np.mean(pcm[:len(pcm)//240*240].reshape((-1,240))**2,axis=1)
    level=max(1e-6,float(np.quantile(power,.95))*.0018)
    voice=np.where(power>level)[0]
    pauses=np.maximum(np.diff(voice)-1,0)
    db=10*np.log10(np.maximum(power,level))
    envelope=contour(db-np.median(db))
    return {"seconds":len(pcm)/RATE,"f0":contour(np.clip(semitones,-8,8)),
            "db":envelope,"pause":float(pauses[pauses>=12].sum())/100,"median_hz":float(np.median(pitch))}


def edits(a,b):
    previous=list(range(len(b)+1))
    for i,lhs in enumerate(a,1):
        row=[i]
        for j,rhs in enumerate(b,1):
            row.append(min(row[-1]+1,previous[j]+1,previous[j-1]+(lhs!=rhs)))
        previous=row
    return previous[-1]


def score(asr,goal,pcm,text):
    actual=description(pcm)
    stream=asr.create_stream()
    stream.accept_waveform(16000,resample_poly(pcm,2,3).astype("float32"))
    asr.decode_stream(stream)
    def normalize(value):
        return re.sub("[^一-鿿]","",CC.convert(value))
    wanted=normalize(text)
    said=normalize(stream.result.text)
    tones=lambda s: lazy_pinyin(s,style=Style.TONE3)
    def rmse(field):
        return float(np.mean((goal[field]-actual[field])**2)**.5)
    result={"seconds":actual["seconds"],"absolute_hz":actual["median_hz"],
            "duration_abs_s":abs(goal["seconds"]-actual["seconds"]),
            "pause_abs_s":abs(goal["pause"]-actual["pause"]),
            "pitch_rmse_st":rmse("f0"),"energy_rmse_db":rmse("db"),
            "characters":len(wanted),"character_edits":edits(wanted,said),
            "pinyin_edits":edits(tones(wanted),tones(said))}
    if not all(math.isfinite(v) for v in result.values()):
        raise ValueError("non-finite metric")
    return {k:round(v,4) for k,v in result.items()}


def summarize(rows,phases):
    means={}
    for stage in phases:
        valid=[r[stage] for r in rows if stage in r]
        means[stage]=dict(measured=len(valid))
        if valid:
            means[stage].update({k:round(float(np.mean([r[k] for r in valid])),4) for k in FIELDS})
            for k in ("character_edits","pinyin_edits","characters"):
                means[stage][k+"_total"]=sum(row[k] for row in valid)
    return means


def runner(work):
    asr=open_recognizer(work/"asr")
    scores=[]
    root=work/"reference-results" if (work/"reference-results").is_dir() else work/"results"
    for file in sorted(root.glob("*.json")):
        report=json.loads(file.read_bytes())
        tag=report["condition"]
        if not re.fullmatch("[a-z]+",tag):
            raise ValueError("non-neutral identifier")
        if not report["accepted"]:
            print("REJECTED",tag)
            continue
        goal=description(np.fromfile(root/(tag+"-source.raw"),dtype="<f4"))
        item={"condition":tag}
        for phase in ("before","after","aac"):
            if phase=="aac" and not (root/(tag+"-aac.raw")).exists():
                continue
            data=np.fromfile(root/(tag+"-"+phase+".raw"),dtype="<f4")
            item[phase]=score(asr,goal,data,report["text"])
        print("MEASURE",json.dumps(item,sort_keys=True,separators=(",",":")),flush=True)
        scores.append(item)
    if not scores:
        raise ValueError("no usable measurements")
    print("SUMMARY",json.dumps(summarize(scores,("before","after","aac")),sort_keys=True,separators=(",",":")),flush=True)


if __name__=="__main__":
    runner(Path(sys.argv[1]))
