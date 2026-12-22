"""Portable data-only packer for Fairies, Python 3.10+ standard library."""
import argparse, collections, hashlib, io, json, math, os, re, struct, sys, tempfile, unicodedata
from pathlib import Path
MAGIC=b'FFPACK01'
MIB=1<<20
def need(test, msg):
    if not test: raise ValueError(str(msg))
def unique(pairs):
    result={}
    for k,v in pairs:
        need(k not in result,'duplicate JSON key '+k)
        result[k]=v
    return result
def enc(v):return json.dumps(v,ensure_ascii=False,separators=(',',':'),allow_nan=False).encode('utf8')
def dec(s):return json.loads(s.decode('utf-8-sig'),object_pairs_hook=unique,
                             parse_constant=lambda v:need(False,'non-finite: '+v))
def project(key):
    need(isinstance(key,str) and re.fullmatch('[a-z0-9][a-z0-9._-]{0,95}',key),'project id: '+str(key))
    return key
def prefix(path):
    parts=path.split('/')
    need(len(parts)<=8 and len(path.encode())<=768 and not re.search(r'[\\:\x00-\x1f\x7f]',path)
         and all(p and not p.startswith('.') and len(p.encode())<=220 for p in parts),'unsafe path '+path)
    return parts
def media(path):
    parts=prefix(path)
    ext=path.rsplit('.',1)[-1].lower()
    if parts[0]=='Art' and len(parts)>1 and ext in ('png','jpg','jpeg','webp','heic'):return
    if re.fullmatch(r'Movie/[a-zA-Z0-9][a-zA-Z0-9_.-]{0,127}\.mp4',path):return
    if parts[0]=='Voice' and len(parts)==3 and parts[1] in ('ja','zh') and ext=='m4a':return
    if parts[0] in ('BGM','SE') and len(parts)==2 and ext=='m4a':return
    raise ValueError('unsupported media '+path)
def key(path):return unicodedata.normalize('NFC',path).casefold()
def string(v, label):
    need(isinstance(v,str) and v.strip(),label)
    return v
def integer(v):return type(v)==int and -(1<<63)<=v<1<<63
def tests(arr,where):
    need(isinstance(arr,list),where)
    for t in arr:
        need(isinstance(t,dict) and t.get('op') in ('==','!=','>','<','>=','<=') and integer(t.get('flag')) and integer(t.get('value')),where)
def frames(row,refs):
    if row.get('bg'):
        need(row['bg'].startswith('Art/'),row['bg'])
        refs.add(row['bg'])
    need(isinstance(row.get('layers',[]),list) and len(row.get('layers',[]))<=100,'too many layers')
    for layer in row.get('layers',[]):
        need(layer['path'].startswith('Art/'),layer)
        refs.add(layer['path'])
        if 'tests' in layer:
            tests(layer['tests'],'invalid layer test')
            need(len(layer['tests'])<=16,'too many layer tests')
        for k in ('x','y','width','height'):
            if k in layer:
                v=layer[k]
                need(type(v) in (int,float) and math.isfinite(v) and abs(v)<1e6 and (k in ('x','y') or v>0),'bad geometry')
