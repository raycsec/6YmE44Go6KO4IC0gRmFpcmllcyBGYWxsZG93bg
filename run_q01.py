"""Neutral test receiver. Trusted controller callbacks only. No launcher or receipt writer."""
import hashlib,json,plistlib,re,secrets,uuid
from dataclasses import dataclass
from pathlib import Path
def sha(data):return hashlib.sha256(data).hexdigest()


TARGET = 'FairiesUITests'
SUBSET = ('testQ01HomePrompt', 'testQ01HelpParent')
HOME = 'testQ01HomePrompt'
UI = 'Tests/FairiesUITests.swift'
CHOICES = ('cancel', 'confirm')
FAMILIES = ('iPhone', 'iPad')
BLOCKS = ('ambiguous', 'button', 'clipped', 'count', 'cursor', 'inactive', 'lost', 'menu-group', 'missing', 'occlusion', 'overlap', 'process', 'rebound', 'scroll', 'unchanged', 'unreachable')
METHOD_PREFIX = {'testQ01HomePrompt': 'Q01-HOME-2 ', 'testQ01HelpParent': 'Q01-HELP-2 '}
APPROVED = 'edd6ade4409df24fbd45dc6b1c1271f9cca852f6b0d5cc5a8a71b873d3710cdb'
PORTABLE = '05cc7d1ef820a8af0bf174621ad147045f8d9912f31d451a4f96ca094a3d1bdb'

