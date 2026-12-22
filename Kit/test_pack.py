import ffpack as kit
from pathlib import Path
import copy,tempfile, unittest,struct,json
EXAMPLE=Path(__file__).resolve().parent/'Examples'
class PackTests(unittest.TestCase):
    def setUp(self):
        self.folder=tempfile.TemporaryDirectory()
        self.addCleanup(self.folder.cleanup)
        self.out=Path(self.folder.name)/'example.ffpack'
        self.root=EXAMPLE/'Clock'
        self.story=kit.loadbook(self.root)
    def test_roundtrip(self):
        files,stats=kit.content(self.root)
        self.assertEqual(stats['lines'],4)
        kit.build(self.out,files,stats['project'])
        first=self.out.read_bytes()
        self.assertEqual(kit.verify(self.out)['active'],3)
        kit.build(self.out,files,stats['project'])
        self.assertEqual(first,self.out.read_bytes())
        self.assertEqual(first[:8],b'FFPACK01')
        length=struct.unpack('<Q',first[8:16])[0]
        self.assertEqual(len(kit.dec(first[16:16+length])['files']),1)
    def test_atlas(self):
        data=copy.deepcopy(self.story)
        data['theme']={'style':'original','sprites':{'title':'Art/menu/title.png'},
                       'tracks':['track01'],'backdrops':['Art/sky.png']}
        _,refs,*_=kit.validate(data)
        self.assertTrue({'Art/menu/title.png','Art/sky.png','BGM/track01.m4a'}.issubset(refs))
        for key,bad in [('sprites',{'oops':'Art/../outside.png'}),('tracks',['../../']),('backdrops',['file://a.png'])]:
            unsafe=copy.deepcopy(data)
            unsafe['theme'][key]=bad
            with self.assertRaises(ValueError):kit.validate(unsafe)
    def test_optional_media(self):
        t=self.story
        piece=dict(path='Art/coat.png',name='coat')
        t['theme']=dict(style='original',cast=[dict(name='M',poses=[piece],faces=[])],
            intro=dict(path='Movie/intro.mp4',cues=[dict(start=1,end=2,text='At the lighthouse')]),
            cover=dict(top=.53,left=.03,width=.55,caption=.46))
        row=t['scenes'][0]['lines'][0]
        row['layers']=[dict(path='Art/rain.png',tests=[dict(flag=21,op='!=',value=0)])]
        row['insert']=dict(steps=[dict(milliseconds=70,layers=[dict(path='Art/blink.png')])])
        _,refs,*_=kit.validate(t)
        self.assertEqual(refs,{'Art/coat.png','Movie/intro.mp4','Art/rain.png','Art/blink.png'})
        for name in ['Movie/../a.mp4','Movie/intro.mov','Movie/a.mp4/a.mp4','Movie/.mp4','Movie/one.mp4\\x']:
            with self.assertRaises(ValueError):kit.media(name)
        row['insert']['steps'][0]['milliseconds']=0
        with self.assertRaises(ValueError):kit.validate(t)
        row.pop('insert')
        t['theme']['intro']['cues'].append(dict(start=1.5,end=2.5,text='Overlapping'))
        with self.assertRaises(ValueError):kit.validate(t)
        t['theme'].pop('intro')
        row['layers'][0]['tests'][0]['op']='bad'
        with self.assertRaises(ValueError):kit.validate(t)

    def test_replay_segments(self):
        t=copy.deepcopy(self.story)
        cue=dict(id='short',group='Clock',number=1,chapters=[s['id'] for s in t['scenes'][:2]],flags={'2':0})
        t['theme']=dict(style='original',recalls=[cue])
        t['toggles']=[dict(flag=212,label='Glass',enabled=True)]
        kit.validate(t)
        for entries in [[cue,cue],[dict(cue,chapters=['bad'])],[dict(cue,chapters=[])],
                        [dict(cue,flags={'212':1})],[dict(cue,id='a/../b')],[dict(cue,flags={'012':1})]]:
            t['theme']['recalls']=entries
            with self.assertRaises(ValueError):kit.validate(t)

    def test_gallery_sequences(self):
        t=copy.deepcopy(self.story)
        detail=dict(layers=[dict(path='Art/hand.png',tests=[dict(flag=31,op='==',value=1)])],dim=True)
        picture=dict(bg='Art/clock.png',details=[detail])
        t['theme']=dict(style='original',pictures=[picture])
        self.assertEqual(kit.validate(t)[1],{'Art/clock.png','Art/hand.png'})
        for bad in [[],[detail]*65,[{}],[dict(detail,dim=3)],[dict(detail,layers=[])],
                    [dict(detail,layers=[None])],[dict(detail,layers=[dict(path='Art/../bad.png')])]]:
            picture['details']=bad
            with self.assertRaises(ValueError):kit.validate(t)

    def test_original_previews(self):
        t=copy.deepcopy(self.story)
        t['theme']=dict(style='original',pictures=[dict(bg='Art/harbor.png')],backdrops=['Art/sky.png'],
            pictureIndex={'Art/harbor.png':'Art/cover.png'},backdropIndex={'Art/sky.png':'Art/thumb.png'},
            cast=[dict(name='Test',poses=[dict(name='A',path='Art/pose.png')],
                  faces=[dict(name='B',path='Art/face.png',preview='Art/tiny.png')])])
        _,refs,*_=kit.validate(t)
        self.assertEqual(len(refs),7)
        for index,key in [('pictureIndex','Art/bad.png'), ('backdropIndex','Art/bad.png')]:
            bad=copy.deepcopy(t)
            bad['theme'][index][key]='Art/thumb.png'
            with self.assertRaises(ValueError):kit.validate(bad)
        t['theme']['cast'][0]['faces'][0]['preview']='Art/../x.png'
        with self.assertRaises(ValueError):kit.validate(t)
    def test_catalogue(self):
        t=self.story
        t['theme']=dict(style='original',standingShift=0.1875,centreFront=False,
                        pictures=[dict(bg='Art/pier.png',layers=[dict(path='Art/day.png')])])
        _,refs,*_=kit.validate(t)
        self.assertEqual(refs,{'Art/day.png','Art/pier.png'})
        for key,value in [('standingShift',0.7),('centreFront',1),('pictures',[{}]),
                          ('pictures',[{'bg':'Art/../outside.png'}])]:
            bad=copy.deepcopy(t)
            bad['theme'][key]=value
            with self.assertRaises(ValueError):kit.validate(bad)
    def test_canvas(self):
        a=copy.deepcopy(self.story)
        for dims in ((960,540),(640,480),(1280,720),(1920,1080),(3840,2160)):
            a['canvas']=dict(zip(['width','height'],dims))
            kit.validate(a)
        for dims in ((0,480),(True,512),(12000,1080),(6000,6000),(1080.0,1440)):
            a['canvas']=dict(zip(['width','height'],dims))
            with self.assertRaises(ValueError): kit.validate(a)
    def test_locale(self):
        p=kit.patch(EXAMPLE/'Polish',self.story['id'],self.root)
        kit.build(self.out,p,self.story['id'],'patch')
        self.assertEqual(kit.verify(self.out)['mode'],'patch')
        with self.assertRaises(ValueError):kit.patch(EXAMPLE/'Polish','org.example.wrong',self.root)
        with self.assertRaises(ValueError):kit.locale({'lines':{'bogus':{'text':'unknown'}}},{'good'})
    def test_data_integrity(self):
        data=kit.enc(self.story)
        kit.build(self.out,{'story.json':data},self.story['id'])
        raw=self.out.read_bytes()
        for bad in (raw[:-1],raw+b'!',raw[:-1]+b'X',b'0'+raw[1:]):
            self.out.write_bytes(bad)
            with self.assertRaises(ValueError):kit.verify(self.out)
    def test_paths(self):
        for name in ('/Art/file.png','Art/../private.png','Art/.dir/file.png','Voice/zh/name.aac',
                     'Art/file.exe','Art/file.png:alt','Art/name\\file.png','Art/./file.png'):
            with self.assertRaises(ValueError):kit.media(name)
        with self.assertRaises(ValueError):
            kit.build(self.out,{'Art/test.png':b'a','Art/TEST.png':b'b'},self.story['id'],'patch')
    def test_structure(self):
        s=self.story
        new=copy.deepcopy(s)
        new['scenes'][0]['choices'][0]['target']='missing'
        with self.assertRaises(ValueError):kit.validate(new)
        new=copy.deepcopy(s)
        new['scenes'][1]['lines'][0]['id']='p.1'
        with self.assertRaises(ValueError):kit.validate(new)
        with self.assertRaises(ValueError):kit.dec(b'{"k":1,"k":2}')
    def test_control_flow(self):
        s=self.story
        s['flow']={'start':0,'entries':{'pier':0},'code':[{'line':'p.1'},{'set':2,'value':0},
            {'target':3,'tests':[{'flag':2,'op':'==','value':0}]},{'line':'p.2'},{'end':True}]}
        kit.validate(s)
        s['flow']['code'][2]['target']=5
        with self.assertRaises(ValueError):kit.validate(s)
if __name__=='__main__':unittest.main()