def validate(story):
    project(story['id'])
    if 'canvas' in story:
        canvas=story['canvas']
        need(isinstance(canvas,dict),'invalid canvas')
        w,h=canvas.get('width'),canvas.get('height')
        need(type(w)==int and type(h)==int and 1<=w<=8192 and 1<=h<=8192 and w*h<=16777216,'invalid canvas size')
    scenes,available,ids,refs=set(),set(),set(),set()
    voices=set()
    channel_samples={}
    channel_identities={}
    if 'theme' in story:
        theme=story['theme']
        need(theme['style'] in ('original','classic','default'),'unknown theme')
        sprites=theme.get('sprites',{})
        backdrops=theme.get('backdrops',[])
        tracks=theme.get('tracks',[])
        need(isinstance(sprites,dict) and len(sprites)<=768,'invalid sprites')
        need(isinstance(backdrops,list) and len(backdrops)<=4096,'invalid backdrops')
        if 'backdropLabels' in theme:
            captions=theme['backdropLabels']
            need(isinstance(captions,list) and len(captions)==len(backdrops) and
                 all(isinstance(x,str) and x.strip() for x in captions),'backdrop label count')
        need(isinstance(tracks,list) and len(tracks)<=256,'invalid tracks')
        for path in [*sprites.values(),*backdrops]:
            need(isinstance(path,str) and path.startswith('Art/'),'invalid graphic')
            media(path)
            refs.add(path)
        if 'mix' in theme:
            mix=theme['mix']
            need(isinstance(mix,dict) and all(type(mix.get(k)) in (float,int) and 0<=mix[k]<=1 for k in
                 ('speech','effects','music')),'invalid mix')
        if 'cover' in theme:
            box=theme['cover']
            need(isinstance(box,dict) and all(type(box.get(k)) in (int,float) for k in ('top','width','left','caption')),'invalid cover')
            need(.25<=box['top']<=.7 and .36<=box['width']<=.96 and 0<=box['left']<=1 and box['left']+box['width']<=1
                 and 0<=box['caption']<=box['top'],'cover out of bounds')
        if 'guide' in theme:
            pages=theme['guide']
            need(isinstance(pages,list) and len(pages)<=64,'invalid guide')
            for page in pages:
                for k in ['title','body']:string(page.get(k),'guide '+k)
        if 'creditPages' in theme:
            pages=theme['creditPages']
            need(isinstance(pages,list) and len(pages)<=256 and all(x in sprites for x in pages),'credit page missing')
        if 'intro' in theme:
            film=theme['intro']
            need(isinstance(film,dict) and isinstance(film.get('path'),str) and film['path'].startswith('Movie/'),'invalid film')
            media(film['path'])
            refs.add(film['path'])
            cues=film.get('cues',[])
            need(isinstance(cues,list) and len(cues)<=4096,'invalid cues')
            last=0
            for cue in cues:
                need(type(cue.get('start')) in (int,float) and type(cue.get('end')) in (int,float)
                     and last<=cue['start']<cue['end']<=86400,'overlapping cues')
                need(len(string(cue.get('text'),'empty caption').encode())<=4096,'oversize caption')
                last=cue['end']
        for group,prompt in theme.get('choicePrompts',{}).items():
            need(isinstance(group,str) and 1<=len(group.encode())<=64 and isinstance(prompt,list)
                 and len(prompt)==3 and all(isinstance(v,str) and v.strip() for v in prompt),'choice prompt')
        if 'standingShift' in theme:
            need(type(theme['standingShift']) in (int,float) and 0<=theme['standingShift']<=.5,'standing shift outside canvas')
        if 'centreFront' in theme:
            need(type(theme['centreFront']) is bool,'invalid centre layer order')
        slots=story.get('toggles',[])
        extra=theme.get('galleryToggles',[])
        need(isinstance(extra,list) and isinstance(slots,list) and len(slots)+len(extra)<=256,'invalid display switch count')
        known=set()
        for option in slots+extra:
            need(isinstance(option,dict) and integer(option.get('flag')) and type(option.get('enabled'))==bool,'invalid display switch')
            need(option['flag'] not in known and len(string(option.get('label'),'display switch'))<=96,'duplicate or invalid display switch')
            known.add(option['flag'])
        shared=theme.get('sharedGalleryFlags',[])
        need(isinstance(shared,list) and all(integer(f) and f in {s['flag'] for s in slots} for f in shared),'invalid shared gallery flag')
        separate=theme.get('sourceLayers',[])
        need(isinstance(separate,list) and len(separate)<=32768,'invalid layer list')
        for path in separate:
            need(string(path,'source layer').startswith('Art/'),'source layer outside Art')
            media(path)
            refs.add(path)
        library=theme.get('listening',[])
        need(isinstance(library,list) and len(library)<=32768,'listening library too large')
        clips=set()
        for take in library:
            need(isinstance(take,dict) and take.get('kind')in ('effect','take','sample','startup'),'listening type')
            name=string(take.get('key'),'listening clip')
            need(name not in clips and re.fullmatch('[a-zA-Z0-9][a-zA-Z0-9_.-]{0,95}',name),'listening clip key')
            clips.add(name)
            need(integer(take.get('ms')) and 0<take['ms']<=3600000,'listening duration')
            need(len(string(take.get('title'),'listening name'))<=140,'listening title too long')
            if 'sampleChannel' in take:
                ch=take['sampleChannel']
                need(take['kind']=='sample' and integer(ch) and 0<=ch<=255 and ch not in channel_samples,'invalid or duplicate sample channel')
                channel_samples[ch]=take['title']
            refs.add('SE/'+name+'.m4a')
        plates=theme.get('pictures',[])
        need(isinstance(plates,list) and len(plates)<=32768,'picture catalogue too large')
        for plate in plates:
            need(isinstance(plate,dict) and (plate.get('bg') or plate.get('layers')),'empty picture')
            frames(plate,refs)
            if 'details' in plate:
                stack=plate['details']
                need(isinstance(stack,list) and 1<=len(stack)<=64,'invalid picture steps')
                for step in stack:
                    need(isinstance(step,dict) and set(step)<={'layers','dim'} and type(step.get('dim',False)) is bool,
                         'invalid detail attributes')
                    need(isinstance(step.get('layers'),list) and 1<=len(step['layers'])<=24 and
                         all(isinstance(layer,dict) and isinstance(layer.get('path'),str) for layer in step['layers']),
                         'invalid detail layers')
                    frames(step,refs)
        for index,targets in [('pictureIndex',{p.get('bg')for p in plates if p.get('bg')}),
                              ('backdropIndex',set(backdrops))]:
            previews=theme.get(index,{})
            need(isinstance(previews,dict) and set(previews).issubset(targets),'orphaned thumbnail')
            for path in previews.values():
                need(isinstance(path,str) and path.startswith('Art/'),'invalid thumbnail')
                media(path)
                refs.add(path)
        cast=theme.get('cast',[])
        need(isinstance(cast,list) and len(cast)<=512,'too many portrait sets')
        for item in cast:
            string(item.get('name'),'portrait name')
            need(isinstance(item.get('poses'),list) and 1<=len(item['poses'])<=512,'portrait poses')
            need(isinstance(item.get('faces'),list) and len(item['faces'])<=512,'portrait faces')
            for piece in item['poses']+item['faces']:
                string(piece.get('name'),'portrait label')
                if 'preview' in piece:
                    preview=string(piece['preview'],'portrait thumbnail')
                    need(preview.startswith('Art/'),'invalid portrait thumbnail')
                    media(preview)
                    refs.add(preview)
                path=string(piece.get('path'),'portrait art')
                need(path.startswith('Art/'),path)
                media(path)
                refs.add(path)
        for track in tracks:
            need(isinstance(track,str) and re.fullmatch(r'[a-zA-Z0-9_.-]{1,160}',track),'track key')
            refs.add('BGM/'+track+'.m4a')
        for field in ('titleArt','messageArt','slotArt','choiceArt','stripArt'):
            if theme.get(field):
                need(theme[field].startswith('Art/'),field)
                refs.add(theme[field])
        for key,category in [('extrasBgm','BGM/'),('creditsBgm','BGM/'),('sampleEffect','SE/')]:
            if theme.get(key):
                need(re.fullmatch(r'[a-zA-Z0-9_.-]{1,160}',theme[key]),key)
                refs.add(category+theme[key]+'.m4a')
        if theme.get('titleBgm'):
            need(re.fullmatch(r'[a-zA-Z0-9_.-]{1,160}',theme['titleBgm']),'titleBgm')
            refs.add('BGM/'+theme['titleBgm']+'.m4a')
    for scene in story['scenes']:
        sid=string(scene['id'],'scene id')
        need(sid not in scenes,'duplicate chapter '+sid)
        scenes.add(sid)
        string(scene['title'],sid)
        if 'section' in scene:string(scene['section'],sid)
        need(type(scene.get('available',True))==bool and isinstance(scene['lines'],list),sid)
        if scene.get('available',True):available.add(sid)
        else:need(not scene['lines'] and not scene.get('choices') and not scene.get('next'),'inactive chapter has content: '+sid)
        for row in scene['lines']:
            lid=string(row['id'],'line id')
            need(lid not in ids,'duplicate line '+lid)
            ids.add(lid)
            string(row['zh'],'missing text '+lid)
            for attr in ('name','ja','nameJa','place','effect','voice','voiceRole','bgm','se','bg'):
                if attr in row:need(isinstance(row[attr],str),'bad '+attr+' '+lid)
            if 'screenColor' in row:
                need(integer(row['screenColor']) and 0<=row['screenColor']<=0xffffff,'transition color '+lid)
            if 'localSpeech' in row:
                plan=row['localSpeech']
                need(isinstance(plan,dict) and plan.get('project')==story['id'] and plan.get('id')==lid,'speech source '+lid)
                need(row.get('voice') and plan.get('take')==row['voice'] and row.get('ja'),'speech recording '+lid)
                need(plan.get('caption')==row['zh'] and plan.get('actor')==(row.get('voiceRole') or row.get('name') or row.get('nameJa')),'speech binding '+lid)
                need(1<=len(string(plan.get('input'),'speech text'))<=72 and
                     re.fullmatch('[0-9a-f]{64}',string(plan.get('sourceSHA256'),'speech digest')),'speech digest '+lid)
            if 'voiceChannel' in row:
                need(integer(row['voiceChannel']) and 0<=row['voiceChannel']<=255,'voice group '+lid)
                if row.get('voice') and row['voiceChannel'] and scene.get('available',True):
                    who=(row.get('voiceRole') or row.get('name') or row.get('nameJa') or '').strip()
                    if who:channel_identities.setdefault(row['voiceChannel'],set()).add(who)
            frames(row,refs)
            if 'insert' in row:
                insert=row['insert']
                need(isinstance(insert,dict) and ('flag' not in insert or integer(insert['flag'])),lid)
                steps=insert.get('steps')
                need(isinstance(steps,list) and 1<=len(steps)<=64,lid)
                for step in steps:
                    need(integer(step.get('milliseconds')) and 40<=step['milliseconds']<=12000,lid)
                    need(isinstance(step.get('layers'),list) and 1<=len(step['layers'])<=24,lid)
                    frames(step,refs)
            if 'variant' in row:
                a=row['variant']
                need(integer(a['flag']) and integer(a['value']),lid)
                if 'clear' in a:need(type(a['clear']) is bool,'invalid clear flag')
                frames(a,refs)
            for attr,folder in [('se','SE'),('bgm','BGM'),('voice','Voice/ja')]:
                if row.get(attr):
                    need(re.fullmatch(r'[a-zA-Z0-9_.-]{1,160}',row[attr]),lid)
                    path=folder+'/'+row[attr]+'.m4a'
                    if attr=='voice':voices.add(row[attr])
                    else:refs.add(path)
    sample_roles=set()
    for ch,role in channel_samples.items():
        if ch:
            need(channel_identities.get(ch)=={role} and role not in sample_roles,'wrong sample role for channel '+str(ch))
            sample_roles.add(role)
    need(ids and story.get('start',story['scenes'][0]['id']) in available,'missing start')
    for sc in story['scenes']:
        if 'interlude' in sc:need(type(sc['interlude'])==bool,'bad scene kind')
        if 'next' in sc:need(sc['next'] in available and not sc.get('choices'),sc['id'])
        for opt in sc.get('choices',[]):
            need(opt['target'] in available,sc['id'])
            string(opt['label'],sc['id'])
    for toggle in story.get('toggles',[]):
        need(integer(toggle['flag']) and type(toggle['enabled'])==bool,'invalid setting')
        string(toggle['label'],'setting label')
    if 'flow' in story:
        flow=story['flow'];code=flow['code']
        def target(x):
            need(integer(x) and 0<=x<len(code),'unknown pc '+str(x))
        target(flow['start'])
        if flow.get('additional') is not None:target(flow['additional'])
        for sid,pc in flow['entries'].items():
            need(sid in available,'unknown chapter '+sid);target(pc)
        seen=set()
        stop_keys=set()
        for pc,op in enumerate(code):
            kinds=set(op)&{'choices','line','set','add','target','end','unavailable'}
            need(len(kinds)==1,'invalid opcode '+str(pc))
            kind=kinds.pop()
            if kind=='line':
                need(op['line'] in ids,op['line'])
                seen.add(op['line'])
            if 'stopKey' in op:
                key=op['stopKey']
                need(kind in ('choices','end','unavailable') and integer(key) and key>=0 and key not in stop_keys,'invalid save anchor')
                stop_keys.add(key)
            if 'preset' in op:
                need(kind=='choices' and len(op['choices'])==2 and len(string(op['preset'],'preset').encode())<=64,'bad branch preset')
            if kind=='choices':
                need(1<=len(op['choices'])<=64,'invalid menu size')
                for opt in op['choices']:
                    target(opt['target']);string(opt['label'],pc);tests(opt.get('tests',[]),pc)
            if kind in ('set','add'):need(integer(op[kind]) and integer(op['value']),pc)
            if kind in ('end','unavailable'):need(op[kind] is True,pc)
            if kind=='target':target(op['target']);tests(op.get('tests',[]),pc)
            if kind in ('line','set','add') or op.get('tests'):target(pc+1)
        recovery=flow.get('legacyMenus',[])
        need(isinstance(recovery,list) and len(recovery)<=128,'invalid old save menu list')
        for menu in recovery:
            need(isinstance(menu,dict) and set(menu)=={'stopKey','choices'},'invalid old save menu')
            k=menu['stopKey']
            need(integer(k) and k>=0 and k not in stop_keys,'old save key conflict')
            stop_keys.add(k)
            need(isinstance(menu['choices'],list) and 1<=len(menu['choices'])<=64,'bad old save choices')
            for opt in menu['choices']:
                need(isinstance(opt,dict) and set(opt)=={'label','target'},'invalid old save choice')
                need(len(string(opt['label'],'previous label').encode())<=512,'old save label too long')
                target(opt['target'])
        for sc in story['scenes']:
            if sc['id'] in flow['entries']:
                need(all(x['id'] in seen for x in sc['lines']),'unreferenced line in '+sc['id'])
    recalls=story.get('theme',{}).get('recalls',[])
    need(isinstance(recalls,list) and len(recalls)<=4096,'invalid chapter replay catalogue')
    keys=set()
    reserved={c['flag'] for c in story.get('toggles',[])}
    for route in recalls:
        need(isinstance(route,dict),'invalid replay')
        rid=project(route.get('id'))
        need(rid not in keys,'duplicate replay')
        keys.add(rid)
        need(len(string(route.get('group'),'replay group'))<=64 and integer(route.get('number'))
             and 1<=route['number']<=4096,'invalid replay group')
        sections=route.get('chapters')
        need(isinstance(sections,list) and 1<=len(sections)<=16 and
             all(isinstance(s,str) and s in available for s in sections),'unknown replay chapter')
        flags=route.get('flags')
        need(isinstance(flags,dict) and len(flags)<=64 and
             all(isinstance(k,str) and re.fullmatch(r'(?:0|[1-9][0-9]{0,8})',k) and int(k) not in reserved
                 and integer(v) and -1_000_000<=v<=1_000_000 for k,v in flags.items()),'invalid replay flags')
    for path in refs:media(path)
    return dict(project=story['id'],scenes=len(scenes),active=len(available),lines=len(ids),voice_keys=len(voices)),refs,voices,ids,scenes