PLAN=json.loads('{"app":"cc5656a0e53c6bd486f1bee0156b62e5d3b90c7d232f6d4beab8d0f422b052b5","entry":{"testQ01HelpParent":{"file":"Tests/FairiesUITests.swift","line":1160,"method":"testQ01HelpParent","qualified":"FairiesUITests/FairiesUITests/testQ01HelpParent"},"testQ01HomePrompt":{"file":"Tests/FairiesUITests.swift","line":1157,"method":"testQ01HomePrompt","qualified":"FairiesUITests/FairiesUITests/testQ01HomePrompt"}},"hashes":{"Assets.xcassets/AppIcon.appiconset/Contents.json":"d93f046527ef836abb9875ec1ef3465b1230a7e414c00e54e07ed03b2d085159","Assets.xcassets/AppIcon.appiconset/Icon.png":"9087966712ca2febc19ed98adc3d20848e9d95d0f40b88497fdace4a08f8fc92","Assets.xcassets/Contents.json":"a3393322cd7b4c1e0aa93bebe09abaa91ad891290d1225b0b5d10b5c6f216025","Content/README.txt":"3c40a334e05f222ece551e4c5fe3b49b13e9bd67e5fc00d5d5b3a914b80deaea","Fairies.xcodeproj/project.pbxproj":"1bdeacf575d65869cd2f6dfac0902fe29c4524a96169ac4c8c3b9b157b14c0de","Fairies.xcodeproj/xcshareddata/xcschemes/Fairies.xcscheme":"327d032bfb0d52c3aac6bebf0a229c077666d6200e034af868f96249dbd64264","Fairies.xcodeproj/xcshareddata/xcschemes/FairiesChecks.xcscheme":"5506067408b959486064e8b1abed5b1f63f9e74dd4789653c41d52818993ad5b","Info.plist":"98594b46f1259379f17321c6649793f076ab7417b73ec0d9b73d9446c932201a","Settings.bundle/Root.plist":"d23d7e9a3b7b24f76889ff6c24d844382933116d6d9e0817a5293198f170167d","Settings.bundle/ja.lproj/Root.strings":"b0b90035be2e906122ebee98cd3c9b240b7224b42244e31e9a5e660b791296df","Settings.bundle/zh-Hans.lproj/Root.strings":"4da26aa623a6e5ac91b2700264d69b1a01e059d2fc14e63b323cb993cef0a53f","Sources/AdaptiveFrame.swift":"3e4cf4e580156230936c84f44bebb65c3d029faba7475eb6327f38bcf5a1ea17","Sources/AdaptiveLayout.swift":"128cd8566c5e765c74903919f15a2cb2cccc4a45e3785fbf8fe1b326326f7fe4","Sources/ArtCollection.swift":"efbeb157a65830a892b9e519b23e4af1e0bc7ac97ef1f298869963b7ad81159e","Sources/ArtworkMenu.swift":"4ae23665b8c97cbd4a273d6ca84c4ab89345c74e05de6ae53f0c2dc2929c5bd8","Sources/AudioRack.swift":"e70e8821ac0cb6f16d241de8c53c12cb2bce901e17a2c43c29c88696641d1c71","Sources/AutomaticMeter.swift":"81276e9f86a94cb469d7f44670a4919ec9a522d1d9183c8a3e5640bb8fa0f99d","Sources/CanvasGPU.metal":"f846fd3835732995b9713e566fc11e2571ec0191ceeae54ad785c99871a9c38c","Sources/ClassicCover.swift":"214358f19e5a0c172767f5222a3dde0007cdeca8254075a043b9bedb474c5315","Sources/ClassicFiles.swift":"e5a903631ce043fbd5ee209720b6b65380650707476b8ad38aed68c1210c2248","Sources/ClassicReader.swift":"c9215d5c9f20597152a279032d12f3420834b29e90db03a07a6665456af1f8b2","Sources/ClassicSkin.swift":"91dd50b06e39a1b1b90780d62334387f0ea48557982eb0b785671dd769cfacd5","Sources/CloudSaveLedger.swift":"2b43f446b3efd61245dc042f61b1a8836e55f73ffa678af25e4836fcda122eb8","Sources/CloudSaves.swift":"0af6334b2db0bf4bd23647c8e9547bc24ea2f19c5afac1f8a8dd28be82f61119","Sources/Demo.swift":"034f44744d4eeba44a2471e5648e7c6a18392d54af48205f9f175d21b698f941","Sources/ExportGrid.swift":"03933d536501a95761343e35d4dc6d6b943977dc961875a2dbad83f2a7e7fc83","Sources/FairiesApp.swift":"599f18fda6c78e5d0aaefcdeed02ca8b59fbca5e7c1692e24d95e30906b151d0","Sources/FilmPlayer.swift":"28e8bb9152e836c2e800b07c0cde091c9d62817e1cd2e000603e621d6b5cc33f","Sources/HalfRows.h":"707d712b80f3fcd7539aa5c6ebc5db9717c42d9faabc6316902590579e6311e2","Sources/IllustratedPage.swift":"3c803877c1ac2ef9d04e3b7cc2ab3a136e614a151db13b41b121170aacfc6d7e","Sources/InterfaceText.swift":"903b111a956cf1eb03f46dc71b14e9aac3d4452ddd64881d292cc76bfff43afd","Sources/Library.swift":"4a7c81d88ab03698023a47a9b608a3bf9a32bbc89f8e7ac84757bf4e9be6bb37","Sources/LiveVoiceOutput.swift":"e7eb49b695fe826abfab5a48ab50177d5525d5ab7f6d53dbbd279d96439b7752","Sources/MediaPaths.swift":"facd2245b628c4d4743c00fe822b282639d49e713388a39abd486e68f5d57ab0","Sources/MediaStage.swift":"049e8d92111fd29b272e56f24ae1eaffe959b83efc54156696f300042d4c5021","Sources/MediaVolumeFeedback.swift":"8b8e666fe746c32d4192cd43e9a9bc21b5f89e59d926acb21e9d72b3f721426e","Sources/MenuWorkarea.swift":"589bca1f02c4b7b966c05605a7b21a78568875a01f732fd88583575d9fb9c84f","Sources/MetalStage.swift":"3a3708fbf281eee9701fb7d1a7d18cdd594e83d4009d588ac27e2ce7a773c880","Sources/Narration.swift":"1e8b139c378bc1e5b034fcbd1574df264882584813e06849a31bf4bd5c034bde","Sources/OriginalControls.swift":"c747be8887e2062b2cffee537c6eff5744b3f9b8f180b80306803c9e7d2e9469","Sources/OriginalExtras.swift":"db2f7bf7cba2e86f9bfdedcd10260f32716c2088c10bdbbf1ddf29a05d5fa9f3","Sources/OriginalPanels.swift":"1b6d32cfd047b89eb5cb30e76357de99c390c2c2003e24b30318536410acc664","Sources/OriginalSettings.swift":"53dd40a684aca600e390c94f4d30e532bc1a806f7e21c1bde9275300314f914b","Sources/OutsideControls.swift":"1c36d94d15ace558fab2091d52b7ca86e5b9a8c0758b1eeb133af9d343f885cd","Sources/PacGraphic.swift":"fe691e03e704dad8b674d4b8eedfd413e5ca94798f8cef119e0e501d4c178e0a","Sources/PackInstaller.swift":"ad7cbf6f56393123da4394ae6c13b378bdf5ccd68af5d24e274f7acd45cdb47b","Sources/PortraitRoom.swift":"5babb2271e54f25e94d681da90bc55621cb3f6c15109ee7694d6d764a80bb87c","Sources/Preferences.swift":"31a8496bb25e88128ca3118d8ddbfa4c371c723b91a2a1af5b3ebceef850561a","Sources/ProfileDocuments.swift":"709b5986cd3bc246ee9935b7fa6460b8602059453ca0147346d665bf80019c3b","Sources/ProfileStore.swift":"43a2633840d5b1ad418405ff93932d151071558b034063a74d0e965fa4e8bb75","Sources/ProgressJournal.swift":"cad7e45b98007647d02c298047fff83b03055db6ebc01584b0ec29750408b1cf","Sources/ReaderCore.swift":"62ad77611dbe7e251375d9e34a61a6314aeb9501eacfef8f0e3f3c7642d8595c","Sources/ReaderInput.swift":"f9e44294cf39cee0c30af5d034543b55c31b5f9d4e44f1c3de2c51f785903ecc","Sources/Reading.swift":"6c397d31bf5e5d76c070410dac1ce8ac91b8b7b326a6aa81e2ebbbcdaed212d2","Sources/RenderBudget.swift":"1b4d01a4532c0f4f0003f2a4330a6a959eed25e7b8faac251eb3df14e4bf37ab","Sources/RenderCore.swift":"00732aa115c9ed6555fa7ef1282bcac2620baae5cbfe555ac481ab7831f1d76e","Sources/SaveBank.swift":"70e04435880abefa8fe0e58a65b1be075f75785acc128f661f04ca4f7e8b1ccc","Sources/SaveTransfer.swift":"d69c97231056d58db3da4ad6af8e04e74ca90e9fdf944d82798ddf66bf046660","Sources/SceneExport.swift":"e4b3c5c9c359dc94fef695dd0cf6e3add4f400f8c9baba4b357b343cba41c2db","Sources/Settings.swift":"698781abc80dd9acfc181af944183a34f6f9ec1a04351ad4bbbaff7ee866a68a","Sources/SharedModelStore.swift":"d0244b5dfcc2d9aae34a1f2c4b12b232ac9683bc79044ff63d4c058def74dc75","Sources/Shelf.swift":"992f292fbc76482e10c3cda98c7820b3bfdab29f37520065dfe7ffbad50de208","Sources/ShelfInteraction.swift":"ae439da68998aabf3256972d51c236154d21e76c5c7b04e81dc09d2063f8ae06","Sources/ShelfPaging.swift":"d3a013dd223315a63de4e7d7768005219b6131c1420c8f5d2c5ec6c2ca2cdedf","Sources/SimulatorChecks.swift":"352796f1db0f0e165a2f3dd85a8b0ca0ee61139465002b0663a8e95235dc208a","Sources/SpeechQueue.swift":"d7f31e8d4797e225af0f216d36b327b8e5d787c21263ce0ebf70a82b64786d23","Sources/SpeechWorkshop.swift":"6b89642482d031f48bf67aeb4f60a4407632ab3feeb5176ca089aefc2d10a73e","Sources/Stage.swift":"7eb7578677eab82bb9bd4319de1d8622098fcd82aeb99e99f4627a5267cea192","Sources/StorageActions.swift":"d493ac3039ba8c68323b8e64c05f68f54b0b129b2ceb4fd287caa933ef62d821","Sources/StorageRequests.swift":"c9473f6d1cae030199f1e52a549661d5d91686fb4e19ca2a06d713a76926c78d","Sources/StorageShortcuts.swift":"1b4ae3087623ddee959bb81b9b7dba094daee16e10d003d474e7a19cc2993692","Sources/Story.swift":"a10abaef5b94a88072599f410860b2eace52e02117eaf2f19b8fdd25c27f4b92","Sources/StoryArt.swift":"a7f13b36a2c54f8a27b7aa16cfeab542c7e331c10002511179429476abaf9a01","Sources/StoryCollection.swift":"1b7f54c9ff55e235ad93f6d033983d61e777416df0685a4e1849943221115cbc","Sources/StoryDecoder.swift":"b55d45b189e484d675cad7467347a841a5fd440cf96bd03ae6914863bad4b5cf","Sources/StoryIndex.swift":"b7dd94bdedfe4e2c950e7290b1c9cadbf15434eb5454af2183d623ee62969475","Sources/StoryProgram.swift":"6cc8480bbe96471d704cc0049337357727c25bdae85c41f790e2d06783e162c1","Sources/StoryStage.swift":"36ce72d2665fe661951a4a1a2c81619f6787668bdad9ae2c05b82233290f5bb9","Sources/StoryTheme.swift":"7a0f1a74af75025965057fa2e2d4be84539478af08c0aab5da77d111d8e77224","Sources/SubtitlePages.swift":"70a56263a5b6fa244387d6a3280c38383140d249b632947641e045744be9ffbc","Sources/SystemSound.swift":"7e4249a44e4c65ef1d1e1cc40c14a025c2c4310a25bb991893207c45898cff53","Sources/VSANETalker.swift":"e1850fcc2953a8a4909c5222480b1937c39ab56a36a0914e113297a59a453cb2","Sources/VSAudio.swift":"14cd887abfc09571e15340115435adbe34c071c10e7bb73bf8cd8e98c5a2c8b1","Sources/VSContour.swift":"f73bb36f5c591b3ad807544fedd7fc0e52dc2757dc567e7d029c6853ff8bd08d","Sources/VSCoreMLVocoder.swift":"40bf690451127ab4b523279ca3e5056e952dfdbb938a850925529c53799ca51e","Sources/VSHostTables.swift":"fe7e11ca59c2b0059e675392b7c08a899b493970911b0c481a66188d9348eeee","Sources/VSInstaller.swift":"b32572dac66c23a0400c61b4cca09452db4e89dc6d9d7171c37ee035aafac377","Sources/VSKVPrefix.swift":"29a8aab244b07b6e666b3f7f9ff71dae176589380d436d082ffbf9f85b2dfd90","Sources/VSModelImport.swift":"b0c3f7c11e00d71494b4c52d94f64dff9c4a810dfc7a4d35b4c42c84b6b87455","Sources/VSNPY.swift":"dcad058f564dcf6fd79b9d8c2bf9072af007dd2522265ea3057d6e1111a807d8","Sources/VSProsody.swift":"37a5f3f4106668f23c4fa6bf46b903714a5eb013488ca22602396730e8b7b18f","Sources/VSQwenANEEngine.swift":"2fa1cc5e71c94fa5a18fec50bfe505f80f3e71e37184d0273d220595ec4ec604","Sources/VSQwenBreak.swift":"fa2599bbf972da200d0ef34b82f109dd3e6e68e460d75cfab2eaadb64a0a7507","Sources/VSQwenMel.swift":"9c241806cb3803c1537bce628de252793009b7ec9aed941032e4415ec64f6616","Sources/VSQwenSilence.swift":"f13e26aef08e02e76dfd0f79b373dc413f0354e245863b3209bdb7a0172b3816","Sources/VSQwenStreamTrim.swift":"f43c0582961ba8c64908a4e0d296da25a392a737f051560f3e6c5c59c22ca09f","Sources/VSQwenVoiceFiles.swift":"aeb1e52cabc34cec299692d8ddbc810cab2ee5631b7145e96c9e0cbc5ad565ba","Sources/VSReference.swift":"6b886f9caba0647da178520f1cdf4b08a984c55e52b7fd643b8c971cf92fa966","Sources/VSSampler.swift":"e79eb85dfd4d82c5536092d5628bb8b0632607f34289ba1b28f90c4d3a6cd97e","Sources/VSSpeaker.swift":"0b758b7b3b6f86c6b9c5bd6e567301d6086fd7d70a0a032a70775005c814acfb","Sources/VSSynthesis.swift":"80378edc6d7dcad90f0d589f95b848e36b72cee4950c37084a112c6373fa2dc2","Sources/VSTokenizer.swift":"5e6107f37ba04b4f61e91898e650e60ba7ad2e0f778733dcd50772129d89f5b9","Sources/VSTrial.swift":"dcb70dd07ca1117a1b419def468d80780614b13dd5fc5b9a3cf41665b749b6a0","Sources/VSVocoderHead.swift":"ef1e3c5737014165be95f1e6d3cef2eb94c69186e703f70ace892dddb5d9eada","Sources/VSVoiceCache.swift":"8b015c14a6f7ca79f83cbf35fbad957d1dce1a046a9e0bbca697adf4018ab8aa","Sources/VSWeights.swift":"1153eb961ea4bd9b135feeda5a7355e56494dd5947cebc74050c570cb7eecdf6","Sources/Visual.swift":"3e01815b95d9aaf06166ab176b8d906d5847eb5b6b00828d4f4b3341b6c90c2e","Sources/VolumeMeterBounds.swift":"a1b938c64e45face2c196c4340130116eb0cdfe077ef7b98e35d53229d4bb563","Tests/FairiesUITests.swift":"edfd68656b8f220757792755f1fabf883433266e27e6e0433e1815925aca6ed9","ja.lproj/AppShortcuts.strings":"bfaa408c61a7bf2bb0232ce9a6e94758990b786f6233c096027fbd24b098de60","ja.lproj/InfoPlist.strings":"2943cbd0c1975727fb62a507a7092fb676244b721f7d84ad11407e1fd8b44410","ja.lproj/Localizable.strings":"6aca0c295f76565a91a2af014e7211d4b57d76512b8f1e639077fc5ebb1841e6","zh-Hans.lproj/AppShortcuts.strings":"2c1fd67c528f57b426e23757d127c822b41104803c38246c34d3a99d1de33a3c","zh-Hans.lproj/InfoPlist.strings":"c94881c2584ce570a39a6059dd4c39a9ddee388b68bf8a45d35a7136f544dbe2","zh-Hans.lproj/Localizable.strings":"4c10988f19fb8802e203b50e5a57c3546c16fbe2858b7b87f011e4ddc1b3c19d"},"manifest":"0c04de165008a24de2855e6ac1fa0df87b82f46157afc98224816658cfded874","metal":{"Sources/CanvasGPU.metal":"f846fd3835732995b9713e566fc11e2571ec0191ceeae54ad785c99871a9c38c"},"neutralFixture":"a64a0a2e599e2067f36700b021d3e4bf57fc088942bafd61510b0ec717dcf50c","operations":{"q01-21-01":{"control":"menu-tab-1","feedback":"cancel-entry","method":"testQ01HomePrompt","operation":"cancel-tab","page":"\\u7ecf\\u5178\\u83dc\\u5355","positions":[13,14,16],"rowDigest":"1cadad3f4d313474e8e1199461ecdb89f00c91def985a85ee9b1cac408b24e90","step":13},"q01-21-02":{"control":"return-home","feedback":"cancel","method":"testQ01HomePrompt","operation":"cancel-entry","page":"\\u7ecf\\u5178\\u83dc\\u5355","positions":[16,17,19],"rowDigest":"b4659267e10d7219ab80a9ae358a14600d6d32e3615e15553272423617e960bd","step":16},"q01-21-03":{"control":"cancel","feedback":"cancel-progress","method":"testQ01HomePrompt","operation":"cancel","page":"\\u56de\\u6807\\u9898\\u786e\\u8ba4","positions":[19,20,27],"rowDigest":"e3a9ca34e0f62bfb8cf892e5707eb4c4c9c287b57235266ed180ce3e35bf1952","step":19},"q01-21-04":{"control":"panel-done","feedback":"cancel-progress","method":"testQ01HomePrompt","operation":"dismiss","page":"\\u7ecf\\u5178\\u83dc\\u5355","positions":[24,25,27],"rowDigest":"52b76e42269dc5130155ec746d45a11fa1a67cd57442bc9b715e7b8c1878c73a","step":24},"q01-21-05":{"control":"confirm","feedback":"confirm-progress","method":"testQ01HomePrompt","operation":"confirm","page":"\\u56de\\u6807\\u9898\\u786e\\u8ba4","positions":[36,37,42],"rowDigest":"dee57f1bd1ed78056c55b6190a3fabd1a473b1f07e4b35ac8cae8dd39cff070e","step":36},"q01-22-01":{"control":"menu-tab-3","feedback":"help-entry","method":"testQ01HelpParent","operation":"extras-tab","page":"\\u7ecf\\u5178\\u83dc\\u5355","positions":[13,14,16],"rowDigest":"e55296c1f11647f10ac1cddd1aef1382a8de0d301d23d383a59a3d0ca1eab5db","step":13},"q01-22-02":{"control":"menu-help","feedback":"help-close","method":"testQ01HelpParent","operation":"help-entry","page":"\\u7ecf\\u5178\\u83dc\\u5355","positions":[16,17,19],"rowDigest":"6a4da6050b0fed86f16fc7891c56ec0c71ea5cd155ddc7bad9f5aaf938eca99b","step":16},"q01-22-03":{"control":"help-done","feedback":"help-restored","method":"testQ01HelpParent","operation":"help-close","page":"\\u64cd\\u4f5c\\u5e2e\\u52a9","positions":[19,20,22],"rowDigest":"b0419712b9355f5763e279330cbef0c17fc865f326ae99a8886c940b5b0df0e7","step":19}},"project":"1bdeacf575d65869cd2f6dfac0902fe29c4524a96169ac4c8c3b9b157b14c0de","resources":"0819c2f6a527bdb3f9bda9df9bbc8a3c53bd1ad9d5efcd8776c7fe5bc9d26dbb","ui":"edfd68656b8f220757792755f1fabf883433266e27e6e0433e1815925aca6ed9"}')

class Reject(ValueError): pass

def need(ok, reason):
    if not ok:
        raise Reject(reason)

def method_lines(data):
    lines = [(m[1], i) for i,s in enumerate(data.decode('utf-8-sig').splitlines(),1)
             if (m:=re.match(r'^\s*(?:@MainActor\s+)?func\s+(test\w+)\s*\(',s))]
    need(len(lines)==len(dict(lines)), 'duplicate method')
    return dict(lines)

def canonical(v):
    return sha(json.dumps(v,sort_keys=True,separators=(',',':'),ensure_ascii=False).encode('utf8'))

@dataclass(frozen=True)
class Step:
    key: str
    ids: tuple
    missing: tuple
    cursor: str = ''
    selected: bool = False
    scroll: bool = False
    tap: bool = True

def strict_json(text):
    def unique(pairs):
        obj = dict(pairs)
        need(len(obj)==len(pairs),'duplicate key')
        return obj
    try:
        return json.loads(text,object_pairs_hook=unique)
    except (TypeError,ValueError,RecursionError):
        raise Reject('invalid payload') from None

def integer(v, low=0, high=100000000):
    return type(v) is int and low<=v<=high

def box(v, outer=None, min_size=1):
    need(type(v) is list and len(v)==4 and all(integer(n,-99999999,99999999) for n in v),'geometry')
    x,y,w,h = v
    need(w>=min_size and h>=min_size,'empty or small')
    if outer is not None:
        a,b,c,d = outer
        need(a<=x and b<=y and x+w<=a+c and y+h<=b+d,'outside')
    return x,y,x+w,y+h

def common_sample(step,data):
    required = {'target','buttons','absent','window'}
    if step.cursor: required.add('cursor')
    if step.selected: required.add('selected')
    if step.scroll: required.add('viewport')
    need(set(data)==required and data['target']==step.ids[0],'unexpected target')
    win=data['window']
    box(win)
    need(win[2]>win[3],'not landscape')
    missing=data['absent']
    need(type(missing) is dict and set(missing)==set(step.missing)
         and all(integer(n,0,0) for n in missing.values()),'not shielded')
    buttons=data['buttons']
    need(type(buttons) is dict and set(buttons)==set(step.ids),'button set')
    rects={}
    for name,sample in buttons.items():
        need(type(sample) is list and len(sample)==7 and all(integer(k,1,1) for k in sample[:3]),'not tappable')
        rects[name]=box(sample[3:],win,44000 if name in CHOICES else 1)
    if step.key in CHOICES:
        a,b,c,d = rects['confirm']
        x,y,r,t = rects['cancel']
        need(c<=x or r<=a or d<=y or t<=b,'overlap')
    if step.scroll:
        box(data['viewport'],win)
        box(buttons[step.ids[0]][3:],data['viewport'])
    if step.selected: need(integer(data['selected'],1,1),'menu group')
    if step.cursor:
        expected = [1,1,0] if step.cursor=='first' else [1,0,1]
        need(data['cursor']==expected and all(type(k) is int for k in data['cursor']),'progress')

def machine(identity, device, runtime):
    need(type(identity) is dict and identity.get('platform')=='iOS Simulator'
         and identity.get('deviceId')==device and identity.get('osVersion')==runtime,
         'wrong simulator')