def local(root,rel):
    parts=prefix(rel)
    f=root
    for part in parts:
        f=f/part
        need(not f.is_symlink() and not getattr(f,'is_junction',lambda:False)(),rel)
    need(f.is_file() and f.resolve().is_relative_to(root.resolve()),'missing '+rel)
    return f
def loadbook(root):
    if (root/'book.json').is_file():
        meta=dec(local(root,'book.json').read_bytes())
        order=meta.pop('chapters')
        need(all(k.startswith('Chapters/') and k.endswith('.json') for k in order),'bad chapter list')
        meta['scenes']=[dec(local(root,k).read_bytes()) for k in order]
        if meta.pop('useFlowFile',False):meta['flow']=dec(local(root,'flow.json').read_bytes())
        return meta
    return dec(local(root,'story.json').read_bytes())
def locale(doc,ids=None,scenes=None):
    need(doc and not set(doc)-{'lines','titles'},'unknown locale section')
    need(doc.get('lines') or doc.get('titles'),'empty locale')
    for lid,entry in doc.get('lines',{}).items():
        need(ids is None or lid in ids,'unknown line '+lid)
        need(entry and not set(entry)-{'text','name'},lid)
        for text in entry.values():string(text,lid)
    for sid,name in doc.get('titles',{}).items():
        need(scenes is None or sid in scenes,'unknown chapter '+sid);string(name,sid)