RECIPE={'testQ01HomePrompt': [Step(key='start', ids=('start',), missing=('cancel', 'confirm', 'resume', 'next-line'), cursor='', selected=False, scroll=False, tap=True), Step(key='advance', ids=('next-line',), missing=('cancel', 'confirm', 'start', 'return-home', 'menu-actions'), cursor='first', selected=False, scroll=False, tap=True), Step(key='menu', ids=('reader-menu', 'next-line'), missing=('cancel', 'confirm', 'start', 'return-home', 'menu-actions'), cursor='advance', selected=False, scroll=False, tap=True), Step(key='cancel-tab', ids=('menu-tab-1',), missing=('cancel', 'confirm', 'start', 'next-line'), cursor='', selected=False, scroll=False, tap=True), Step(key='cancel-entry', ids=('return-home',), missing=('cancel', 'confirm', 'start', 'next-line', 'menu-help', 'menu-speakers', 'help-done'), cursor='', selected=True, scroll=True, tap=True), Step(key='cancel', ids=('cancel', 'confirm'), missing=('return-home', 'menu-actions', 'next-line', 'start'), cursor='', selected=False, scroll=False, tap=True), Step(key='cancel-menu', ids=('return-home',), missing=('cancel', 'confirm', 'start', 'next-line', 'menu-help', 'menu-speakers', 'help-done'), cursor='', selected=True, scroll=False, tap=False), Step(key='dismiss', ids=('panel-done',), missing=('cancel', 'confirm', 'start', 'next-line', 'menu-help', 'menu-speakers', 'help-done'), cursor='', selected=True, scroll=True, tap=True), Step(key='cancel-progress', ids=('reader-menu', 'next-line'), missing=('cancel', 'confirm', 'start', 'return-home', 'menu-actions'), cursor='resume', selected=False, scroll=False, tap=True), Step(key='confirm-tab', ids=('menu-tab-1',), missing=('cancel', 'confirm', 'start', 'next-line'), cursor='', selected=False, scroll=False, tap=True), Step(key='confirm-entry', ids=('return-home',), missing=('cancel', 'confirm', 'start', 'next-line', 'menu-help', 'menu-speakers', 'help-done'), cursor='', selected=True, scroll=True, tap=True), Step(key='confirm', ids=('confirm', 'cancel'), missing=('return-home', 'menu-actions', 'next-line', 'start'), cursor='', selected=False, scroll=False, tap=True), Step(key='title', ids=('resume', 'start'), missing=('cancel', 'confirm', 'reader-menu', 'next-line', 'return-home', 'menu-actions'), cursor='', selected=False, scroll=False, tap=True), Step(key='confirm-progress', ids=('reader-menu', 'next-line'), missing=('cancel', 'confirm', 'start', 'return-home', 'menu-actions'), cursor='resume', selected=False, scroll=False, tap=False)], 'testQ01HelpParent': [Step(key='start', ids=('start',), missing=('cancel', 'confirm', 'resume', 'next-line'), cursor='', selected=False, scroll=False, tap=True), Step(key='advance', ids=('next-line',), missing=('cancel', 'confirm', 'start', 'return-home', 'menu-actions'), cursor='first', selected=False, scroll=False, tap=True), Step(key='menu', ids=('reader-menu', 'next-line'), missing=('cancel', 'confirm', 'start', 'return-home', 'menu-actions'), cursor='advance', selected=False, scroll=False, tap=True), Step(key='extras-tab', ids=('menu-tab-3',), missing=('cancel', 'confirm', 'start', 'next-line'), cursor='', selected=False, scroll=False, tap=True), Step(key='help-entry', ids=('menu-help',), missing=('cancel', 'confirm', 'start', 'next-line', 'help-done', 'help-opacity', 'menu-load', 'return-home'), cursor='', selected=True, scroll=True, tap=True), Step(key='help-close', ids=('help-done', 'help-opacity'), missing=('cancel', 'confirm', 'start', 'next-line', 'reader-menu', 'return-home', 'menu-actions', 'menu-tab-3', 'menu-help', 'panel-done'), cursor='', selected=False, scroll=False, tap=True), Step(key='help-restored', ids=('menu-help',), missing=('cancel', 'confirm', 'start', 'next-line', 'help-done', 'help-opacity', 'menu-load', 'return-home'), cursor='', selected=True, scroll=False, tap=False), Step(key='help-dismiss', ids=('panel-done',), missing=('cancel', 'confirm', 'start', 'next-line', 'help-done', 'help-opacity', 'menu-load', 'return-home'), cursor='', selected=True, scroll=True, tap=True), Step(key='help-progress', ids=('reader-menu', 'next-line'), missing=('cancel', 'confirm', 'start', 'return-home', 'menu-actions', 'help-done', 'help-opacity'), cursor='resume', selected=False, scroll=False, tap=False)]}

def method_route(method):
    order=[('launch','enter'),('launch','foreground')]
    for s in RECIPE[method]:
        order.append((s.key,'enter'))
        order.extend([(s.key,'dispatch'),(s.key,'returned')] if s.tap else [(s.key,'observed')])
    return order+[('shutdown','enter'),('shutdown','finished')]


def inspector(method):
    need(method in SUBSET,'unreviewed method')
    METHOD=method
    PREFIX=METHOD_PREFIX[method]
    NATIVE=f"Test Case '-[{TARGET}.{TARGET} {method}]' "
    STEPS={s.key:s for s in RECIPE[method]}
    ORDER=method_route(method)
    def verify_sample(step,data):
        data=dict(data)
        if step.selected or step.key in ('extras-tab','cancel-tab'):
            expected='menu-tab-0' if not step.selected else 'menu-tab-1' if method==HOME else 'menu-tab-3'
            need(data.pop('tab',None)==expected,'wrong parent group')
        common_sample(step,data)
    def failure_data(step,reason,sample):
        # Only requested fields for the exact failed operation may escape this decoder.
        names=set(STEPS[step].ids) if step in STEPS else set()
        if reason in ('count','ambiguous'):
            need(set(sample)=={'id','count'} and type(sample['id']) is str and sample['id'] in names
                 and integer(sample['count'],0,10000) and sample['count']!=1,'invalid count')
        elif reason=='occlusion':
            need(set(sample)=={'hidden'} and type(sample['hidden']) is dict and step in STEPS and
                 set(sample['hidden']).issubset(STEPS[step].missing) and any(sample['hidden'].values()) and
                 all(integer(n,0,10000) for n in sample['hidden'].values()),'invalid hidden count')
        elif reason in ('unreachable','button','overlap'):
            if reason=='unreachable':
                need(set(sample) in ({'window'},{'window','buttons'}),'invalid inaccessible')
                need(type(sample['window']) is list and len(sample['window'])==4 and
                     all(integer(n,-100000000,100000000) for n in sample['window']),'window')
            else: need(set(sample)=={'buttons'},'unexpected failed sample')
            maps=sample.get('buttons',{})
            need(type(maps) is dict and set(maps).issubset(names),'unexpected failed control')
            for sample_values in maps.values():
                need(type(sample_values) is list and len(sample_values)==7 and integer(sample_values[0],0,10000)
                     and all(integer(n,0,1) for n in sample_values[1:3])
                     and all(integer(n,-100000000,100000000) for n in sample_values[3:]),'bad failure geometry')
        else: need(not sample,'unexpected diagnostics')
        return sample

    def decode(text, family, nonce, passed):
        need(family in FAMILIES and re.fullmatch('[a-f0-9]{32}',nonce),'invalid binding')
        start, end, block = False, False, None
        rows_seen, selected, last, fault = [], {}, None, {}
        for line in text.splitlines():
            if line.startswith('Test Case '):
                if line==NATIVE+'started.':
                    need(not start and not end,'duplicate XCTest')
                    start=True
                else:
                    final = 'passed' if passed else 'failed'
                    need(start and not end and re.fullmatch(re.escape(NATIVE)+final+r' \([0-9]+\.[0-9]+ seconds\)\.',line),
                         'foreign XCTest or result mismatch')
                    end=True
                continue
            if 'Q01-' not in line: continue
            need(start and not end and not block and line.startswith(PREFIX) and len(line)<3072,'out of bounds')
            event = strict_json(line[len(PREFIX):])
            need(type(event) is dict and set(event)=={'family','nonce','sequence','step','phase','data'},'event schema')
            i=len(rows_seen)
            need(i<len(ORDER) and event['nonce']==nonce and event['family']==family and
                 integer(event['sequence'],i+1,i+1),'wrong run, device or order')
            step, phase, data=event['step'],event['phase'],event['data']
            need(step==ORDER[i][0] and type(data) is dict,'route')
            if phase=='blocked':
                need(not passed and last==(step,'enter') and set(data)=={'reason','sample'}
                     and type(data['sample']) is dict and type(data['reason']) is str and data['reason'] in BLOCKS,
                     'invalid failure')
                block=data['reason']
                fault=failure_data(step,block,data['sample'])
            else:
                need((step,phase)==ORDER[i],'phase order')
                if phase in ('dispatch','observed'):
                    verify_sample(STEPS[step],data)
                    selected[step]=data
                else: need(not data,'unexpected payload')
            # No nonce, accessibility labels, machine names or unrecognized error fields in an output.
            rows_seen.append({k:event[k] for k in ('sequence','step','phase')})
            last=(step,phase)
        need(start and end,'missing native test boundaries')
        if passed:
            need(len(rows_seen)==len(ORDER) and not block,'incomplete actions')
        return dict(complete=passed and len(rows_seen)==len(ORDER),steps=rows_seen,observations=selected,
                    failure=block if block else (None if passed else 'xctest'),failureData=fault,
                    last=list(last) if last else [],family=family)

    def native(summary, tests, exit_code, device, runtime):
        """Strict single-case xcresulttool get test-results summary/tests, before parsing console notes."""
        need(type(exit_code) is int and type(summary) is dict and type(tests) is dict,'invalid native result')
        passed = exit_code==0
        label='Passed' if passed else 'Failed'
        counts={'passedTests':int(passed),'failedTests':int(not passed),'skippedTests':0,'expectedFailures':0}
        need(summary.get('result')==label and integer(summary.get('totalTestCount'),1,1) and
             bool(summary.get('testFailures')) != passed,'summary result')
        reports=summary.get('devicesAndConfigurations')
        need(type(reports) is list and len(reports)==1 and type(reports[0]) is dict,'native runs')
        for data in [summary,reports[0]]:
            need(all(integer(data.get(k),v,v) for k,v in counts.items()),'result counts')
        if passed:
            for data in [summary,reports[0],tests]:
                need(not any(data.get(k) for k in ('errors','issues','buildErrors','failures','testFailures',
                                                   'crashes','testErrors','otherFailures')),'inconsistent native result')
        machine(reports[0].get('device'),device,runtime)
        machines=tests.get('devices')
        need(type(machines) is list and len(machines)==1,'multiple simulator records')
        machine(machines[0],device,runtime)
        sections=tests.get('testNodes')
        cases=[]
        def walk(nodes,depth=0):
            need(type(nodes) is list and depth<12,'malformed tree')
            for node in nodes:
                need(type(node) is dict and type(node.get('nodeType')) is str,'malformed node')
                kind=node['nodeType']
                if kind=='Test Case': cases.append(node)
                if passed: need(node.get('result','Passed')=='Passed' and kind!='Failure Message','native failure')
                walk(node.get('children',[]),depth+1)
        walk(sections)
        need(len(cases)==1 and cases[0].get('result')==label and
             cases[0].get('name')==METHOD+'()' and
             cases[0].get('nodeIdentifier')==TARGET+'/'+METHOD+'()','wrong or repeated native case')
        return passed

    def inspect_result(report, family, nonce, device, runtime):
        need(type(report) is dict and set(report)=={'summary','tests','stdout','code'},'payload')
        need(all(type(report[key]) is bytes for key in ('summary','tests','stdout')),'missing source bytes')
        passed=native(strict_json(report['summary']),strict_json(report['tests']),report['code'],device,runtime)
        try: stdout=report['stdout'].decode('utf8')
        except UnicodeDecodeError: raise Reject('invalid output encoding') from None
        data=decode(stdout,family,nonce,passed)
        data['nativeDigests']={key:sha(report[key]) for key in ('summary','tests','stdout')}
        return data
    return inspect_result


def traces(review,method,catalog):
    actions={}
    for route,entry in catalog['operations'].items():
        if entry['method']!=method:continue
        trigger,returned,feedback=entry['positions']
        stamps={}
        for phase,pos in [('before',trigger),('action',returned),('result',feedback)]:
            if pos>len(review['steps']):break
            row=review['steps'][pos-1]
            if row['phase']=='blocked':break
            role=entry['operation'] if phase!='result' else entry['feedback']
            expected=('dispatch',)if phase=='before'else('returned',)if phase=='action'else('dispatch','observed')
            need(row['sequence']==pos and row['step']==role and row['phase'] in expected,'invalid instance')
            if phase=='before':
                need(review['observations'][role]['target']==entry['control'],'wrong physical button')
            stamps[phase]=pos
        complete=review['complete'] and len(stamps)==3
        actions[route]=dict(method=method,rowDigest=entry['rowDigest'],step=trigger,positions=stamps,
            page=entry['page'],control=entry['control'],complete=complete)
    return actions

def verify_plan(plan,tree):
    need(canonical(plan)==PORTABLE,'unapproved page / control')
    files={p.relative_to(tree).as_posix():sha(p.read_bytes()) for p in tree.rglob('*') if p.is_file()}
    need(not any(p.is_symlink() for p in tree.rglob('*')) and files==plan['hashes'] and
         canonical(files)==plan['manifest'],'checkout drift')
    methods=method_lines((tree/UI).read_bytes())
    need(all(methods.get(name)==entry['line'] and entry['qualified']==TARGET+'/'+TARGET+'/'+name
             for name,entry in plan['entry'].items()) and set(plan['entry'])==set(SUBSET),'wrong target')

def authorize(plan,pin,provenance,tree):
    # Provenance is provided by the trusted job controller. No identifiers from application logs are used.
    need(canonical(plan)==PORTABLE and pin==APPROVED,'unregistered inputs')
    verify_plan(plan,tree)
    need(set(provenance)=={'platform','family','device','deviceType','runtime','run','slot','attempt','sha','manifest'}
         and provenance['platform']=='AppleSimulator' and provenance['family']in ('iPhone','iPad')
         and re.fullmatch(r'com\.apple\.CoreSimulator\.SimDeviceType\.'+provenance['family']+r'-[A-Za-z0-9.-]+',
                          provenance['deviceType']) and str(uuid.UUID(provenance['device'])).upper()==provenance['device']
         and re.fullmatch(r'26\.\d+(?:\.\d+)?',provenance['runtime']) and
         all(type(provenance[k]) is int and provenance[k]>0 for k in ('run','slot','attempt'))
         and provenance['slot']==FAMILIES.index(provenance['family'])+1 and provenance['attempt']==1 and re.fullmatch('[a-f0-9]{40}',provenance['sha'])
         and provenance['manifest']==plan['manifest'],'untrusted run')
    return {k:v for k,v in provenance.items() if k not in ('device','deviceType')}

def invocation(udid,scratch,attempt=1):
    canonical=str(uuid.UUID(udid)).upper()
    need(canonical==udid,"invalid simulator identifier")
    need(attempt in (1,2),"unexpected simulator attempt")
    result=scratch/("UI.xcresult" if attempt==1 else "UI-retry.xcresult")
    return ["xcodebuild","test","-project","Fairies.xcodeproj","-scheme","FairiesChecks",
            "-configuration","Debug","-sdk","iphonesimulator","-destination","platform=iOS Simulator,id="+udid,
            "-destination-timeout","180","-parallel-testing-enabled","NO",
            "-disableAutomaticPackageResolution","-skipPackageUpdates",
            "-only-testing:"+TARGET+"/"+TARGET,
            "-derivedDataPath",str(scratch/"DerivedData"),"-resultBundlePath",str(result),
            "-jobs","3","COPY_PHASE_STRIP=NO","STRIP_INSTALLED_PRODUCT=NO"]

def build_arguments(device,scratch):
    args=invocation(device,scratch)
    need(args[:2]==['xcodebuild','test'] and args.count('-only-testing:'+TARGET+'/'+TARGET)==1,'build mode')
    args[1]='build-for-testing'
    args.remove('-only-testing:'+TARGET+'/'+TARGET)
    args[args.index('-resultBundlePath')+1]=str(scratch/'Q01-build.xcresult')
    args.extend(['-showBuildTimingSummary','COMPILER_INDEX_STORE_ENABLE=NO'])
    return args

def configuration(raw,method,nonce):
    # Supply the observer nonce directly to the UI test bundle. Store beside the original .xctestrun
    # only in the same disposable DerivedData Products directory, preserving __TESTROOT__ resolution.
    obj=plistlib.loads(raw)
    need(method in SUBSET and type(obj)is dict,'unsupported test plan')
    meta=obj.get('__xctestrun_metadata__',{})
    need(type(meta)is dict,'unsupported metadata')
    version=meta.get('FormatVersion',1)
    need(type(version)is int and version in (1,2),'unsupported format')
    if version==2:
        configs=obj.get('TestConfigurations',[])
        need(len(configs)==1 and configs[0].get('IsEnabled',True) is True,'unexpected configurations')
        targets=configs[0].get('TestTargets',[])
    else:
        need(set(obj)-{'__xctestrun_metadata__','CodeCoverageBuildableInfos'}=={TARGET},'unexpected legacy plan')
        targets=[obj[TARGET]]
    need(type(targets)is list and len(targets)==1 and type(targets[0])is dict and
         targets[0].get('BlueprintName',TARGET if version==1 else None)==TARGET and
         targets[0].get('IsUITestBundle') is True,'foreign or additional test target')
    test=targets[0]
    need(not test.get('OnlyTestIdentifiers') and not test.get('SkipTestIdentifiers'),'pre-filtered tests')
    env=test.setdefault('EnvironmentVariables',{})
    need(type(env)is dict and 'Q01_RUN_NONCE' not in env,'stale runner environment')
    env['Q01_RUN_NONCE']=nonce
    return plistlib.dumps(obj,fmt=plistlib.FMT_BINARY)

class Trial:
    """A single, one-use grant per method. No UI test can issue its own verdict or enter the board."""
    def __init__(self,plan,pin,provenance,tree,scratch):
        self.binding=authorize(plan,pin,provenance,tree)
        self.plan=json.loads(json.dumps(plan))
        self.pin,self.tree,self.scratch=pin,tree,scratch
        self.host=provenance['device']
        self.commands=build_arguments(self.host,scratch)
        self.cases=set()
        self.fresh=False
        self.ready=False

    def build(self,execute):
        need(not self.fresh,'second build')
        self.fresh=True
        verify_plan(self.plan,self.tree)
        need(not (self.scratch/'Q01-build.xcresult').exists() and not (self.scratch/'DerivedData').exists(),
             'fresh device build directory required')
        code,plan_path=execute(list(self.commands))
        need(type(code)is int and code==0,'build failed')
        parent=(self.scratch/'DerivedData/Build/Products').resolve()
        path=Path(plan_path)
        need(path.parent.resolve()==parent and path.suffix=='.xctestrun' and path.is_file() and
             not path.is_symlink() and parent.is_relative_to(self.scratch.resolve()) and
             len(list(parent.glob('*.xctestrun')))==1,'test product mismatch')
        self.product=path.read_bytes()
        self.products=parent
        self.ready=True

    def run(self,method,execute):
        need(self.ready and method in SUBSET and method not in self.cases,'not a new test case')
        self.cases.add(method)
        verify_plan(self.plan,self.tree)
        nonce=secrets.token_hex(16)
        case=configuration(self.product,method,nonce)
        xt=self.products/(method+'.xctestrun')
        path=self.scratch/(method+'.xcresult')
        need(not xt.exists() and not path.exists(),'reused native result')
        target=self.plan['entry'][method]['qualified']
        command=['xcodebuild','test-without-building','-xctestrun',str(xt),
                 '-destination','platform=iOS Simulator,id='+self.host,'-destination-timeout','180',
                 '-parallel-testing-enabled','NO','-only-testing:'+target,'-resultBundlePath',str(path)]
        with xt.open('xb') as stream:stream.write(case)
        try:
            # Controller returns raw console bytes and the summary/tests from this fresh result path.
            result=execute(command,path)
            need(xt.read_bytes()==case,'configuration changed while running')
        finally:
            if xt.is_file() and not xt.is_symlink() and xt.read_bytes()==case:xt.unlink()
        verify_plan(self.plan,self.tree)
        observe_start(method,result,self.binding['family'],nonce,self.host,self.binding['runtime'])
        review=inspector(method)(result,self.binding['family'],nonce,self.host,self.binding['runtime'])
        review.update(method=method,entry=target,identity=self.binding,approval=self.pin,
                      fixture=self.plan['neutralFixture'],project=self.plan['project'],app=self.plan['app'],
                      metal=self.plan['metal'],resources=self.plan['resources'],ui=self.plan['ui'],
                      buildSettings=sha(self.product),testConfiguration=sha(case))
        review['actions']=traces(review,method,self.plan)
        review['scope']='neutral-diagnostic-only'
        return review