def content(root):
    story=loadbook(root)
    stats,refs,voices,_,_=validate(story)
    files={'story.json':enc(story)}
    for path in sorted(refs):files[path]=local(root,path)
    for name in sorted(voices):
        options=['Voice/'+lang+'/'+name+'.m4a' for lang in ('ja','zh')]
        need(any((root/p).is_file() for p in options),'missing voice '+name)
        for path in options:
            if (root/path).exists():files[path]=local(root,path)
    return files,stats
def patch(directory,proj,book=None):
    project(proj)
    lineids=scenes=None
    if book:
        stats,_,_,lineids,scenes=validate(loadbook(book))
        need(stats['project']==proj,'patch belongs to another project')
    files={}
    for p in sorted(directory.rglob('*')):
        if not p.is_file():continue
        rel=p.relative_to(directory).as_posix()
        path=local(directory,rel)
        if rel in ('Locales/zh.json','Locales/ja.json'):
            d=dec(path.read_bytes());locale(d,lineids,scenes);files[rel]=enc(d)
        else:media(rel);files[rel]=path
    return files
def opened(data):
    return io.BytesIO(data) if isinstance(data,bytes) else Path(data).open('rb')
def transfer(src,n=None,dest=None):
    digest=hashlib.sha256()
    total=0
    while n is None or total<n:
        chunk=src.read(MIB if n is None else min(MIB,n-total))
        if not chunk:break
        digest.update(chunk);total+=len(chunk)
        if dest:dest.write(chunk)
    return total,digest.hexdigest()