def checked_device(provenance,inventory):
    actual=inventory.get('devices',{}).get('com.apple.CoreSimulator.SimRuntime.iOS-'+provenance['runtime'].replace('.','-'))
    need(type(actual)is list,'unknown runtime')
    targets=[row for row in actual if row.get('udid','').upper()==provenance['device']]
    need(len(targets)==1 and targets[0].get('state')=='Booted' and targets[0].get('isAvailable') is True and
         targets[0].get('deviceTypeIdentifier')==provenance['deviceType'],'wrong booted device')

# Independent, numeric-only diagnostics. Never return a review or edit the original inputs.
def observe_start(method,reply,family,nonce,device,runtime):
    v=[0]*18
    try:
        prefix=METHOD_PREFIX[method]
        route=method_route(method)
        boundary="Test Case '-["+TARGET+'.'+TARGET+' '+method+"]' "
        messages=('Q01 missing run binding','Q01 device family','Q01 encoding','Failed to launch',
                  'Failed to get matching snapshots','Failed to activate','not hittable','timed out')
        terminal=False
        for line in reply['stdout'].decode('utf8','replace').splitlines():
            if line.startswith(boundary):
                if line==boundary+'started.':v[0]=1
                elif line.startswith(boundary+'failed '):v[1]=1
                elif line.startswith(boundary+'passed '):v[1]=2
            for k,message in enumerate(messages):
                if message in line:v[2]|=1<<k
            if 'Q01-' not in line:continue
            if not line.startswith(prefix):
                v[3]=1
                continue
            v[4]=1
            if terminal:continue
            try:
                if len(line)>=3072:raise ValueError()
                item=strict_json(line[len(prefix):])
                if (type(item)!=dict or set(item)!={'nonce','family','sequence','step','phase','data'}
                    or not v[0] or v[1] or item['nonce']!=nonce or item['family']!=family
                    or type(item['sequence'])!=int or item['sequence']!=v[5]+1
                    or type(item['data'])!=dict or v[5]>=len(route)):
                    raise ValueError()
                event=(item['step'],item['phase'])
                if event[1]=='blocked' and v[5]>0 and route[v[5]-1]==(event[0],'enter'):
                    v[6]=BLOCKS.index(item['data'].get('reason'))+1
                    terminal=True
                elif event==route[v[5]]:
                    v[5]+=1
                else:raise ValueError()
            except Exception:
                v[7]=1
                terminal=True
        # Summary and test tree shapes only. No diagnostic can normalize a native result.
        for slot,key in enumerate(('summary','tests')):
            try:
                doc=strict_json(reply[key])
                if slot==0:
                    v[8]=int(doc.get('result') in ('Failed','Passed'))
                    v[9]=int(type(doc.get('totalTestCount'))==int and doc['totalTestCount']==1)
                    rows=doc.get('devicesAndConfigurations')
                    if type(rows)!=list or len(rows)!=1:continue
                    v[10]=1
                    identity=rows[0].get('device')
                else:
                    rows=doc.get('devices')
                    if type(rows)!=list or len(rows)!=1:continue
                    v[12]=1
                    identity=rows[0]
                v[11+2*slot]=int(identity.get('platform')=='iOS Simulator')+2*int(
                    identity.get('deviceId')==device)+4*int(identity.get('osVersion')==runtime)
                if slot==1:
                    todo=list(doc['testNodes'])
                    while todo:
                        node=todo.pop()
                        todo.extend(node.get('children',[]))
                        if node.get('nodeType')!='Test Case':continue
                        v[14]=min(2,v[14]+1)
                        v[15]=int(node.get('name')==method+'()')
                        v[16]=int(node.get('nodeIdentifier')==TARGET+'/'+method+'()')
            except Exception:v[17]|=1<<slot
    except Exception:v[17]|=4
    print('RECHECK startup',SUBSET.index(method)+1,json.dumps(v,separators=(',',':')),flush=True)
    if family=='iPad' and method=='testQ01HomePrompt':
        try:
            qh=events=0
            live=ended=False
            head="Test Case '-["+TARGET+'.'+TARGET+' '+method+"]' "
            for sample in reply['stdout'].decode('utf8','replace').splitlines():
                if sample.startswith(head):
                    if sample==head+'started.' and not (live or ended):
                        live=True
                    elif live and sample.startswith((head+'failed ',head+'passed ')):
                        ended=True
                        live=False
                    else:
                        qh=0
                        break
                if sample.startswith(METHOD_PREFIX[method]):
                    events+=1
                if sample.startswith('QH137'):
                    if not live or qh>=9 or events!=(3 if qh<8 else 4) or sample!='QH137 '+str(qh+1):
                        qh=0
                        break
                    qh+=1
            if qh and ended and v[0]==1 and v[1] in (1,2) and v[3]==0 and v[4]==1 and v[5]>=3 and v[7]==0:
                print('RECHECK title',1,qh,flush=True)
        except Exception:
            pass

def execute_granted(plan,approved,tree,scratch,provenance,inspect_device,run,observe):
    """One build for one family, one native launch per method. No retry, no raw event or credential output.

    run(argv,cwd) is supplied by the controller. It returns a CompletedProcess with bytes, with stderr
    merged into stdout for xcodebuild only. The controller owns the timeout, fresh simulator and cleanup.
    """
    provenance=dict(provenance)
    checked_device(provenance,inspect_device())
    trial=Trial(plan,approved,provenance,tree,scratch)
    def build(args):
        status=run(args,tree)
        need(type(status.returncode)is int and status.returncode==0,'build failed')
        products=list((scratch/'DerivedData/Build/Products').glob('*.xctestrun'))
        need(len(products)==1 and (scratch/'Q01-build.xcresult').is_dir(),'no unique build result')
        return status.returncode,products[0]
    def test(args,path):
        status=run(args,tree)
        need(path.is_dir() and not path.is_symlink() and path.resolve().parent==scratch.resolve(),
             'no native result')
        reply=dict(code=status.returncode,stdout=status.stdout)
        for key in ('summary','tests'):
            r=run(['xcrun','xcresulttool','get','test-results',key,'--path',str(path)],tree)
            need(type(r.returncode)is int and r.returncode==0 and type(r.stdout)is bytes,'incomplete native result')
            reply[key]=r.stdout
        return reply
    trial.build(build)
    reviews={}
    for method in SUBSET:
        checked_device(provenance,inspect_device())
        try:
            reviews[method]=trial.run(method,test)
        except Reject as error:
            causes=('Metal compiler could not run', 'bad failure geometry', 'build failed', 'build mode', 'button set', 'checkout changed', 'checkout drift', 'checkout moved', 'clean, separate scratch required', 'command failed', 'configuration changed while running', 'copy escaped', 'could not identify newly created simulator', 'duplicate XCTest', 'duplicate key', 'duplicate method', 'empty or small', 'event schema', 'foreign XCTest or result mismatch', 'foreign or additional test target', 'foreign workflow, file or method', 'fresh device build directory required', 'geometry', 'incomplete actions', 'incomplete native result', 'inconsistent native result', 'invalid binding', 'invalid count', 'invalid failure', 'invalid hidden count', 'invalid inaccessible', 'invalid instance', 'invalid native result', 'invalid output encoding', 'invalid payload', 'invalid process result', 'invalid simulator identifier', 'isolated runner required', 'job budget exhausted', 'linked fixture', 'malformed node', 'malformed tree', 'menu group', 'missing native test boundaries', 'missing source bytes', 'modified Xcode input', 'multiple simulator records', 'native failure', 'native runs', 'no native result', 'no unique build result', 'not a new test case', 'not landscape', 'not shielded', 'not tappable', 'observation too large', 'one approved device family required', 'out of bounds', 'outside', 'overlap', 'payload', 'phase order', 'pre-filtered tests', 'progress', 'result counts', 'reused native result', 'route', 'second build', 'simulator was already present', 'stable Xcode 26 required', 'stale runner environment', 'summary result', 'test product mismatch', 'unapproved page / control', 'unapproved projection', 'unapproved tool', 'unexpected configurations', 'unexpected diagnostics', 'unexpected failed control', 'unexpected failed sample', 'unexpected legacy plan', 'unexpected non-file fixture', 'unexpected payload', 'unexpected simulator attempt', 'unexpected simulator family', 'unexpected simulator identity', 'unexpected target', 'unfinished pair', 'unknown runtime', 'unregistered inputs', 'unreviewed method', 'unsupported format', 'unsupported metadata', 'unsupported test plan', 'untrusted run', 'unverified test directory', 'window', 'wrong Xcode', 'wrong booted device', 'wrong case', 'wrong or repeated native case', 'wrong parent group', 'wrong physical button', 'wrong run, device or order', 'wrong simulator', 'wrong target')
            print('RECHECK cause',SUBSET.index(method)+1,causes.index(str(error))+1 if str(error) in causes else 0,flush=True)
            reasons=('unsupported test plan', 'unsupported metadata', 'unsupported format', 'unexpected configurations', 'unexpected legacy plan', 'foreign or additional test target', 'pre-filtered tests', 'stale runner environment', 'checkout drift', 'wrong case', 'modified Xcode input', 'no native result', 'incomplete native result', 'configuration changed while running', 'not a new test case', 'wrong target', 'reused native result')
            print('RECHECK launch',SUBSET.index(method)+1,reasons.index(str(error))+1 if str(error)in reasons else 0,flush=True)
            # A missing or malformed native result cannot satisfy any action. Do not borrow the next method's result.
            reviews[method]=dict(scope='incomplete',method=method,complete=False,
                                 reason='no-native-result' if str(error)=='no native result' else 'unverified')
        observe(method,reviews[method])
    return reviews