def paths_ok(items,mode):
    need(mode in ('full','patch') and 0<len(items)<=120000,'invalid manifest')
    names=set()
    for e in items:
        path=e['path']
        if path not in ({'story.json'} if mode=='full' else {'Locales/zh.json','Locales/ja.json'}):media(path)
        norm=key(path)
        need(norm not in names,'duplicate path '+path)
        names.add(norm)
        need(integer(e['size']) and 0<e['size']<=512*MIB and re.fullmatch('[0-9a-f]{64}',e['sha256']),path)
        if path=='story.json':need(e['size']<=192*MIB,'story too large')
    if mode=='full':need('story.json' in names,'no story.json')
def build(path,files,proj,mode='full'):
    entries=[]
    for name,data in sorted(files.items()):
        with opened(data) as stream:size,digest=transfer(stream)
        entries.append(dict(path=name,size=size,sha256=digest))
    paths_ok(entries,mode)
    header=enc(dict(mode=mode,project=project(proj),files=entries))
    need(len(header)<=32*MIB,'oversize manifest')
    path=Path(path);path.parent.mkdir(exist_ok=True,parents=True)
    tmp=None
    try:
        with tempfile.NamedTemporaryFile(dir=path.parent,delete=False) as output:
            tmp=Path(output.name)
            output.write(MAGIC+struct.pack('<Q',len(header))+header)
            for entry in entries:
                with opened(files[entry['path']]) as src:n,sha=transfer(src,dest=output)
                need(n==entry['size'] and sha==entry['sha256'],'source changed: '+entry['path'])
        os.replace(tmp,path)
    finally:
        if tmp and tmp.exists():tmp.unlink()
    return {'mode':mode,'files':len(files),'bytes':path.stat().st_size}
def verify(path):
    with Path(path).open('rb') as f:
        need(f.read(8)==MAGIC,'invalid header')
        length,=struct.unpack('<Q',f.read(8));need(0<length<=32*MIB,'manifest too large')
        meta=dec(f.read(length));items=meta['files'];mode=meta['mode'];project(meta['project'])
        paths_ok(items,mode)
        stats={}
        names={item['path'] for item in items}
        for item in items:
            name=item['path']
            isjson=name.endswith('.json')
            static=io.BytesIO() if isjson else None
            n,sha=transfer(f,item['size'],static)
            need(n==item['size'] and sha==item['sha256'],'damaged '+name)
            if name=='story.json':
                stats,refs,voices,_,_=validate(dec(static.getvalue()))
                need(stats['project']==meta['project'],'id mismatch')
                need(refs.issubset(names),'missing references '+str(sorted(refs-names)[:2]))
                for voice in voices:need(any('Voice/'+lang+'/'+voice+'.m4a' in names for lang in ('ja','zh')),voice)
            elif isjson:locale(dec(static.getvalue()))
        need(f.read(1)==b'','trailing bytes')
    return dict(mode=mode,files=len(items),**stats)
def main():
    cli=argparse.ArgumentParser(description=__doc__)
    commands=cli.add_subparsers(dest='op',required=True)
    v=commands.add_parser('verify');v.add_argument('path',type=Path)
    for op in ('check','pack','patch'):
        q=commands.add_parser(op);q.add_argument('root',type=Path)
        if op!='check':q.add_argument('out',type=Path)
        if op=='patch':
            q.add_argument('--project',required=True);q.add_argument('--base',type=Path)
    opts=cli.parse_args()
    if opts.op=='verify':stats=verify(opts.path)
    elif opts.op=='patch':
        files=patch(opts.root,opts.project,opts.base)
        stats=build(opts.out,files,opts.project,'patch')
    else:
        files,stats=content(opts.root)
        if opts.op=='pack':stats.update(build(opts.out,files,stats['project']))
    print(json.dumps(stats,ensure_ascii=False))
if __name__=='__main__':
    try:main()
    except (ValueError,OSError,KeyError,TypeError,IndexError,struct.error) as err:
        print('Error:',err,file=sys.stderr)
        sys.exit(1)