def collect(approved,tree,scratch,provenance,inspect_device,run,observe):
    need(__debug__ and APPROVED==approved and canonical(PLAN)==PORTABLE,'unapproved projection')
    need(tree.is_dir() and not tree.is_symlink() and scratch.is_dir() and not scratch.is_symlink()
         and not any(scratch.iterdir()) and not scratch.resolve().is_relative_to(tree.resolve()),
         'clean, separate scratch required')
    return execute_granted(PLAN,approved,tree,scratch,provenance,inspect_device,run,observe)

MODELS={'iPhone': ('iPhone 17 Pro',), 'iPad': ('iPad Pro 11-inch (M5)', 'iPad Pro 11-inch (M4)', 'iPad Pro 13-inch (M5)', 'iPad Pro 13-inch (M4)')}
MANIFEST='q01-files.json'
SCRIPT='run_q01.py'
WORKFLOW='.github/workflows/q01.yml'
BRANCH='refs/heads/ci/engine-qhelp-137'
FLOW_HASH='3be9fd9eca5d2ad3aebcb818ea39e89f3049f6cebf1eecc68016b9dda9e7e78a'

def digest(data):return sha(data)

def inventory(root):
    """Compare every tracked input, ignoring only the checkout's metadata."""
    found={}
    for item in root.iterdir():
        if item.name==".git":
            continue
        for path in (item,*item.rglob("*")):
            need(not path.is_symlink() and path.resolve()==path.absolute(),"linked fixture")
            if path.is_dir():
                continue
            need(path.is_file(),"unexpected non-file fixture")
            name=path.relative_to(root).as_posix()
            if name!=MANIFEST:
                found[name]=digest(path.read_bytes())
    return found

def select_hardware(payload,family):
    """Reuse an existing definition, never boot or modify a pre-existing simulator."""
    need(family in MODELS,"unexpected simulator family")
    choices=[]
    for runtime,rows in payload["devices"].items():
        if not re.fullmatch(r"com\.apple\.CoreSimulator\.SimRuntime\.iOS-26(?:-\d+)+",runtime):
            continue
        version=tuple(int(x) for x in re.findall(r"\d+",runtime))
        for device in rows:
            title=device["name"]
            kind=device.get("deviceTypeIdentifier","")
            if (device.get("isAvailable") is True and title in MODELS[family] and
                    re.fullmatch(r"com\.apple\.CoreSimulator\.SimDeviceType\."+family+r"[A-Za-z0-9.-]+",kind)):
                choices.append((version,-MODELS[family].index(title),title,kind,runtime))
    need(choices,"missing iOS 26 simulator for "+family)
    return max(choices)[2:]

def available_devices(sim):
    # The host's first CoreSimulator query may prime multiple runtimes.
    # Retry only this discovery read. Creation is never repeated.
    args=("list","devices","available","-j")
    try:
        data=sim(*args,timeout=180)
    except subprocess.TimeoutExpired:
        print("Device discovery timed out. Retrying one read.",flush=True)
        data=sim(*args,timeout=400)
    return json.loads(data)

def require_metal(execute):
    """Xcode 26 components may be absent on a fresh hosted machine."""
    probe=("xcrun","--no-cache","--sdk","iphonesimulator","metal","--version")
    code,detail=execute(*probe,timeout=90)
    if code==0:
        return False
    missing=("missing metal toolchain","unable to find utility \"metal\"",
             "unable to find utility 'metal'","downloadcomponent metaltoolchain")
    need(any(s in detail.lower() for s in missing),"Metal compiler could not run")
    # Only Xcode's own named component, on the disposable Actions host.
    installed,_=execute("xcodebuild","-downloadComponent","metalToolchain",timeout=600)
    again,_=execute(*probe,timeout=90)
    need(again==0,"Metal compiler still missing after Xcode component setup (exit %d)"%installed)
    return True

def _read_created_devices(sim,booted):
    # CoreSimulator can be slow to answer the first list after bootstatus.
    # Only this read is repeatable. Creation, shutdown and XCTest are not.
    import time
    phase="booted" if booted else "created"
    for attempt,limit in enumerate((125,240),1):
        started=time.monotonic_ns()
        outcome="error"
        try:
            raw=sim("list","devices","-j",timeout=limit)
            outcome="received"
            return raw
        except subprocess.TimeoutExpired:
            outcome="timeout"
            if attempt==2:
                raise
        finally:
            elapsed=(time.monotonic_ns()-started)//1_000_000
            print("Simulator inventory",phase,"attempt",attempt,"limitSeconds",limit,
                  "elapsedMS",elapsed,"outcome",outcome,flush=True)
    raise AssertionError("unreachable simulator inventory")


def check_created(sim,device,tag,device_type,runtime,booted=False):
    rows=json.loads(_read_created_devices(sim,booted))["devices"]
    matches=[(version,row) for version,items in rows.items() for row in items
             if row["udid"].upper()==device]
    need(len(matches)==1 and matches[0][0]==runtime,"unexpected simulator identity")
    row=matches[0][1]
    need(row["name"]==tag and row["deviceTypeIdentifier"]==device_type and row.get("isAvailable") is True
         and (not booted or row.get("state")=="Booted"),"could not identify newly created simulator")

    return {"devices":rows}

def build_metrics(raw,stage,group,attempt,elapsed):
    # Observations, not proof of an installed app or a successful command.
    if isinstance(raw,bytes): raw=raw.decode("utf8","replace")
    heads=("SwiftDriver","SwiftCompile","SwiftEmitModule","CompileC","CompileMetalFile",
           "Ld","CodeSign","Validate","Touch","ProcessInfoPlistFile")
    counts=[0]*len(heads)
    timings=[[-1,-1]for _ in heads]
    signals=[0]*8
    summary=False
    row=re.compile(r"^([A-Za-z]+)\s+\(([0-9]{1,6}) tasks?\)\s*\|\s*"
                   r"([0-9]{1,5})(?:\.([0-9]{1,6}))? seconds?$")
    for line in (raw or "").splitlines():
        text=line.strip()
        if not text: continue
        head=text.split(None,1)[0]
        if text=="Build Timing Summary": summary=True; continue
        if summary and (match:=row.fullmatch(text)) and match[1] in heads:
            timings[heads.index(match[1])]=[int(match[2]),int(match[3])*1000000+
                                           int((match[4] or "").ljust(6,"0"))]
            continue
        if head in heads: counts[heads.index(head)]+=1
        if text=="COMPILER_INDEX_STORE_ENABLE = NO": signals[0]+=1
        if "-index-store-path " in text and ("swiftc " in text or "swift-frontend " in text):
            signals[1]+=1
        if text in ("** BUILD SUCCEEDED **","** TEST BUILD SUCCEEDED **"): signals[2]+=1
        if text in ("** BUILD FAILED **","** TEST BUILD FAILED **"): signals[3]+=1
        if text.startswith("Testing started"): signals[4]+=1
        if text.startswith("Test Suite ") and " started at " in text: signals[5]+=1
        if "Installing " in text and ".app" in text: signals[6]+=1
        if text.startswith("Test Case '-["): signals[7]+=1
    data=[stage,group,attempt,elapsed,os.cpu_count() or 0,3,counts,timings,signals]
    return data

import os,platform,subprocess,sys,tempfile,time

def stamp(root):
    found=inventory(root)
    listing=(root/MANIFEST).read_bytes()
    hashes=dict(PLAN['hashes'])
    hashes[WORKFLOW]=FLOW_HASH
    hashes[SCRIPT]=sha((root/SCRIPT).read_bytes())
    need(found==hashes and strict_json(listing)==dict(files=hashes,tests=list(SUBSET)),
         'foreign workflow, file or method')
    return sha(listing)

def clean_env(dev):
    # Keep service account, repository and CI permission variables out of the child process.
    env={k:v for k,v in os.environ.items()if k in
         ('PATH','HOME','TMPDIR','USER','LOGNAME','LANG','LC_ALL','SHELL','__CF_USER_TEXT_ENCODING')}
    env.update(DEVELOPER_DIR=str(dev),LANG='en_US.UTF-8',LC_ALL='en_US.UTF-8')
    return env

def launch_family(family):
    env=os.environ
    need(__debug__ and family in FAMILIES and platform.system()=='Darwin' and
         env.get('GITHUB_ACTIONS')=='true' and env.get('GITHUB_EVENT_NAME')=='push' and
         env.get('GITHUB_REF')==BRANCH and env.get('GITHUB_JOB')=='q01' and
         env.get('GITHUB_RUN_ATTEMPT')=='1' and re.fullmatch('[a-f0-9]{40}',env.get('GITHUB_SHA','')) and
         re.fullmatch('[1-9][0-9]{0,21}',env.get('GITHUB_RUN_ID','')),'isolated runner required')
    root=Path(__file__).resolve().parent
    revision=stamp(root)
    xcodes=[(tuple(map(int,re.findall(r'\d+',p.name))),p/'Contents/Developer')
            for p in Path('/Applications').glob('Xcode_26*.app')
            if 'beta' not in p.name.lower() and (p/'Contents/Developer').is_dir()]
    need(xcodes,'stable Xcode 26 required')
    launch(root,revision,family,env,clean_env(max(xcodes)[1]),subprocess.run)

def launch(root,revision,family,env,local,invoke):
    deadline=time.monotonic()+6060
    slot=FAMILIES.index(family)+1
    base=dict(platform='AppleSimulator',family=family,slot=slot,sha=env['GITHUB_SHA'],
              run=int(env['GITHUB_RUN_ID']),attempt=1,manifest=PLAN['manifest'])
    serial=0
    chain='0'*64
    phase=0
    tested=[]
    fault=0
    def emit(kind,item):
        nonlocal serial,chain
        serial+=1
        line=json.dumps([serial,kind,item],ensure_ascii=True,sort_keys=True,separators=(',',':'),allow_nan=False)
        need(len(line)<3072,'observation too large')
        chain=sha((chain+'\n'+line).encode())
        print('Q01W1 '+line,flush=True)
    def outcome(method,review):
        nonlocal failed_phase
        if not review['complete'] and not failed_phase:
            failed_phase=30+10*SUBSET.index(method)
        if review['scope']=='incomplete':
            emit('absent',[method,review['reason']])
            return
        keys=('complete','failure','failureData','last','nativeDigests','testConfiguration','buildSettings')
        body={k:review[k]for k in keys}
        body.update(method=method,measured=len(review['steps']),observation=canonical(review))
        emit('method',body)
        for item in review['steps']:
            payload=review['observations'][item['step']]if item['phase']in ('dispatch','observed')else None
            emit('step',[item['sequence'],item['step'],item['phase'],payload])
        if review['complete']:tested.append(method)
    def command(key,argv,limit,cwd=root,check=True):
        nonlocal phase
        phase=key
        left=limit if key in (90,91) else min(limit,int(deadline-time.monotonic()))
        need(left>0,'job budget exhausted')
        start=time.monotonic_ns()
        raw=b''
        code=-2
        try:
            result=invoke(list(argv),cwd=cwd,env=local,stdin=subprocess.DEVNULL,stdout=subprocess.PIPE,
                          stderr=subprocess.PIPE if key in (5,6,7,9,31,32,41,42)else subprocess.STDOUT,timeout=left)
            code=result.returncode
            raw=result.stdout
            need(type(code)is int and type(raw)is bytes and (-255<=code<=255),'invalid process result')
            need(not check or code==0,'command failed')
            return result
        except subprocess.TimeoutExpired as e:
            code=-1000
            if type(e.stdout)is bytes:raw=e.stdout
            raise
        finally:
            ms=(time.monotonic_ns()-start)//1000000
            metrics=build_metrics(raw,key,0,1,ms)[4:]if key in (20,30,40)else None
            emit('process',[key,left,ms,code,metrics])
    def sim(*args,timeout=125):
        phases=dict(list=5,create=6,bootstatus=8,shutdown=90,delete=91)
        key=phases[args[0]]
        if args[0]=='list' and 'available' not in args:key=7 if not booted else 9
        return command(key,['xcrun','simctl',*args],timeout).stdout.decode().strip()
    def component(*args,timeout):
        result=command(3 if args[0]=='xcodebuild' else 2,args,timeout,check=False)
        return result.returncode,result.stdout.decode('utf8','replace')
    emit('begin',dict(base=base,approval=APPROVED,receiver=PORTABLE,fixture=revision,ui=PLAN['ui']))
    failed_phase=0
    try:
        version=command(1,['xcodebuild','-version'],125).stdout.decode().splitlines()[0]
        need(re.fullmatch(r'Xcode 26(?:\.\d+){1,2}',version),'wrong Xcode')
        emit('xcode',version[6:])
        require_metal(component)
        before=available_devices(sim)
        title,kind,runtime=select_hardware(before,family)
        tag='ReaderProbe134-'+str(uuid.uuid4())
        booted=False
        device=str(uuid.UUID(sim('create',tag,kind,runtime))).upper()
        need(all(row['udid'].upper()!=device for rows in before['devices'].values()for row in rows),
             'simulator was already present')
        # Only a new, uniquely identified simulator can reach cleanup or test execution.
        check_created(sim,device,tag,kind,runtime)
        try:
            sim('bootstatus',device,'-b',timeout=600)
            booted=True
            spec=dict(base,device=device,deviceType=kind,runtime=runtime.split('.iOS-',1)[1].replace('-','.'))
            emit('device',[spec['runtime'],MODELS[family].index(title)])
            def inspect_device():
                return check_created(sim,device,tag,kind,runtime,booted=True)
            with tempfile.TemporaryDirectory(prefix='q01-')as d:
                folder=Path(d)
                tree=folder/'Project'
                scratch=folder/'Scratch'
                scratch.mkdir()
                for path,expected in PLAN['hashes'].items():
                    target=tree/path
                    data=(root/path).read_bytes()
                    need(sha(data)==expected and target.resolve().is_relative_to(tree.resolve()),'checkout moved')
                    target.parent.mkdir(parents=True,exist_ok=True)
                    with target.open('xb')as stream:stream.write(data)
                build_tree=folder/'NativeProject'
                def verify_native():
                    for path,digest in PLAN['hashes'].items():
                        actual=build_tree/path
                        need(actual.resolve().is_relative_to(build_tree.resolve()) and
                             actual.is_file() and not actual.is_symlink() and sha(actual.read_bytes())==digest,
                             'modified Xcode input')
                for path,digest in PLAN['hashes'].items():
                    dst=build_tree/path
                    need(dst.resolve().is_relative_to(build_tree.resolve()),'copy escaped')
                    dst.parent.mkdir(parents=True,exist_ok=True)
                    with dst.open('xb')as stream:stream.write((tree/path).read_bytes())
                verify_plan(PLAN,build_tree)
                executions=0
                def apple(argv,cwd):
                    nonlocal executions
                    need(cwd==tree,'unverified test directory')
                    verify_native()
                    cwd=build_tree
                    if argv[:2]==['xcodebuild','build-for-testing']:
                        return command(20,argv,2400,cwd,False)
                    if argv[:2]==['xcodebuild','test-without-building']:
                        need(executions<len(SUBSET) and argv.count('-only-testing:'+
                             PLAN['entry'][SUBSET[executions]]['qualified'])==1,'wrong case')
                        executions+=1
                        return command(20+10*executions,argv,1100,cwd,False)
                    need(argv[:4]==['xcrun','xcresulttool','get','test-results'] and
                         argv[4]in ('summary','tests') and executions in (1,2),'unapproved tool')
                    return command((21 if argv[4]=='summary' else 22)+10*executions,argv,125,cwd,False)
                collect(APPROVED,tree,scratch,spec,inspect_device,apple,outcome)
                verify_native()
                need(stamp(root)==revision,'checkout changed')
                if tested!=list(SUBSET):fault=1
        except Exception:
            if not failed_phase:failed_phase=phase
            raise
        finally:
            try:sim('shutdown',device)
            finally:sim('delete',device)
    except subprocess.TimeoutExpired:fault=2
    except Exception:fault=3
    emit('end',[fault,failed_phase or phase,len(tested),chain])
    if fault:raise SystemExit(1)
    need(tested==list(SUBSET) and phase==91,'unfinished pair')
    print("RECHECK verified pair",revision,flush=True)

if __name__=='__main__':
    try:
        need(len(sys.argv)==2,'one approved device family required')
        launch_family(sys.argv[1])
    except Exception:
        # Unstructured errors may contain paths, device identifiers or controller output.
        print('Q01W1 refused',flush=True)
        raise SystemExit(1)
