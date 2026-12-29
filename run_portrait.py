"""Serial neutral portrait simulator controls. No device build, export, uploads or credentials."""
from __future__ import annotations

from collections import Counter
import hashlib
import json
import os
from pathlib import Path
import platform
import re
import subprocess
import sys
from tempfile import TemporaryDirectory
import uuid

ROOT=Path(__file__).resolve().parent
BRANCH="refs/heads/ci/engine-index-01-136"
WORKFLOW=".github/workflows/portrait.yml"
MANIFEST="portrait-files.json"
MODELS={"iPhone": ("iPhone 17 Pro",),
        "iPad": ("iPad Pro 11-inch (M5)","iPad Pro 11-inch (M4)",
                 "iPad Pro 13-inch (M5)","iPad Pro 13-inch (M4)")}
TESTS=('testIndexedEmptySlot', 'testIndexedPoses', 'testIndexedExpression00', 'testIndexedExpression07', 'testIndexedExpression14', 'testIndexedExpression21', 'testIndexedExpression28', 'testIndexedExpression35')
GROUPS={1: ('testIndexedEmptySlot', 'testIndexedPoses'), 2: ('testIndexedExpression00', 'testIndexedExpression07', 'testIndexedExpression14'), 3: ('testIndexedExpression21', 'testIndexedExpression28', 'testIndexedExpression35')}
TARGET="FairiesUITests"
UI_FILE="Tests/FairiesUITests.swift"


def need(value,message):
    if not value:
        raise ValueError(message)


def digest(data):
    return hashlib.sha256(data).hexdigest()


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


LOCALE_HASHES={
    "Settings.bundle/Root.plist": "d23d7e9a3b7b24f76889ff6c24d844382933116d6d9e0817a5293198f170167d",
    "Settings.bundle/ja.lproj/Root.strings": "b0b90035be2e906122ebee98cd3c9b240b7224b42244e31e9a5e660b791296df",
    "Settings.bundle/zh-Hans.lproj/Root.strings": "4da26aa623a6e5ac91b2700264d69b1a01e059d2fc14e63b323cb993cef0a53f",
    "ja.lproj/AppShortcuts.strings": "bfaa408c61a7bf2bb0232ce9a6e94758990b786f6233c096027fbd24b098de60",
    "ja.lproj/InfoPlist.strings": "2943cbd0c1975727fb62a507a7092fb676244b721f7d84ad11407e1fd8b44410",
    "ja.lproj/Localizable.strings": "6aca0c295f76565a91a2af014e7211d4b57d76512b8f1e639077fc5ebb1841e6",
    "zh-Hans.lproj/AppShortcuts.strings": "2c1fd67c528f57b426e23757d127c822b41104803c38246c34d3a99d1de33a3c",
    "zh-Hans.lproj/InfoPlist.strings": "c94881c2584ce570a39a6059dd4c39a9ddee388b68bf8a45d35a7136f544dbe2",
    "zh-Hans.lproj/Localizable.strings": "4c10988f19fb8802e203b50e5a57c3546c16fbe2858b7b87f011e4ddc1b3c19d"
}


def verify(root):
    found=inventory(root)
    listed=json.loads((root/MANIFEST).read_bytes())
    need(found==listed["files"] and listed["tests"]==list(TESTS),"stale simulator inventory")
    names=[p for p in found if p.startswith(".github/")]
    need(names==[WORKFLOW],"unexpected second workflow")
    need([p for p in found if p.startswith("Tests/")]==[UI_FILE],"unexpected test target")
    need([p for p in found if p.startswith("Content/")]==["Content/README.txt"],"unexpected content")
    need(found.get("Sources/HalfRows.h")=="707d712b80f3fcd7539aa5c6ebc5db9717c42d9faabc6316902590579e6311e2","native header changed")
    need(all(found.get(path)==pin for path,pin in LOCALE_HASHES.items()),"changed or missing language resources")
    need(all(name in LOCALE_HASHES or name in {"Sources/HalfRows.h","run_portrait.py","Info.plist",WORKFLOW,UI_FILE,"Content/README.txt",
                      "Assets.xcassets/Contents.json","Assets.xcassets/AppIcon.appiconset/Contents.json",
                      "Assets.xcassets/AppIcon.appiconset/Icon.png","Settings.bundle/Root.plist",
                      "Fairies.xcodeproj/project.pbxproj","Fairies.xcodeproj/xcshareddata/xcschemes/Fairies.xcscheme",
                      "Fairies.xcodeproj/xcshareddata/xcschemes/FairiesChecks.xcscheme"}
             or re.fullmatch(r"Sources/[A-Za-z0-9_]+\.(?:swift|metal)",name) for name in found),"unexpected file")
    pins={
        ".github/workflows/portrait.yml": "7e8aacce5e9d8620dc9824fa9f735ef7fab8c05dbf413563e83d973b24ef36a9",
        "Assets.xcassets/AppIcon.appiconset/Contents.json": "d93f046527ef836abb9875ec1ef3465b1230a7e414c00e54e07ed03b2d085159",
        "Assets.xcassets/AppIcon.appiconset/Icon.png": "9087966712ca2febc19ed98adc3d20848e9d95d0f40b88497fdace4a08f8fc92",
        "Assets.xcassets/Contents.json": "a3393322cd7b4c1e0aa93bebe09abaa91ad891290d1225b0b5d10b5c6f216025",
        "Content/README.txt": "3c40a334e05f222ece551e4c5fe3b49b13e9bd67e5fc00d5d5b3a914b80deaea",
        "Fairies.xcodeproj/project.pbxproj": "1bdeacf575d65869cd2f6dfac0902fe29c4524a96169ac4c8c3b9b157b14c0de",
        "Fairies.xcodeproj/xcshareddata/xcschemes/Fairies.xcscheme": "327d032bfb0d52c3aac6bebf0a229c077666d6200e034af868f96249dbd64264",
        "Fairies.xcodeproj/xcshareddata/xcschemes/FairiesChecks.xcscheme": "5506067408b959486064e8b1abed5b1f63f9e74dd4789653c41d52818993ad5b",
        "Info.plist": "98594b46f1259379f17321c6649793f076ab7417b73ec0d9b73d9446c932201a",
        "Settings.bundle/Root.plist": "d23d7e9a3b7b24f76889ff6c24d844382933116d6d9e0817a5293198f170167d",
        "Settings.bundle/ja.lproj/Root.strings": "b0b90035be2e906122ebee98cd3c9b240b7224b42244e31e9a5e660b791296df",
        "Settings.bundle/zh-Hans.lproj/Root.strings": "4da26aa623a6e5ac91b2700264d69b1a01e059d2fc14e63b323cb993cef0a53f",
        "Sources/AdaptiveFrame.swift": "3e4cf4e580156230936c84f44bebb65c3d029faba7475eb6327f38bcf5a1ea17",
        "Sources/AdaptiveLayout.swift": "128cd8566c5e765c74903919f15a2cb2cccc4a45e3785fbf8fe1b326326f7fe4",
        "Sources/ArtCollection.swift": "efbeb157a65830a892b9e519b23e4af1e0bc7ac97ef1f298869963b7ad81159e",
        "Sources/ArtworkMenu.swift": "4ae23665b8c97cbd4a273d6ca84c4ab89345c74e05de6ae53f0c2dc2929c5bd8",
        "Sources/AudioRack.swift": "df502f103f307e741c9786ce543b5a198932e46aa5ff1c36bcbc7089f84ba5c3",
        "Sources/AutomaticMeter.swift": "81276e9f86a94cb469d7f44670a4919ec9a522d1d9183c8a3e5640bb8fa0f99d",
        "Sources/CanvasGPU.metal": "f846fd3835732995b9713e566fc11e2571ec0191ceeae54ad785c99871a9c38c",
        "Sources/ClassicCover.swift": "214358f19e5a0c172767f5222a3dde0007cdeca8254075a043b9bedb474c5315",
        "Sources/ClassicFiles.swift": "e5a903631ce043fbd5ee209720b6b65380650707476b8ad38aed68c1210c2248",
        "Sources/ClassicReader.swift": "c9215d5c9f20597152a279032d12f3420834b29e90db03a07a6665456af1f8b2",
        "Sources/ClassicSkin.swift": "91dd50b06e39a1b1b90780d62334387f0ea48557982eb0b785671dd769cfacd5",
        "Sources/CloudSaveLedger.swift": "4d5de846bc18f6ee0c63d02647b63cbaa2718236edf97d37c075fe1f9e2074ac",
        "Sources/CloudSaves.swift": "d23fe3422b7c20333dc128b94695e1fa5eebe66dfac0c0482b12be1093faf6e4",
        "Sources/Demo.swift": "54481c5acae8f21b71d7d8af978ba717a84bf0feac364e6c10015c68a90f26ca",
        "Sources/ExportGrid.swift": "03933d536501a95761343e35d4dc6d6b943977dc961875a2dbad83f2a7e7fc83",
        "Sources/FairiesApp.swift": "33464e6bf6c75939f1f4e3e1844c2c4ad1df76c8d8b209599524bb11383ca50e",
        "Sources/FilmPlayer.swift": "28e8bb9152e836c2e800b07c0cde091c9d62817e1cd2e000603e621d6b5cc33f",
        "Sources/HalfRows.h": "707d712b80f3fcd7539aa5c6ebc5db9717c42d9faabc6316902590579e6311e2",
        "Sources/IllustratedPage.swift": "1883bc000145ba9c24247e0d04dff40cb917e7f53ab6d129f25d93c73ed203c5",
        "Sources/InterfaceText.swift": "903b111a956cf1eb03f46dc71b14e9aac3d4452ddd64881d292cc76bfff43afd",
        "Sources/Library.swift": "4a7c81d88ab03698023a47a9b608a3bf9a32bbc89f8e7ac84757bf4e9be6bb37",
        "Sources/LiveVoiceOutput.swift": "e7eb49b695fe826abfab5a48ab50177d5525d5ab7f6d53dbbd279d96439b7752",
        "Sources/MediaPaths.swift": "facd2245b628c4d4743c00fe822b282639d49e713388a39abd486e68f5d57ab0",
        "Sources/MediaStage.swift": "049e8d92111fd29b272e56f24ae1eaffe959b83efc54156696f300042d4c5021",
        "Sources/MediaVolumeFeedback.swift": "cbfe673de842827ee112d9c34d06b6950165b3010cb407d46ec45d89d6427d95",
        "Sources/MenuWorkarea.swift": "589bca1f02c4b7b966c05605a7b21a78568875a01f732fd88583575d9fb9c84f",
        "Sources/MetalStage.swift": "3a3708fbf281eee9701fb7d1a7d18cdd594e83d4009d588ac27e2ce7a773c880",
        "Sources/Narration.swift": "1e8b139c378bc1e5b034fcbd1574df264882584813e06849a31bf4bd5c034bde",
        "Sources/OriginalControls.swift": "c747be8887e2062b2cffee537c6eff5744b3f9b8f180b80306803c9e7d2e9469",
        "Sources/OriginalExtras.swift": "422a4894cdcf0dfbc65544b170e858983d1b5c67db50e0a85d0fc906ebcea7b8",
        "Sources/OriginalPanels.swift": "47c974c844aeb2a75edd13ce303df6fb1c3fad9e6f34ba5126159f37dea77898",
        "Sources/OriginalSettings.swift": "a4969c8d00549fd9bf526c8256b182ed2bebb4fd0186934d23f82fcec819ce34",
        "Sources/OutsideControls.swift": "69873e5d6c7501f58254f9218541dd36e2c16467085c25201d466d9a1c4de78b",
        "Sources/PacGraphic.swift": "fe691e03e704dad8b674d4b8eedfd413e5ca94798f8cef119e0e501d4c178e0a",
        "Sources/PackInstaller.swift": "ad7cbf6f56393123da4394ae6c13b378bdf5ccd68af5d24e274f7acd45cdb47b",
        "Sources/PortraitRoom.swift": "5babb2271e54f25e94d681da90bc55621cb3f6c15109ee7694d6d764a80bb87c",
        "Sources/Preferences.swift": "31a8496bb25e88128ca3118d8ddbfa4c371c723b91a2a1af5b3ebceef850561a",
        "Sources/ProfileDocuments.swift": "709b5986cd3bc246ee9935b7fa6460b8602059453ca0147346d665bf80019c3b",
        "Sources/ProfileStore.swift": "43a2633840d5b1ad418405ff93932d151071558b034063a74d0e965fa4e8bb75",
        "Sources/ProgressJournal.swift": "cad7e45b98007647d02c298047fff83b03055db6ebc01584b0ec29750408b1cf",
        "Sources/ReaderCore.swift": "62ad77611dbe7e251375d9e34a61a6314aeb9501eacfef8f0e3f3c7642d8595c",
        "Sources/ReaderInput.swift": "f9e44294cf39cee0c30af5d034543b55c31b5f9d4e44f1c3de2c51f785903ecc",
        "Sources/Reading.swift": "6c397d31bf5e5d76c070410dac1ce8ac91b8b7b326a6aa81e2ebbbcdaed212d2",
        "Sources/RenderBudget.swift": "1b4d01a4532c0f4f0003f2a4330a6a959eed25e7b8faac251eb3df14e4bf37ab",
        "Sources/RenderCore.swift": "00732aa115c9ed6555fa7ef1282bcac2620baae5cbfe555ac481ab7831f1d76e",
        "Sources/SaveBank.swift": "70e04435880abefa8fe0e58a65b1be075f75785acc128f661f04ca4f7e8b1ccc",
        "Sources/SaveTransfer.swift": "ccefdf9c883cbe71bcc5232b07d28d325248e0f223aec229203a2dc0f79ab885",
        "Sources/SceneExport.swift": "e4b3c5c9c359dc94fef695dd0cf6e3add4f400f8c9baba4b357b343cba41c2db",
        "Sources/Settings.swift": "c17a26581cf490ff7fd60f927397fb45d7f9bc196d44a87c5e456816f3a96327",
        "Sources/SharedModelStore.swift": "d0244b5dfcc2d9aae34a1f2c4b12b232ac9683bc79044ff63d4c058def74dc75",
        "Sources/Shelf.swift": "0f4a2fba8823a855a789d070cc9536c5cae96f5e74de8c5713c953ed92c0c9da",
        "Sources/ShelfInteraction.swift": "ae439da68998aabf3256972d51c236154d21e76c5c7b04e81dc09d2063f8ae06",
        "Sources/ShelfPaging.swift": "d3a013dd223315a63de4e7d7768005219b6131c1420c8f5d2c5ec6c2ca2cdedf",
        "Sources/SimulatorChecks.swift": "e3c9326c8456438e1f5699fba8afec0c52fabd31d3e0144cbc26ce4ade28e4c3",
        "Sources/SpeechQueue.swift": "eb706d2d86f0084849bd51f8703f6c5ee890f3a5f12b7ce35ebc62e9a1e14284",
        "Sources/SpeechWorkshop.swift": "b735a700d625554848a572e5802f45e6690bc305a390752c5e27acc251c8b0bd",
        "Sources/Stage.swift": "5151a49e498055829a8b440ce15cf78270e1ec1beec465969df9e25550a0e996",
        "Sources/StorageActions.swift": "b4e4faabf1457d9cdae31cf567ed95d4f76154c1c3afe60c34186ec314041300",
        "Sources/StorageRequests.swift": "bc3ab39ccce56d6915b688e468524b87e755c2b29f9b22879db8d575252cac11",
        "Sources/StorageShortcuts.swift": "1b4ae3087623ddee959bb81b9b7dba094daee16e10d003d474e7a19cc2993692",
        "Sources/Story.swift": "a10abaef5b94a88072599f410860b2eace52e02117eaf2f19b8fdd25c27f4b92",
        "Sources/StoryArt.swift": "a7f13b36a2c54f8a27b7aa16cfeab542c7e331c10002511179429476abaf9a01",
        "Sources/StoryCollection.swift": "1b7f54c9ff55e235ad93f6d033983d61e777416df0685a4e1849943221115cbc",
        "Sources/StoryDecoder.swift": "b55d45b189e484d675cad7467347a841a5fd440cf96bd03ae6914863bad4b5cf",
        "Sources/StoryIndex.swift": "b7dd94bdedfe4e2c950e7290b1c9cadbf15434eb5454af2183d623ee62969475",
        "Sources/StoryProgram.swift": "6cc8480bbe96471d704cc0049337357727c25bdae85c41f790e2d06783e162c1",
        "Sources/StoryStage.swift": "36ce72d2665fe661951a4a1a2c81619f6787668bdad9ae2c05b82233290f5bb9",
        "Sources/StoryTheme.swift": "7a0f1a74af75025965057fa2e2d4be84539478af08c0aab5da77d111d8e77224",
        "Sources/SubtitlePages.swift": "70a56263a5b6fa244387d6a3280c38383140d249b632947641e045744be9ffbc",
        "Sources/SystemSound.swift": "7e4249a44e4c65ef1d1e1cc40c14a025c2c4310a25bb991893207c45898cff53",
        "Sources/VSANETalker.swift": "e1850fcc2953a8a4909c5222480b1937c39ab56a36a0914e113297a59a453cb2",
        "Sources/VSAudio.swift": "14cd887abfc09571e15340115435adbe34c071c10e7bb73bf8cd8e98c5a2c8b1",
        "Sources/VSContour.swift": "f73bb36f5c591b3ad807544fedd7fc0e52dc2757dc567e7d029c6853ff8bd08d",
        "Sources/VSCoreMLVocoder.swift": "40bf690451127ab4b523279ca3e5056e952dfdbb938a850925529c53799ca51e",
        "Sources/VSHostTables.swift": "fe7e11ca59c2b0059e675392b7c08a899b493970911b0c481a66188d9348eeee",
        "Sources/VSInstaller.swift": "b32572dac66c23a0400c61b4cca09452db4e89dc6d9d7171c37ee035aafac377",
        "Sources/VSKVPrefix.swift": "29a8aab244b07b6e666b3f7f9ff71dae176589380d436d082ffbf9f85b2dfd90",
        "Sources/VSModelImport.swift": "b0c3f7c11e00d71494b4c52d94f64dff9c4a810dfc7a4d35b4c42c84b6b87455",
        "Sources/VSNPY.swift": "dcad058f564dcf6fd79b9d8c2bf9072af007dd2522265ea3057d6e1111a807d8",
        "Sources/VSProsody.swift": "37a5f3f4106668f23c4fa6bf46b903714a5eb013488ca22602396730e8b7b18f",
        "Sources/VSQwenANEEngine.swift": "2fa1cc5e71c94fa5a18fec50bfe505f80f3e71e37184d0273d220595ec4ec604",
        "Sources/VSQwenBreak.swift": "fa2599bbf972da200d0ef34b82f109dd3e6e68e460d75cfab2eaadb64a0a7507",
        "Sources/VSQwenMel.swift": "9c241806cb3803c1537bce628de252793009b7ec9aed941032e4415ec64f6616",
        "Sources/VSQwenSilence.swift": "f13e26aef08e02e76dfd0f79b373dc413f0354e245863b3209bdb7a0172b3816",
        "Sources/VSQwenStreamTrim.swift": "f43c0582961ba8c64908a4e0d296da25a392a737f051560f3e6c5c59c22ca09f",
        "Sources/VSQwenVoiceFiles.swift": "aeb1e52cabc34cec299692d8ddbc810cab2ee5631b7145e96c9e0cbc5ad565ba",
        "Sources/VSReference.swift": "6b886f9caba0647da178520f1cdf4b08a984c55e52b7fd643b8c971cf92fa966",
        "Sources/VSSampler.swift": "e79eb85dfd4d82c5536092d5628bb8b0632607f34289ba1b28f90c4d3a6cd97e",
        "Sources/VSSpeaker.swift": "0b758b7b3b6f86c6b9c5bd6e567301d6086fd7d70a0a032a70775005c814acfb",
        "Sources/VSSynthesis.swift": "3245dc443c6865645e3ecb788653719f25cb1af91defd1648155e364f8f3340f",
        "Sources/VSTokenizer.swift": "5e6107f37ba04b4f61e91898e650e60ba7ad2e0f778733dcd50772129d89f5b9",
        "Sources/VSTrial.swift": "dcb70dd07ca1117a1b419def468d80780614b13dd5fc5b9a3cf41665b749b6a0",
        "Sources/VSVocoderHead.swift": "ef1e3c5737014165be95f1e6d3cef2eb94c69186e703f70ace892dddb5d9eada",
        "Sources/VSVoiceCache.swift": "d15ab694c79086e24ed86f453c8d52199779d89d9d9358583a18c60cc77ff78a",
        "Sources/VSWeights.swift": "1153eb961ea4bd9b135feeda5a7355e56494dd5947cebc74050c570cb7eecdf6",
        "Sources/Visual.swift": "3e01815b95d9aaf06166ab176b8d906d5847eb5b6b00828d4f4b3341b6c90c2e",
        "Sources/VolumeMeterBounds.swift": "a1b938c64e45face2c196c4340130116eb0cdfe077ef7b98e35d53229d4bb563",
        "Tests/FairiesUITests.swift": "06ef2d4ce83b16dbf5c63d2cb156a68b7b43cb622317de195b3d9504dfeeff71",
        "ja.lproj/AppShortcuts.strings": "bfaa408c61a7bf2bb0232ce9a6e94758990b786f6233c096027fbd24b098de60",
        "ja.lproj/InfoPlist.strings": "2943cbd0c1975727fb62a507a7092fb676244b721f7d84ad11407e1fd8b44410",
        "ja.lproj/Localizable.strings": "6aca0c295f76565a91a2af014e7211d4b57d76512b8f1e639077fc5ebb1841e6",
        "zh-Hans.lproj/AppShortcuts.strings": "2c1fd67c528f57b426e23757d127c822b41104803c38246c34d3a99d1de33a3c",
        "zh-Hans.lproj/InfoPlist.strings": "c94881c2584ce570a39a6059dd4c39a9ddee388b68bf8a45d35a7136f544dbe2",
        "zh-Hans.lproj/Localizable.strings": "4c10988f19fb8802e203b50e5a57c3546c16fbe2858b7b87f011e4ddc1b3c19d"
}
    need(set(found)==set(pins)|{"run_portrait.py"} and all(found.get(k)==v for k,v in pins.items()),
         "unexpected portrait input")
    need(len(found)==117 and all(k.startswith("testIndexed") for k in TESTS), "wrong input count")
    return digest((root/MANIFEST).read_bytes())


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


# Independent, locally retained xcresults. The plan is not shared between machines or runs.
import plistlib
import time

def progress(group, phase, state, elapsed=0, extra=None):
    print("Portrait lifecycle",json.dumps([group,phase,state,elapsed,extra or []],separators=(",",":")),flush=True)

def _test_plan(scratch):
    folder=scratch/"DerivedData"/"Build"/"Products"
    paths=list(folder.glob("*.xctestrun"))
    need(len(paths)==1,"missing or ambiguous test plan")
    plan=paths[0]
    need(plan.resolve()==plan and plan.is_file() and 0<plan.stat().st_size<4_194_304,
         "unexpected test plan")
    payload=plan.read_bytes()
    obj=plistlib.loads(payload)
    # Non-plan schemes produce v1 with one top-level target. A v2 plan
    # must contain a single enabled configuration and the very same target.
    need(type(obj) is dict, "invalid plan")
    metadata=obj.get("__xctestrun_metadata__",{})
    need(type(metadata) is dict, "invalid test metadata")
    version=metadata.get("FormatVersion")
    need(type(version) in (int,str) and str(version) in ("1","2"), "unexpected plan schema")
    if str(version)=="1":
        keys=set(obj)-{"__xctestrun_metadata__","CodeCoverageBuildableInfos","ContainerInfo"}
        need(keys=={TARGET}, "unexpected flat targets")
        target=obj[TARGET]
        need(type(target) is dict and target.get("BlueprintName",TARGET)==TARGET, "unexpected flat bundle")
    else:
        config,=obj["TestConfigurations"]
        target,=config["TestTargets"]
        need(TARGET not in obj and config.get("IsEnabled",True) is True
             and target.get("BlueprintName")==TARGET,"unexpected configured target")
    need(target.get("IsUITestBundle") is True and target.get("IsEnabled",True) is True
         and not target.get("OnlyTestIdentifiers") and not target.get("SkipTestIdentifiers"),
         "unexpected test selection")
    return plan,digest(payload)

def _build_progress(scratch,started,status,raw):
    # Phase 9 is diagnostic only. The build return code and plan gate remain authoritative.
    data=raw.decode("utf8","replace") if isinstance(raw,bytes) else (raw or "")
    prefixes=("SwiftDriver ","SwiftCompile ","CompileMetalFile ","Ld ","CodeSign ","Validate ")
    counts=[0]*len(prefixes)
    for line in data.splitlines():
        line=line.lstrip()
        for i,prefix in enumerate(prefixes):
            if line.startswith(prefix):
                counts[i]+=1
                break
    tree=scratch/"DerivedData"/"Build"/"Intermediates.noindex"/"Fairies.build"/"Debug-iphonesimulator"
    for target in ("Fairies",TARGET):
        try:
            objects=(tree/(target+".build")/"Objects-normal").glob("*/*.o")
            counts.append(sum(1 for p in objects if p.is_file() and not p.is_symlink()))
        except OSError:
            counts.append(-1)
    progress(0,9,status,(time.monotonic_ns()-started)//1_000_000,counts)

def _build_with_progress(argv,scratch,started,limit):
    # communicate() drains both streams, including when Xcode emits very long
    # command lines. Only cumulative, anonymous counts are ever printed.
    with subprocess.Popen(argv,cwd=ROOT,stdin=subprocess.DEVNULL,stdout=subprocess.PIPE,
                          stderr=subprocess.STDOUT) as proc:
        raw=b""
        try:
            while True:
                left=limit-(time.monotonic_ns()-started)/1e9
                if left<=0:
                    _build_progress(scratch,started,-1,raw)
                    raise subprocess.TimeoutExpired(argv,limit,output=raw)
                try:
                    raw,_=proc.communicate(timeout=min(90,left))
                except subprocess.TimeoutExpired as err:
                    raw=err.stdout or raw
                    if left<=90:
                        _build_progress(scratch,started,-1,raw)
                        raise subprocess.TimeoutExpired(argv,limit,output=raw) from None
                    _build_progress(scratch,started,0,raw)
                else:
                    _build_progress(scratch,started,1 if proc.returncode==0 else -2,raw)
                    return subprocess.CompletedProcess(argv,proc.returncode,raw)
        except BaseException:
            if proc.poll() is None:
                proc.kill()
            proc.wait()
            raise

def build_command(device,scratch):
    need(str(uuid.UUID(device)).upper()==device,"invalid simulator identifier")
    return ["xcodebuild","build-for-testing","-project","Fairies.xcodeproj","-scheme","FairiesChecks",
            "-configuration","Debug","-sdk","iphonesimulator","-destination","platform=iOS Simulator,id="+device,
            "-destination-timeout","180","-parallel-testing-enabled","NO",
            "-disableAutomaticPackageResolution","-skipPackageUpdates","-showBuildTimingSummary",
            "-derivedDataPath",str(scratch/"DerivedData"),"-resultBundlePath",str(scratch/"build.xcresult"),
            "-jobs","2","COPY_PHASE_STRIP=NO","STRIP_INSTALLED_PRODUCT=NO","COMPILER_INDEX_STORE_ENABLE=NO"]

def compile_tests(device,scratch):
    need(not any(scratch.iterdir()),"fresh build required")
    progress(0,1,0)
    started=time.monotonic_ns()
    outcome=_build_with_progress(build_command(device,scratch),scratch,started,1800)
    need(outcome.returncode==0,"build failed")
    plan=_test_plan(scratch)
    progress(0,1,1,(time.monotonic_ns()-started)//1_000_000)
    return plan

def invocation(device,scratch,plan,group,attempt=1):
    need(type(attempt) is int and attempt in (1,2) and type(group) is int and group in GROUPS,
         "unexpected batch or attempt")
    need(str(uuid.UUID(device)).upper()==device,"invalid simulator identifier")
    need(_test_plan(scratch)==plan,"test plan changed")
    bundle=scratch/("portrait-"+str(group)+"-"+str(attempt)+".xcresult")
    need(not bundle.exists(),"reused result path")
    return ["xcodebuild","test-without-building","-xctestrun",str(plan[0]),
            "-destination","platform=iOS Simulator,id="+device,"-destination-timeout","180",
            "-parallel-testing-enabled","NO",
            *["-only-testing:"+TARGET+"/IndexedPortraitTests/"+name for name in GROUPS[group]],
            "-resultBundlePath",str(bundle)]

def check_context():
    sha=os.environ.get("GITHUB_SHA","")
    run=os.environ.get("GITHUB_RUN_ID","")
    need(re.fullmatch("[0-9a-f]{40}",sha) and re.fullmatch("[1-9][0-9]{0,19}",run)
         and os.environ.get("GITHUB_RUN_ATTEMPT")=="1" and os.environ.get("GITHUB_JOB")=="portrait",
         "wrong run context")
    return dict(sha=sha,run=int(run))

def run_group(family,device,tag,device_type,runtime,scratch,read,sim,stamp,plan,group,deadline):
    expected=PROGRAMS[group]
    started=time.monotonic_ns()
    batch_deadline=min(deadline,time.monotonic()+5400)
    for attempt in (1,2):
        check_created(sim,device,tag,device_type,runtime,booted=True)
        command=invocation(device,scratch,plan,group,attempt)
        bundle=command[command.index("-resultBundlePath")+1]
        meta=dict(group=group,attempt=attempt,family=family,fixture=stamp,plan=plan[1],
                  contract=IP1_CONTRACT,**check_context())
        print("Portrait begin",json.dumps(meta,sort_keys=True,separators=(",",":")),flush=True)
        limit=int(batch_deadline-time.monotonic())
        need(limit>0,"batch deadline")
        try:
            outcome=subprocess.run(command,cwd=ROOT,stdin=subprocess.DEVNULL,stdout=subprocess.PIPE,
                                   stderr=subprocess.STDOUT,timeout=limit)
        except subprocess.TimeoutExpired as err:
            raw=err.stdout or b""
            ip1_observe(raw,expected,meta)
            excerpts(raw.decode("utf8","replace"))
            progress(group,3,-1,(time.monotonic_ns()-started)//1_000_000)
            raise RuntimeError("portrait batch timed out") from None
        cursor=ip1_observe(outcome.stdout,expected,meta)
        text=outcome.stdout.decode("utf8","replace")
        excerpts(text)
        def report(kind):
            return json.loads(read("xcrun","xcresulttool","get","test-results",kind,"--path",bundle))
        summary=report("summary")
        if family=="iPhone" and attempt==1 and outcome.returncode==65 and not cursor.positions:
            try:
                retry=startup_failure(summary,report("tests"),text,device,runtime)
            except (subprocess.SubprocessError,ValueError,OSError):
                retry=False
            if retry:
                progress(group,4,0)
                check_created(sim,device,tag,device_type,runtime,booted=True)
                sim("shutdown",device)
                sim("bootstatus",device,"-b",timeout=600)
                continue
        explain(summary,outcome.returncode)
        outcome.check_returncode()
        executed=verify_result(summary,report("tests"),device,runtime,GROUPS[group])
        need(tuple(executed)==GROUPS[group],"portrait native result order changed")
        need(cursor.closed and not cursor.error and len(cursor.positions)==len(expected),
             "portrait sequence incomplete")
        need(_test_plan(scratch)==plan,"test plan changed during run")
        proof=dict(meta,positions=cursor.positions,tests=executed,output=digest(outcome.stdout))
        print("Portrait verified",json.dumps(proof,sort_keys=True,separators=(",",":")),flush=True)
        progress(group,3,1,(time.monotonic_ns()-started)//1_000_000)
        return executed
    raise RuntimeError("unexpected simulator attempt")


def matches_device(machine,device,runtime):
    expected=runtime.split(".iOS-",1)[1].replace("-",".")
    return (machine["platform"]=="iOS Simulator" and machine["deviceId"].upper()==device
            and (machine["osVersion"]==expected or machine["osVersion"].startswith(expected+".")))


def verify_result(summary,details,device,runtime,expected):
    for row in [summary,*summary["devicesAndConfigurations"]]:
        need(all(type(row.get(key,0)) is int for key in ("passedTests","failedTests","skippedTests",
            "totalTestCount","expectedFailures")), "non-integer result counters")
    need(summary.get("result")=="Passed" and summary.get("totalTestCount")==len(expected) and
         summary.get("passedTests")==len(expected) and summary.get("failedTests")==0 and
         summary.get("skippedTests")==0 and summary.get("expectedFailures",0)==0 and
         not summary.get("testFailures"),"tests did not pass exactly once each")
    reports=summary["devicesAndConfigurations"]
    need(len(reports)==1 and reports[0]["passedTests"]==len(expected) and reports[0]["failedTests"]==0
         and reports[0]["skippedTests"]==0 and reports[0]["expectedFailures"]==0,"incomplete target")
    machine=reports[0]["device"]
    # The XCResult display name is the generated simulator's tag. Compare
    # the actual device ID, not the user-visible name or a model substring.
    need(matches_device(machine,device,runtime),"result belongs to a different runtime or simulator")
    executed=[]
    def walk(node):
        if node.get("nodeType")=="Test Case":
            label=node.get("name","").rsplit("/",1)[-1].split("(",1)[0]
            need(node.get("result")=="Passed","test not passed")
            executed.append(label)
        for child in node.get("children",[]):
            walk(child)
    for node in details["testNodes"]:
        walk(node)
    need(Counter(executed)==Counter(expected),"unexpected, duplicate or missing test")
    return executed


def explain(record, code):
    """Only emit XCTest identifiers, counters and bounded diagnostic text for this neutral fixture."""
    counts={k:record.get(k) for k in ("result","passedTests","failedTests","skippedTests","totalTestCount")}
    print("Result",code,json.dumps(counts,sort_keys=True),flush=True)
    # Avoid dumping test logs or device identifiers when Xcode changes schema.
    for report in record.get("devicesAndConfigurations",[])[:2]:
        keys=("passedTests","failedTests","skippedTests","expectedFailures")
        machine=report.get("device",{})
        print("Result target",json.dumps({key:report.get(key) for key in keys},sort_keys=True),
              clean(str(machine.get("platform"))),clean(str(machine.get("osVersion"))),flush=True)
    for issue in record.get("testFailures",[])[:14]:
        line=str(issue.get("testName",""))+" "+str(issue.get("failureText",""))
        print("Test issue",clean(line),flush=True)

def clean(line):
    if re.search(r'(?i)token|authorization|extraheader|secret|password|keychain|bearer',line):
        return "[redacted]"
    text=re.sub(r"[\x00-\x1f\x7f]"," ",line)
    return re.sub(r"(?:https?\S+|[a-zA-Z0-9+/=_-]{70,}|/\S+/([A-Za-z0-9_-]+\.(?:swift|m))(?=:))",
                  lambda m:m[1] or "…",text).replace("::","·")[:420]

def excerpts(raw):
    keep = re.compile(r"(?i)Test (Case|Suite)|failed to|timed out|XCTAssert|XCTFail|Error Domain|"
                      r"error:|Exception|Unable to|crashed|was not|runner exited|never finished|"
                      r"^Reader phase test[A-Za-z0-9_]+(?:\(\))? (?:initial|settings restart|settings option readback|resume prompt relaunch) "
                      r"(?:launch|foreground|window query|geometry checked) [0-9]+s$")
    lines=[line for line in raw.splitlines() if keep.search(line)]
    for line in lines[-65:]:
        print("Test output",clean(line),flush=True)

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


AX_FAILURE=("The test runner failed to initialize for UI testing. "
            "(Underlying Error: Timed out waiting for AX loaded notification)")
AX_COUNTS=dict(passedTests=0,failedTests=1,skippedTests=0,expectedFailures=0)


def startup_failure(summary,details,raw,device,runtime):
    """Fail closed unless the sole failure is XCTest's pre-test AX handshake."""
    def counts(item):
        return all(type(item.get(k)) is int and item[k]==v for k,v in AX_COUNTS.items())
    try:
        if (summary["result"]!="Failed" or type(summary["totalTestCount"]) is not int or
                summary["totalTestCount"]!=1 or not counts(summary) or not raw.strip()):
            return False
        report,=summary["devicesAndConfigurations"]
        issue,=summary["testFailures"]
        if (not counts(report) or not matches_device(report["device"],device,runtime)
                or not re.fullmatch(r"26(?:\.\d+){1,2}",report["device"]["osVersion"])):
            return False
        if (report.get("testFailures") or details.get("testFailures") or
                any(block.get(k) for block in (summary,report,details) for k in
                    ("errors","issues","failures","otherFailures","buildErrors","testErrors","crashes"))):
            return False
        match=re.fullmatch(r"("+re.escape(TARGET)+r"-Runner \([1-9][0-9]*\) encountered an error) "
                           +re.escape(AX_FAILURE),issue["testName"]+" "+issue["failureText"])
        if not match or issue.get("targetName",TARGET)!=TARGET:
            return False
        name=match[1]
        # Xcode may count the runner itself as one failed synthetic case.
        # Never retry an application case, a second branch or an unknown node.
        if "devices" in details:
            machine,=details["devices"]
            if not matches_device(machine,device,runtime):
                return False
        nodes=details["testNodes"]
        if not isinstance(nodes,list):
            return False
        seen=set()
        while nodes:
            node,=nodes
            kind=node["nodeType"]
            if kind in seen or node.get("result","Failed")!="Failed":
                return False
            seen.add(kind)
            if kind=="Test Case":
                if node.get("name")!=name or node.get("result")!="Failed":
                    return False
            elif kind=="Failure Message":
                if node.get("name")!=AX_FAILURE or node.get("children"):
                    return False
            elif kind not in ("Test Plan","Unit test bundle","UI test bundle","Test Suite","Test Bundle"):
                return False
            nodes=node.get("children",[])
            if not isinstance(nodes,list):
                return False
        evidence=json.dumps([issue,details])
        if (any(method in evidence or method in raw for method in TESTS)
                or re.search(r"XCTAssert|XCTFail|XCTSkip|SIGNAL-RESULT",evidence)):
            return False
        # Inspect the complete, untruncated process output before printing excerpts.
        for line in raw.splitlines():
            if re.search(r"(?i)\btest (?:case|suite)\b|XCTAssert|XCTFail|XCTSkip|SIGNAL-RESULT|"
                         r"\b(?:launch(?:ed|ing)?|open)\s+(?:app(?:lication)?\b|com\.|.*Fairies\.app)|"
                         r"exception|crash(?:ed)?\b|runner exited|never finished|unable to",line):
                return False
            if re.fullmatch(r"\s*(?:Testing failed:|Failed tests:|\*\* TEST FAILED \*\*)\s*",line):
                continue
            other=line.replace(name+" ("+AX_FAILURE+")","").replace(name+" "+AX_FAILURE,"")
            if re.search(r"(?i)\b(?:failed|failure|error|timed out)\b",other):
                return False
        return True
    except (AttributeError,KeyError,TypeError,ValueError):
        return False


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


from collections import namedtuple
Event=namedtuple("Event","method step phase text")
LIMIT=96*1024*1024
class Rejected(ValueError):
    def __init__(self,code):
        self.code=code
        super().__init__(code)
_NATIVE=re.compile(r"(.+ passed) \([0-9]{1,7}(?:\.[0-9]{1,9})? seconds?\)\.")
_SENSITIVE=re.compile(r"(?<![A-Za-z0-9_])IP1|Test Case ")
_FAILURE=re.compile(r"(?:\*\* TEST FAILED \*\*|Test Suite .+ failed at |error: -\[FairiesUITests\.IndexedPortraitTests )")
class Cursor:
    """A single-use state machine. Any bad line makes the invocation unusable."""
    def __init__(self,program):
        self.program=program
        self.lines=0;self.positions=[];self.closed=False;self.error=None
    def reject(self,reason):
        self.error=reason
        raise Rejected(reason)
    def feed(self,raw):
        if self.closed or self.error:self.reject("closed-stream")
        self.lines+=1
        if type(raw)is not str or "\r"in raw or "\n"in raw or "\0"in raw:self.reject("bad-line")
        line=raw.strip(" \t")
        if _FAILURE.search(line):self.reject("native-failure")
        if not _SENSITIVE.search(line):return
        n=len(self.positions)
        if n>=len(self.program):self.reject("after-terminal")
        token=self.program[n]
        if len(line)>256:self.reject("oversized-marker")
        if token.phase==6:
            match=_NATIVE.fullmatch(line)
            if not match or match[1]!=token.text:self.reject("missing-native-pass")
        elif token.text!=line:
            if token.phase==-1:self.reject("native-start-or-order")
            self.reject("wrong-method-step-or-phase")
        self.positions.append(self.lines)
    def state(self):
        n=len(self.positions)
        token=self.program[n-1] if n else None
        return dict(complete=self.closed and self.error is None,reason=self.error,
            methods=sum(e.phase==6 for e in self.program[:n]),seen=n,
            last=None if not token else [token.method,token.step,token.phase],formalEvents=0)
    def finish(self):
        if self.closed or self.error:self.reject("closed-stream")
        if len(self.positions)!=len(self.program):self.reject("truncated")
        self.closed=True
        out=[];step=[]
        for e,line in zip(self.program,self.positions):
            if e.phase==-1:start=line;rows=[]
            elif e.phase==0:opened=line
            elif e.phase==1:ready=line
            elif e.phase in (2,3):step.append(line)
            elif e.phase==4:
                rows.append(step+[line]);step=[]
            elif e.phase==5:end=line
            else:out.append([e.method,start,opened,ready,rows,end,line])
        return out

def _feed(cursor,raw):
    if type(raw)is not bytes or not 0<len(raw)<=LIMIT:cursor.reject("invalid-stream")
    try:text=raw.decode("utf-8-sig","strict")
    except UnicodeDecodeError:cursor.reject("invalid-encoding")
    for chunk in text.splitlines(keepends=True):
        if not chunk.endswith("\n"):cursor.reject("truncated-line")
        cursor.feed(chunk.removesuffix("\n").removesuffix("\r"))
IP1_CONTRACT='2ef032e5aaed26217d4c09e002d50e25180d49abd237629d440f8889837cb6c3'
PROGRAMS={n:tuple(Event(*row) for row in rows) for n,rows in {1: ((7, 0, -1, "Test Case '-[FairiesUITests.IndexedPortraitTests testIndexedEmptySlot]' started."), (7, 0, 0, 'IP1 7 0 0'), (7, 0, 1, 'IP1 7 0 1'), (7, 1, 2, 'IP1 7 1 2'), (7, 1, 3, 'IP1 7 1 3'), (7, 1, 4, 'IP1 7 1 4'), (7, 2, 2, 'IP1 7 2 2'), (7, 2, 3, 'IP1 7 2 3'), (7, 2, 4, 'IP1 7 2 4'), (7, 3, 2, 'IP1 7 3 2'), (7, 3, 3, 'IP1 7 3 3'), (7, 3, 4, 'IP1 7 3 4'), (7, 4, 2, 'IP1 7 4 2'), (7, 4, 3, 'IP1 7 4 3'), (7, 4, 4, 'IP1 7 4 4'), (7, 5, 2, 'IP1 7 5 2'), (7, 5, 3, 'IP1 7 5 3'), (7, 5, 4, 'IP1 7 5 4'), (7, 6, 2, 'IP1 7 6 2'), (7, 6, 3, 'IP1 7 6 3'), (7, 6, 4, 'IP1 7 6 4'), (7, 7, 2, 'IP1 7 7 2'), (7, 7, 3, 'IP1 7 7 3'), (7, 7, 4, 'IP1 7 7 4'), (7, 8, 2, 'IP1 7 8 2'), (7, 8, 3, 'IP1 7 8 3'), (7, 8, 4, 'IP1 7 8 4'), (7, 9, 2, 'IP1 7 9 2'), (7, 9, 3, 'IP1 7 9 3'), (7, 9, 4, 'IP1 7 9 4'), (7, 10, 2, 'IP1 7 10 2'), (7, 10, 3, 'IP1 7 10 3'), (7, 10, 4, 'IP1 7 10 4'), (7, 11, 2, 'IP1 7 11 2'), (7, 11, 3, 'IP1 7 11 3'), (7, 11, 4, 'IP1 7 11 4'), (7, 12, 2, 'IP1 7 12 2'), (7, 12, 3, 'IP1 7 12 3'), (7, 12, 4, 'IP1 7 12 4'), (7, 13, 2, 'IP1 7 13 2'), (7, 13, 3, 'IP1 7 13 3'), (7, 13, 4, 'IP1 7 13 4'), (7, 13, 5, 'IP1 7 13 5'), (7, 13, 6, "Test Case '-[FairiesUITests.IndexedPortraitTests testIndexedEmptySlot]' passed"), (2, 0, -1, "Test Case '-[FairiesUITests.IndexedPortraitTests testIndexedPoses]' started."), (2, 0, 0, 'IP1 2 0 0'), (2, 0, 1, 'IP1 2 0 1'), (2, 1, 2, 'IP1 2 1 2'), (2, 1, 3, 'IP1 2 1 3'), (2, 1, 4, 'IP1 2 1 4'), (2, 2, 2, 'IP1 2 2 2'), (2, 2, 3, 'IP1 2 2 3'), (2, 2, 4, 'IP1 2 2 4'), (2, 3, 2, 'IP1 2 3 2'), (2, 3, 3, 'IP1 2 3 3'), (2, 3, 4, 'IP1 2 3 4'), (2, 4, 2, 'IP1 2 4 2'), (2, 4, 3, 'IP1 2 4 3'), (2, 4, 4, 'IP1 2 4 4'), (2, 5, 2, 'IP1 2 5 2'), (2, 5, 3, 'IP1 2 5 3'), (2, 5, 4, 'IP1 2 5 4'), (2, 6, 2, 'IP1 2 6 2'), (2, 6, 3, 'IP1 2 6 3'), (2, 6, 4, 'IP1 2 6 4'), (2, 7, 2, 'IP1 2 7 2'), (2, 7, 3, 'IP1 2 7 3'), (2, 7, 4, 'IP1 2 7 4'), (2, 8, 2, 'IP1 2 8 2'), (2, 8, 3, 'IP1 2 8 3'), (2, 8, 4, 'IP1 2 8 4'), (2, 9, 2, 'IP1 2 9 2'), (2, 9, 3, 'IP1 2 9 3'), (2, 9, 4, 'IP1 2 9 4'), (2, 10, 2, 'IP1 2 10 2'), (2, 10, 3, 'IP1 2 10 3'), (2, 10, 4, 'IP1 2 10 4'), (2, 11, 2, 'IP1 2 11 2'), (2, 11, 3, 'IP1 2 11 3'), (2, 11, 4, 'IP1 2 11 4'), (2, 12, 2, 'IP1 2 12 2'), (2, 12, 3, 'IP1 2 12 3'), (2, 12, 4, 'IP1 2 12 4'), (2, 13, 2, 'IP1 2 13 2'), (2, 13, 3, 'IP1 2 13 3'), (2, 13, 4, 'IP1 2 13 4'), (2, 14, 2, 'IP1 2 14 2'), (2, 14, 3, 'IP1 2 14 3'), (2, 14, 4, 'IP1 2 14 4'), (2, 15, 2, 'IP1 2 15 2'), (2, 15, 3, 'IP1 2 15 3'), (2, 15, 4, 'IP1 2 15 4'), (2, 16, 2, 'IP1 2 16 2'), (2, 16, 3, 'IP1 2 16 3'), (2, 16, 4, 'IP1 2 16 4'), (2, 17, 2, 'IP1 2 17 2'), (2, 17, 3, 'IP1 2 17 3'), (2, 17, 4, 'IP1 2 17 4'), (2, 18, 2, 'IP1 2 18 2'), (2, 18, 3, 'IP1 2 18 3'), (2, 18, 4, 'IP1 2 18 4'), (2, 19, 2, 'IP1 2 19 2'), (2, 19, 3, 'IP1 2 19 3'), (2, 19, 4, 'IP1 2 19 4'), (2, 20, 2, 'IP1 2 20 2'), (2, 20, 3, 'IP1 2 20 3'), (2, 20, 4, 'IP1 2 20 4'), (2, 21, 2, 'IP1 2 21 2'), (2, 21, 3, 'IP1 2 21 3'), (2, 21, 4, 'IP1 2 21 4'), (2, 22, 2, 'IP1 2 22 2'), (2, 22, 3, 'IP1 2 22 3'), (2, 22, 4, 'IP1 2 22 4'), (2, 23, 2, 'IP1 2 23 2'), (2, 23, 3, 'IP1 2 23 3'), (2, 23, 4, 'IP1 2 23 4'), (2, 23, 5, 'IP1 2 23 5'), (2, 23, 6, "Test Case '-[FairiesUITests.IndexedPortraitTests testIndexedPoses]' passed")), 2: ((8, 0, -1, "Test Case '-[FairiesUITests.IndexedPortraitTests testIndexedExpression00]' started."), (8, 0, 0, 'IP1 8 0 0'), (8, 0, 1, 'IP1 8 0 1'), (8, 1, 2, 'IP1 8 1 2'), (8, 1, 3, 'IP1 8 1 3'), (8, 1, 4, 'IP1 8 1 4'), (8, 2, 2, 'IP1 8 2 2'), (8, 2, 3, 'IP1 8 2 3'), (8, 2, 4, 'IP1 8 2 4'), (8, 3, 2, 'IP1 8 3 2'), (8, 3, 3, 'IP1 8 3 3'), (8, 3, 4, 'IP1 8 3 4'), (8, 4, 2, 'IP1 8 4 2'), (8, 4, 3, 'IP1 8 4 3'), (8, 4, 4, 'IP1 8 4 4'), (8, 5, 2, 'IP1 8 5 2'), (8, 5, 3, 'IP1 8 5 3'), (8, 5, 4, 'IP1 8 5 4'), (8, 6, 2, 'IP1 8 6 2'), (8, 6, 3, 'IP1 8 6 3'), (8, 6, 4, 'IP1 8 6 4'), (8, 7, 4, 'IP1 8 7 4'), (8, 8, 2, 'IP1 8 8 2'), (8, 8, 3, 'IP1 8 8 3'), (8, 8, 4, 'IP1 8 8 4'), (8, 9, 2, 'IP1 8 9 2'), (8, 9, 3, 'IP1 8 9 3'), (8, 9, 4, 'IP1 8 9 4'), (8, 10, 2, 'IP1 8 10 2'), (8, 10, 3, 'IP1 8 10 3'), (8, 10, 4, 'IP1 8 10 4'), (8, 11, 2, 'IP1 8 11 2'), (8, 11, 3, 'IP1 8 11 3'), (8, 11, 4, 'IP1 8 11 4'), (8, 12, 4, 'IP1 8 12 4'), (8, 13, 2, 'IP1 8 13 2'), (8, 13, 3, 'IP1 8 13 3'), (8, 13, 4, 'IP1 8 13 4'), (8, 14, 2, 'IP1 8 14 2'), (8, 14, 3, 'IP1 8 14 3'), (8, 14, 4, 'IP1 8 14 4'), (8, 15, 2, 'IP1 8 15 2'), (8, 15, 3, 'IP1 8 15 3'), (8, 15, 4, 'IP1 8 15 4'), (8, 16, 2, 'IP1 8 16 2'), (8, 16, 3, 'IP1 8 16 3'), (8, 16, 4, 'IP1 8 16 4'), (8, 17, 4, 'IP1 8 17 4'), (8, 18, 2, 'IP1 8 18 2'), (8, 18, 3, 'IP1 8 18 3'), (8, 18, 4, 'IP1 8 18 4'), (8, 19, 2, 'IP1 8 19 2'), (8, 19, 3, 'IP1 8 19 3'), (8, 19, 4, 'IP1 8 19 4'), (8, 20, 2, 'IP1 8 20 2'), (8, 20, 3, 'IP1 8 20 3'), (8, 20, 4, 'IP1 8 20 4'), (8, 21, 2, 'IP1 8 21 2'), (8, 21, 3, 'IP1 8 21 3'), (8, 21, 4, 'IP1 8 21 4'), (8, 22, 4, 'IP1 8 22 4'), (8, 23, 2, 'IP1 8 23 2'), (8, 23, 3, 'IP1 8 23 3'), (8, 23, 4, 'IP1 8 23 4'), (8, 24, 2, 'IP1 8 24 2'), (8, 24, 3, 'IP1 8 24 3'), (8, 24, 4, 'IP1 8 24 4'), (8, 25, 2, 'IP1 8 25 2'), (8, 25, 3, 'IP1 8 25 3'), (8, 25, 4, 'IP1 8 25 4'), (8, 26, 2, 'IP1 8 26 2'), (8, 26, 3, 'IP1 8 26 3'), (8, 26, 4, 'IP1 8 26 4'), (8, 27, 4, 'IP1 8 27 4'), (8, 28, 2, 'IP1 8 28 2'), (8, 28, 3, 'IP1 8 28 3'), (8, 28, 4, 'IP1 8 28 4'), (8, 29, 2, 'IP1 8 29 2'), (8, 29, 3, 'IP1 8 29 3'), (8, 29, 4, 'IP1 8 29 4'), (8, 30, 2, 'IP1 8 30 2'), (8, 30, 3, 'IP1 8 30 3'), (8, 30, 4, 'IP1 8 30 4'), (8, 31, 2, 'IP1 8 31 2'), (8, 31, 3, 'IP1 8 31 3'), (8, 31, 4, 'IP1 8 31 4'), (8, 32, 4, 'IP1 8 32 4'), (8, 33, 2, 'IP1 8 33 2'), (8, 33, 3, 'IP1 8 33 3'), (8, 33, 4, 'IP1 8 33 4'), (8, 34, 2, 'IP1 8 34 2'), (8, 34, 3, 'IP1 8 34 3'), (8, 34, 4, 'IP1 8 34 4'), (8, 35, 2, 'IP1 8 35 2'), (8, 35, 3, 'IP1 8 35 3'), (8, 35, 4, 'IP1 8 35 4'), (8, 36, 2, 'IP1 8 36 2'), (8, 36, 3, 'IP1 8 36 3'), (8, 36, 4, 'IP1 8 36 4'), (8, 37, 4, 'IP1 8 37 4'), (8, 38, 2, 'IP1 8 38 2'), (8, 38, 3, 'IP1 8 38 3'), (8, 38, 4, 'IP1 8 38 4'), (8, 39, 2, 'IP1 8 39 2'), (8, 39, 3, 'IP1 8 39 3'), (8, 39, 4, 'IP1 8 39 4'), (8, 40, 2, 'IP1 8 40 2'), (8, 40, 3, 'IP1 8 40 3'), (8, 40, 4, 'IP1 8 40 4'), (8, 40, 5, 'IP1 8 40 5'), (8, 40, 6, "Test Case '-[FairiesUITests.IndexedPortraitTests testIndexedExpression00]' passed"), (9, 0, -1, "Test Case '-[FairiesUITests.IndexedPortraitTests testIndexedExpression07]' started."), (9, 0, 0, 'IP1 9 0 0'), (9, 0, 1, 'IP1 9 0 1'), (9, 1, 2, 'IP1 9 1 2'), (9, 1, 3, 'IP1 9 1 3'), (9, 1, 4, 'IP1 9 1 4'), (9, 2, 2, 'IP1 9 2 2'), (9, 2, 3, 'IP1 9 2 3'), (9, 2, 4, 'IP1 9 2 4'), (9, 3, 2, 'IP1 9 3 2'), (9, 3, 3, 'IP1 9 3 3'), (9, 3, 4, 'IP1 9 3 4'), (9, 4, 2, 'IP1 9 4 2'), (9, 4, 3, 'IP1 9 4 3'), (9, 4, 4, 'IP1 9 4 4'), (9, 5, 2, 'IP1 9 5 2'), (9, 5, 3, 'IP1 9 5 3'), (9, 5, 4, 'IP1 9 5 4'), (9, 6, 2, 'IP1 9 6 2'), (9, 6, 3, 'IP1 9 6 3'), (9, 6, 4, 'IP1 9 6 4'), (9, 7, 4, 'IP1 9 7 4'), (9, 8, 2, 'IP1 9 8 2'), (9, 8, 3, 'IP1 9 8 3'), (9, 8, 4, 'IP1 9 8 4'), (9, 9, 2, 'IP1 9 9 2'), (9, 9, 3, 'IP1 9 9 3'), (9, 9, 4, 'IP1 9 9 4'), (9, 10, 2, 'IP1 9 10 2'), (9, 10, 3, 'IP1 9 10 3'), (9, 10, 4, 'IP1 9 10 4'), (9, 11, 2, 'IP1 9 11 2'), (9, 11, 3, 'IP1 9 11 3'), (9, 11, 4, 'IP1 9 11 4'), (9, 12, 4, 'IP1 9 12 4'), (9, 13, 2, 'IP1 9 13 2'), (9, 13, 3, 'IP1 9 13 3'), (9, 13, 4, 'IP1 9 13 4'), (9, 14, 2, 'IP1 9 14 2'), (9, 14, 3, 'IP1 9 14 3'), (9, 14, 4, 'IP1 9 14 4'), (9, 15, 2, 'IP1 9 15 2'), (9, 15, 3, 'IP1 9 15 3'), (9, 15, 4, 'IP1 9 15 4'), (9, 16, 2, 'IP1 9 16 2'), (9, 16, 3, 'IP1 9 16 3'), (9, 16, 4, 'IP1 9 16 4'), (9, 17, 4, 'IP1 9 17 4'), (9, 18, 2, 'IP1 9 18 2'), (9, 18, 3, 'IP1 9 18 3'), (9, 18, 4, 'IP1 9 18 4'), (9, 19, 2, 'IP1 9 19 2'), (9, 19, 3, 'IP1 9 19 3'), (9, 19, 4, 'IP1 9 19 4'), (9, 20, 2, 'IP1 9 20 2'), (9, 20, 3, 'IP1 9 20 3'), (9, 20, 4, 'IP1 9 20 4'), (9, 21, 2, 'IP1 9 21 2'), (9, 21, 3, 'IP1 9 21 3'), (9, 21, 4, 'IP1 9 21 4'), (9, 22, 4, 'IP1 9 22 4'), (9, 23, 2, 'IP1 9 23 2'), (9, 23, 3, 'IP1 9 23 3'), (9, 23, 4, 'IP1 9 23 4'), (9, 24, 2, 'IP1 9 24 2'), (9, 24, 3, 'IP1 9 24 3'), (9, 24, 4, 'IP1 9 24 4'), (9, 25, 2, 'IP1 9 25 2'), (9, 25, 3, 'IP1 9 25 3'), (9, 25, 4, 'IP1 9 25 4'), (9, 26, 2, 'IP1 9 26 2'), (9, 26, 3, 'IP1 9 26 3'), (9, 26, 4, 'IP1 9 26 4'), (9, 27, 4, 'IP1 9 27 4'), (9, 28, 2, 'IP1 9 28 2'), (9, 28, 3, 'IP1 9 28 3'), (9, 28, 4, 'IP1 9 28 4'), (9, 29, 2, 'IP1 9 29 2'), (9, 29, 3, 'IP1 9 29 3'), (9, 29, 4, 'IP1 9 29 4'), (9, 30, 2, 'IP1 9 30 2'), (9, 30, 3, 'IP1 9 30 3'), (9, 30, 4, 'IP1 9 30 4'), (9, 31, 2, 'IP1 9 31 2'), (9, 31, 3, 'IP1 9 31 3'), (9, 31, 4, 'IP1 9 31 4'), (9, 32, 4, 'IP1 9 32 4'), (9, 33, 2, 'IP1 9 33 2'), (9, 33, 3, 'IP1 9 33 3'), (9, 33, 4, 'IP1 9 33 4'), (9, 34, 2, 'IP1 9 34 2'), (9, 34, 3, 'IP1 9 34 3'), (9, 34, 4, 'IP1 9 34 4'), (9, 35, 2, 'IP1 9 35 2'), (9, 35, 3, 'IP1 9 35 3'), (9, 35, 4, 'IP1 9 35 4'), (9, 36, 2, 'IP1 9 36 2'), (9, 36, 3, 'IP1 9 36 3'), (9, 36, 4, 'IP1 9 36 4'), (9, 37, 4, 'IP1 9 37 4'), (9, 38, 2, 'IP1 9 38 2'), (9, 38, 3, 'IP1 9 38 3'), (9, 38, 4, 'IP1 9 38 4'), (9, 39, 2, 'IP1 9 39 2'), (9, 39, 3, 'IP1 9 39 3'), (9, 39, 4, 'IP1 9 39 4'), (9, 40, 2, 'IP1 9 40 2'), (9, 40, 3, 'IP1 9 40 3'), (9, 40, 4, 'IP1 9 40 4'), (9, 40, 5, 'IP1 9 40 5'), (9, 40, 6, "Test Case '-[FairiesUITests.IndexedPortraitTests testIndexedExpression07]' passed"), (10, 0, -1, "Test Case '-[FairiesUITests.IndexedPortraitTests testIndexedExpression14]' started."), (10, 0, 0, 'IP1 10 0 0'), (10, 0, 1, 'IP1 10 0 1'), (10, 1, 2, 'IP1 10 1 2'), (10, 1, 3, 'IP1 10 1 3'), (10, 1, 4, 'IP1 10 1 4'), (10, 2, 2, 'IP1 10 2 2'), (10, 2, 3, 'IP1 10 2 3'), (10, 2, 4, 'IP1 10 2 4'), (10, 3, 2, 'IP1 10 3 2'), (10, 3, 3, 'IP1 10 3 3'), (10, 3, 4, 'IP1 10 3 4'), (10, 4, 2, 'IP1 10 4 2'), (10, 4, 3, 'IP1 10 4 3'), (10, 4, 4, 'IP1 10 4 4'), (10, 5, 2, 'IP1 10 5 2'), (10, 5, 3, 'IP1 10 5 3'), (10, 5, 4, 'IP1 10 5 4'), (10, 6, 2, 'IP1 10 6 2'), (10, 6, 3, 'IP1 10 6 3'), (10, 6, 4, 'IP1 10 6 4'), (10, 7, 4, 'IP1 10 7 4'), (10, 8, 2, 'IP1 10 8 2'), (10, 8, 3, 'IP1 10 8 3'), (10, 8, 4, 'IP1 10 8 4'), (10, 9, 2, 'IP1 10 9 2'), (10, 9, 3, 'IP1 10 9 3'), (10, 9, 4, 'IP1 10 9 4'), (10, 10, 2, 'IP1 10 10 2'), (10, 10, 3, 'IP1 10 10 3'), (10, 10, 4, 'IP1 10 10 4'), (10, 11, 2, 'IP1 10 11 2'), (10, 11, 3, 'IP1 10 11 3'), (10, 11, 4, 'IP1 10 11 4'), (10, 12, 4, 'IP1 10 12 4'), (10, 13, 2, 'IP1 10 13 2'), (10, 13, 3, 'IP1 10 13 3'), (10, 13, 4, 'IP1 10 13 4'), (10, 14, 2, 'IP1 10 14 2'), (10, 14, 3, 'IP1 10 14 3'), (10, 14, 4, 'IP1 10 14 4'), (10, 15, 2, 'IP1 10 15 2'), (10, 15, 3, 'IP1 10 15 3'), (10, 15, 4, 'IP1 10 15 4'), (10, 16, 2, 'IP1 10 16 2'), (10, 16, 3, 'IP1 10 16 3'), (10, 16, 4, 'IP1 10 16 4'), (10, 17, 4, 'IP1 10 17 4'), (10, 18, 2, 'IP1 10 18 2'), (10, 18, 3, 'IP1 10 18 3'), (10, 18, 4, 'IP1 10 18 4'), (10, 19, 2, 'IP1 10 19 2'), (10, 19, 3, 'IP1 10 19 3'), (10, 19, 4, 'IP1 10 19 4'), (10, 20, 2, 'IP1 10 20 2'), (10, 20, 3, 'IP1 10 20 3'), (10, 20, 4, 'IP1 10 20 4'), (10, 21, 2, 'IP1 10 21 2'), (10, 21, 3, 'IP1 10 21 3'), (10, 21, 4, 'IP1 10 21 4'), (10, 22, 4, 'IP1 10 22 4'), (10, 23, 2, 'IP1 10 23 2'), (10, 23, 3, 'IP1 10 23 3'), (10, 23, 4, 'IP1 10 23 4'), (10, 24, 2, 'IP1 10 24 2'), (10, 24, 3, 'IP1 10 24 3'), (10, 24, 4, 'IP1 10 24 4'), (10, 25, 2, 'IP1 10 25 2'), (10, 25, 3, 'IP1 10 25 3'), (10, 25, 4, 'IP1 10 25 4'), (10, 26, 2, 'IP1 10 26 2'), (10, 26, 3, 'IP1 10 26 3'), (10, 26, 4, 'IP1 10 26 4'), (10, 27, 4, 'IP1 10 27 4'), (10, 28, 2, 'IP1 10 28 2'), (10, 28, 3, 'IP1 10 28 3'), (10, 28, 4, 'IP1 10 28 4'), (10, 29, 2, 'IP1 10 29 2'), (10, 29, 3, 'IP1 10 29 3'), (10, 29, 4, 'IP1 10 29 4'), (10, 30, 2, 'IP1 10 30 2'), (10, 30, 3, 'IP1 10 30 3'), (10, 30, 4, 'IP1 10 30 4'), (10, 31, 2, 'IP1 10 31 2'), (10, 31, 3, 'IP1 10 31 3'), (10, 31, 4, 'IP1 10 31 4'), (10, 32, 4, 'IP1 10 32 4'), (10, 33, 2, 'IP1 10 33 2'), (10, 33, 3, 'IP1 10 33 3'), (10, 33, 4, 'IP1 10 33 4'), (10, 34, 2, 'IP1 10 34 2'), (10, 34, 3, 'IP1 10 34 3'), (10, 34, 4, 'IP1 10 34 4'), (10, 35, 2, 'IP1 10 35 2'), (10, 35, 3, 'IP1 10 35 3'), (10, 35, 4, 'IP1 10 35 4'), (10, 36, 2, 'IP1 10 36 2'), (10, 36, 3, 'IP1 10 36 3'), (10, 36, 4, 'IP1 10 36 4'), (10, 37, 4, 'IP1 10 37 4'), (10, 38, 2, 'IP1 10 38 2'), (10, 38, 3, 'IP1 10 38 3'), (10, 38, 4, 'IP1 10 38 4'), (10, 39, 2, 'IP1 10 39 2'), (10, 39, 3, 'IP1 10 39 3'), (10, 39, 4, 'IP1 10 39 4'), (10, 40, 2, 'IP1 10 40 2'), (10, 40, 3, 'IP1 10 40 3'), (10, 40, 4, 'IP1 10 40 4'), (10, 40, 5, 'IP1 10 40 5'), (10, 40, 6, "Test Case '-[FairiesUITests.IndexedPortraitTests testIndexedExpression14]' passed")), 3: ((11, 0, -1, "Test Case '-[FairiesUITests.IndexedPortraitTests testIndexedExpression21]' started."), (11, 0, 0, 'IP1 11 0 0'), (11, 0, 1, 'IP1 11 0 1'), (11, 1, 2, 'IP1 11 1 2'), (11, 1, 3, 'IP1 11 1 3'), (11, 1, 4, 'IP1 11 1 4'), (11, 2, 2, 'IP1 11 2 2'), (11, 2, 3, 'IP1 11 2 3'), (11, 2, 4, 'IP1 11 2 4'), (11, 3, 2, 'IP1 11 3 2'), (11, 3, 3, 'IP1 11 3 3'), (11, 3, 4, 'IP1 11 3 4'), (11, 4, 2, 'IP1 11 4 2'), (11, 4, 3, 'IP1 11 4 3'), (11, 4, 4, 'IP1 11 4 4'), (11, 5, 2, 'IP1 11 5 2'), (11, 5, 3, 'IP1 11 5 3'), (11, 5, 4, 'IP1 11 5 4'), (11, 6, 2, 'IP1 11 6 2'), (11, 6, 3, 'IP1 11 6 3'), (11, 6, 4, 'IP1 11 6 4'), (11, 7, 4, 'IP1 11 7 4'), (11, 8, 2, 'IP1 11 8 2'), (11, 8, 3, 'IP1 11 8 3'), (11, 8, 4, 'IP1 11 8 4'), (11, 9, 2, 'IP1 11 9 2'), (11, 9, 3, 'IP1 11 9 3'), (11, 9, 4, 'IP1 11 9 4'), (11, 10, 2, 'IP1 11 10 2'), (11, 10, 3, 'IP1 11 10 3'), (11, 10, 4, 'IP1 11 10 4'), (11, 11, 2, 'IP1 11 11 2'), (11, 11, 3, 'IP1 11 11 3'), (11, 11, 4, 'IP1 11 11 4'), (11, 12, 4, 'IP1 11 12 4'), (11, 13, 2, 'IP1 11 13 2'), (11, 13, 3, 'IP1 11 13 3'), (11, 13, 4, 'IP1 11 13 4'), (11, 14, 2, 'IP1 11 14 2'), (11, 14, 3, 'IP1 11 14 3'), (11, 14, 4, 'IP1 11 14 4'), (11, 15, 2, 'IP1 11 15 2'), (11, 15, 3, 'IP1 11 15 3'), (11, 15, 4, 'IP1 11 15 4'), (11, 16, 2, 'IP1 11 16 2'), (11, 16, 3, 'IP1 11 16 3'), (11, 16, 4, 'IP1 11 16 4'), (11, 17, 4, 'IP1 11 17 4'), (11, 18, 2, 'IP1 11 18 2'), (11, 18, 3, 'IP1 11 18 3'), (11, 18, 4, 'IP1 11 18 4'), (11, 19, 2, 'IP1 11 19 2'), (11, 19, 3, 'IP1 11 19 3'), (11, 19, 4, 'IP1 11 19 4'), (11, 20, 2, 'IP1 11 20 2'), (11, 20, 3, 'IP1 11 20 3'), (11, 20, 4, 'IP1 11 20 4'), (11, 21, 2, 'IP1 11 21 2'), (11, 21, 3, 'IP1 11 21 3'), (11, 21, 4, 'IP1 11 21 4'), (11, 22, 4, 'IP1 11 22 4'), (11, 23, 2, 'IP1 11 23 2'), (11, 23, 3, 'IP1 11 23 3'), (11, 23, 4, 'IP1 11 23 4'), (11, 24, 2, 'IP1 11 24 2'), (11, 24, 3, 'IP1 11 24 3'), (11, 24, 4, 'IP1 11 24 4'), (11, 25, 2, 'IP1 11 25 2'), (11, 25, 3, 'IP1 11 25 3'), (11, 25, 4, 'IP1 11 25 4'), (11, 26, 2, 'IP1 11 26 2'), (11, 26, 3, 'IP1 11 26 3'), (11, 26, 4, 'IP1 11 26 4'), (11, 27, 4, 'IP1 11 27 4'), (11, 28, 2, 'IP1 11 28 2'), (11, 28, 3, 'IP1 11 28 3'), (11, 28, 4, 'IP1 11 28 4'), (11, 29, 2, 'IP1 11 29 2'), (11, 29, 3, 'IP1 11 29 3'), (11, 29, 4, 'IP1 11 29 4'), (11, 30, 2, 'IP1 11 30 2'), (11, 30, 3, 'IP1 11 30 3'), (11, 30, 4, 'IP1 11 30 4'), (11, 31, 2, 'IP1 11 31 2'), (11, 31, 3, 'IP1 11 31 3'), (11, 31, 4, 'IP1 11 31 4'), (11, 32, 4, 'IP1 11 32 4'), (11, 33, 2, 'IP1 11 33 2'), (11, 33, 3, 'IP1 11 33 3'), (11, 33, 4, 'IP1 11 33 4'), (11, 34, 2, 'IP1 11 34 2'), (11, 34, 3, 'IP1 11 34 3'), (11, 34, 4, 'IP1 11 34 4'), (11, 35, 2, 'IP1 11 35 2'), (11, 35, 3, 'IP1 11 35 3'), (11, 35, 4, 'IP1 11 35 4'), (11, 36, 2, 'IP1 11 36 2'), (11, 36, 3, 'IP1 11 36 3'), (11, 36, 4, 'IP1 11 36 4'), (11, 37, 4, 'IP1 11 37 4'), (11, 38, 2, 'IP1 11 38 2'), (11, 38, 3, 'IP1 11 38 3'), (11, 38, 4, 'IP1 11 38 4'), (11, 39, 2, 'IP1 11 39 2'), (11, 39, 3, 'IP1 11 39 3'), (11, 39, 4, 'IP1 11 39 4'), (11, 40, 2, 'IP1 11 40 2'), (11, 40, 3, 'IP1 11 40 3'), (11, 40, 4, 'IP1 11 40 4'), (11, 40, 5, 'IP1 11 40 5'), (11, 40, 6, "Test Case '-[FairiesUITests.IndexedPortraitTests testIndexedExpression21]' passed"), (12, 0, -1, "Test Case '-[FairiesUITests.IndexedPortraitTests testIndexedExpression28]' started."), (12, 0, 0, 'IP1 12 0 0'), (12, 0, 1, 'IP1 12 0 1'), (12, 1, 2, 'IP1 12 1 2'), (12, 1, 3, 'IP1 12 1 3'), (12, 1, 4, 'IP1 12 1 4'), (12, 2, 2, 'IP1 12 2 2'), (12, 2, 3, 'IP1 12 2 3'), (12, 2, 4, 'IP1 12 2 4'), (12, 3, 2, 'IP1 12 3 2'), (12, 3, 3, 'IP1 12 3 3'), (12, 3, 4, 'IP1 12 3 4'), (12, 4, 2, 'IP1 12 4 2'), (12, 4, 3, 'IP1 12 4 3'), (12, 4, 4, 'IP1 12 4 4'), (12, 5, 2, 'IP1 12 5 2'), (12, 5, 3, 'IP1 12 5 3'), (12, 5, 4, 'IP1 12 5 4'), (12, 6, 2, 'IP1 12 6 2'), (12, 6, 3, 'IP1 12 6 3'), (12, 6, 4, 'IP1 12 6 4'), (12, 7, 2, 'IP1 12 7 2'), (12, 7, 3, 'IP1 12 7 3'), (12, 7, 4, 'IP1 12 7 4'), (12, 8, 2, 'IP1 12 8 2'), (12, 8, 3, 'IP1 12 8 3'), (12, 8, 4, 'IP1 12 8 4'), (12, 9, 4, 'IP1 12 9 4'), (12, 10, 2, 'IP1 12 10 2'), (12, 10, 3, 'IP1 12 10 3'), (12, 10, 4, 'IP1 12 10 4'), (12, 11, 2, 'IP1 12 11 2'), (12, 11, 3, 'IP1 12 11 3'), (12, 11, 4, 'IP1 12 11 4'), (12, 12, 2, 'IP1 12 12 2'), (12, 12, 3, 'IP1 12 12 3'), (12, 12, 4, 'IP1 12 12 4'), (12, 13, 2, 'IP1 12 13 2'), (12, 13, 3, 'IP1 12 13 3'), (12, 13, 4, 'IP1 12 13 4'), (12, 14, 2, 'IP1 12 14 2'), (12, 14, 3, 'IP1 12 14 3'), (12, 14, 4, 'IP1 12 14 4'), (12, 15, 4, 'IP1 12 15 4'), (12, 16, 2, 'IP1 12 16 2'), (12, 16, 3, 'IP1 12 16 3'), (12, 16, 4, 'IP1 12 16 4'), (12, 17, 2, 'IP1 12 17 2'), (12, 17, 3, 'IP1 12 17 3'), (12, 17, 4, 'IP1 12 17 4'), (12, 18, 2, 'IP1 12 18 2'), (12, 18, 3, 'IP1 12 18 3'), (12, 18, 4, 'IP1 12 18 4'), (12, 19, 2, 'IP1 12 19 2'), (12, 19, 3, 'IP1 12 19 3'), (12, 19, 4, 'IP1 12 19 4'), (12, 20, 2, 'IP1 12 20 2'), (12, 20, 3, 'IP1 12 20 3'), (12, 20, 4, 'IP1 12 20 4'), (12, 21, 4, 'IP1 12 21 4'), (12, 22, 2, 'IP1 12 22 2'), (12, 22, 3, 'IP1 12 22 3'), (12, 22, 4, 'IP1 12 22 4'), (12, 23, 2, 'IP1 12 23 2'), (12, 23, 3, 'IP1 12 23 3'), (12, 23, 4, 'IP1 12 23 4'), (12, 24, 2, 'IP1 12 24 2'), (12, 24, 3, 'IP1 12 24 3'), (12, 24, 4, 'IP1 12 24 4'), (12, 25, 2, 'IP1 12 25 2'), (12, 25, 3, 'IP1 12 25 3'), (12, 25, 4, 'IP1 12 25 4'), (12, 26, 2, 'IP1 12 26 2'), (12, 26, 3, 'IP1 12 26 3'), (12, 26, 4, 'IP1 12 26 4'), (12, 27, 4, 'IP1 12 27 4'), (12, 28, 2, 'IP1 12 28 2'), (12, 28, 3, 'IP1 12 28 3'), (12, 28, 4, 'IP1 12 28 4'), (12, 29, 2, 'IP1 12 29 2'), (12, 29, 3, 'IP1 12 29 3'), (12, 29, 4, 'IP1 12 29 4'), (12, 30, 2, 'IP1 12 30 2'), (12, 30, 3, 'IP1 12 30 3'), (12, 30, 4, 'IP1 12 30 4'), (12, 31, 2, 'IP1 12 31 2'), (12, 31, 3, 'IP1 12 31 3'), (12, 31, 4, 'IP1 12 31 4'), (12, 32, 2, 'IP1 12 32 2'), (12, 32, 3, 'IP1 12 32 3'), (12, 32, 4, 'IP1 12 32 4'), (12, 33, 4, 'IP1 12 33 4'), (12, 34, 2, 'IP1 12 34 2'), (12, 34, 3, 'IP1 12 34 3'), (12, 34, 4, 'IP1 12 34 4'), (12, 35, 2, 'IP1 12 35 2'), (12, 35, 3, 'IP1 12 35 3'), (12, 35, 4, 'IP1 12 35 4'), (12, 36, 2, 'IP1 12 36 2'), (12, 36, 3, 'IP1 12 36 3'), (12, 36, 4, 'IP1 12 36 4'), (12, 37, 2, 'IP1 12 37 2'), (12, 37, 3, 'IP1 12 37 3'), (12, 37, 4, 'IP1 12 37 4'), (12, 38, 2, 'IP1 12 38 2'), (12, 38, 3, 'IP1 12 38 3'), (12, 38, 4, 'IP1 12 38 4'), (12, 39, 4, 'IP1 12 39 4'), (12, 40, 2, 'IP1 12 40 2'), (12, 40, 3, 'IP1 12 40 3'), (12, 40, 4, 'IP1 12 40 4'), (12, 41, 2, 'IP1 12 41 2'), (12, 41, 3, 'IP1 12 41 3'), (12, 41, 4, 'IP1 12 41 4'), (12, 42, 2, 'IP1 12 42 2'), (12, 42, 3, 'IP1 12 42 3'), (12, 42, 4, 'IP1 12 42 4'), (12, 43, 2, 'IP1 12 43 2'), (12, 43, 3, 'IP1 12 43 3'), (12, 43, 4, 'IP1 12 43 4'), (12, 44, 2, 'IP1 12 44 2'), (12, 44, 3, 'IP1 12 44 3'), (12, 44, 4, 'IP1 12 44 4'), (12, 45, 4, 'IP1 12 45 4'), (12, 46, 2, 'IP1 12 46 2'), (12, 46, 3, 'IP1 12 46 3'), (12, 46, 4, 'IP1 12 46 4'), (12, 47, 2, 'IP1 12 47 2'), (12, 47, 3, 'IP1 12 47 3'), (12, 47, 4, 'IP1 12 47 4'), (12, 48, 2, 'IP1 12 48 2'), (12, 48, 3, 'IP1 12 48 3'), (12, 48, 4, 'IP1 12 48 4'), (12, 48, 5, 'IP1 12 48 5'), (12, 48, 6, "Test Case '-[FairiesUITests.IndexedPortraitTests testIndexedExpression28]' passed"), (13, 0, -1, "Test Case '-[FairiesUITests.IndexedPortraitTests testIndexedExpression35]' started."), (13, 0, 0, 'IP1 13 0 0'), (13, 0, 1, 'IP1 13 0 1'), (13, 1, 2, 'IP1 13 1 2'), (13, 1, 3, 'IP1 13 1 3'), (13, 1, 4, 'IP1 13 1 4'), (13, 2, 2, 'IP1 13 2 2'), (13, 2, 3, 'IP1 13 2 3'), (13, 2, 4, 'IP1 13 2 4'), (13, 3, 2, 'IP1 13 3 2'), (13, 3, 3, 'IP1 13 3 3'), (13, 3, 4, 'IP1 13 3 4'), (13, 4, 2, 'IP1 13 4 2'), (13, 4, 3, 'IP1 13 4 3'), (13, 4, 4, 'IP1 13 4 4'), (13, 5, 2, 'IP1 13 5 2'), (13, 5, 3, 'IP1 13 5 3'), (13, 5, 4, 'IP1 13 5 4'), (13, 6, 2, 'IP1 13 6 2'), (13, 6, 3, 'IP1 13 6 3'), (13, 6, 4, 'IP1 13 6 4'), (13, 7, 2, 'IP1 13 7 2'), (13, 7, 3, 'IP1 13 7 3'), (13, 7, 4, 'IP1 13 7 4'), (13, 8, 2, 'IP1 13 8 2'), (13, 8, 3, 'IP1 13 8 3'), (13, 8, 4, 'IP1 13 8 4'), (13, 9, 4, 'IP1 13 9 4'), (13, 10, 2, 'IP1 13 10 2'), (13, 10, 3, 'IP1 13 10 3'), (13, 10, 4, 'IP1 13 10 4'), (13, 11, 2, 'IP1 13 11 2'), (13, 11, 3, 'IP1 13 11 3'), (13, 11, 4, 'IP1 13 11 4'), (13, 12, 2, 'IP1 13 12 2'), (13, 12, 3, 'IP1 13 12 3'), (13, 12, 4, 'IP1 13 12 4'), (13, 13, 2, 'IP1 13 13 2'), (13, 13, 3, 'IP1 13 13 3'), (13, 13, 4, 'IP1 13 13 4'), (13, 14, 2, 'IP1 13 14 2'), (13, 14, 3, 'IP1 13 14 3'), (13, 14, 4, 'IP1 13 14 4'), (13, 15, 4, 'IP1 13 15 4'), (13, 16, 2, 'IP1 13 16 2'), (13, 16, 3, 'IP1 13 16 3'), (13, 16, 4, 'IP1 13 16 4'), (13, 17, 2, 'IP1 13 17 2'), (13, 17, 3, 'IP1 13 17 3'), (13, 17, 4, 'IP1 13 17 4'), (13, 18, 2, 'IP1 13 18 2'), (13, 18, 3, 'IP1 13 18 3'), (13, 18, 4, 'IP1 13 18 4'), (13, 19, 2, 'IP1 13 19 2'), (13, 19, 3, 'IP1 13 19 3'), (13, 19, 4, 'IP1 13 19 4'), (13, 20, 2, 'IP1 13 20 2'), (13, 20, 3, 'IP1 13 20 3'), (13, 20, 4, 'IP1 13 20 4'), (13, 21, 4, 'IP1 13 21 4'), (13, 22, 2, 'IP1 13 22 2'), (13, 22, 3, 'IP1 13 22 3'), (13, 22, 4, 'IP1 13 22 4'), (13, 23, 2, 'IP1 13 23 2'), (13, 23, 3, 'IP1 13 23 3'), (13, 23, 4, 'IP1 13 23 4'), (13, 24, 2, 'IP1 13 24 2'), (13, 24, 3, 'IP1 13 24 3'), (13, 24, 4, 'IP1 13 24 4'), (13, 25, 2, 'IP1 13 25 2'), (13, 25, 3, 'IP1 13 25 3'), (13, 25, 4, 'IP1 13 25 4'), (13, 26, 2, 'IP1 13 26 2'), (13, 26, 3, 'IP1 13 26 3'), (13, 26, 4, 'IP1 13 26 4'), (13, 27, 4, 'IP1 13 27 4'), (13, 28, 2, 'IP1 13 28 2'), (13, 28, 3, 'IP1 13 28 3'), (13, 28, 4, 'IP1 13 28 4'), (13, 29, 2, 'IP1 13 29 2'), (13, 29, 3, 'IP1 13 29 3'), (13, 29, 4, 'IP1 13 29 4'), (13, 30, 2, 'IP1 13 30 2'), (13, 30, 3, 'IP1 13 30 3'), (13, 30, 4, 'IP1 13 30 4'), (13, 31, 2, 'IP1 13 31 2'), (13, 31, 3, 'IP1 13 31 3'), (13, 31, 4, 'IP1 13 31 4'), (13, 32, 2, 'IP1 13 32 2'), (13, 32, 3, 'IP1 13 32 3'), (13, 32, 4, 'IP1 13 32 4'), (13, 33, 4, 'IP1 13 33 4'), (13, 34, 2, 'IP1 13 34 2'), (13, 34, 3, 'IP1 13 34 3'), (13, 34, 4, 'IP1 13 34 4'), (13, 35, 2, 'IP1 13 35 2'), (13, 35, 3, 'IP1 13 35 3'), (13, 35, 4, 'IP1 13 35 4'), (13, 36, 2, 'IP1 13 36 2'), (13, 36, 3, 'IP1 13 36 3'), (13, 36, 4, 'IP1 13 36 4'), (13, 37, 2, 'IP1 13 37 2'), (13, 37, 3, 'IP1 13 37 3'), (13, 37, 4, 'IP1 13 37 4'), (13, 38, 2, 'IP1 13 38 2'), (13, 38, 3, 'IP1 13 38 3'), (13, 38, 4, 'IP1 13 38 4'), (13, 39, 4, 'IP1 13 39 4'), (13, 40, 2, 'IP1 13 40 2'), (13, 40, 3, 'IP1 13 40 3'), (13, 40, 4, 'IP1 13 40 4'), (13, 41, 2, 'IP1 13 41 2'), (13, 41, 3, 'IP1 13 41 3'), (13, 41, 4, 'IP1 13 41 4'), (13, 42, 2, 'IP1 13 42 2'), (13, 42, 3, 'IP1 13 42 3'), (13, 42, 4, 'IP1 13 42 4'), (13, 43, 2, 'IP1 13 43 2'), (13, 43, 3, 'IP1 13 43 3'), (13, 43, 4, 'IP1 13 43 4'), (13, 44, 2, 'IP1 13 44 2'), (13, 44, 3, 'IP1 13 44 3'), (13, 44, 4, 'IP1 13 44 4'), (13, 45, 4, 'IP1 13 45 4'), (13, 46, 2, 'IP1 13 46 2'), (13, 46, 3, 'IP1 13 46 3'), (13, 46, 4, 'IP1 13 46 4'), (13, 47, 2, 'IP1 13 47 2'), (13, 47, 3, 'IP1 13 47 3'), (13, 47, 4, 'IP1 13 47 4'), (13, 48, 2, 'IP1 13 48 2'), (13, 48, 3, 'IP1 13 48 3'), (13, 48, 4, 'IP1 13 48 4'), (13, 48, 5, 'IP1 13 48 5'), (13, 48, 6, "Test Case '-[FairiesUITests.IndexedPortraitTests testIndexedExpression35]' passed"))}.items()}

def ip1_observe(payload,expected,meta):
    raw=payload.decode("utf8","replace")
    for sample in raw.splitlines():
        if re.fullmatch(r"ROOM view [0-9]{1,2},[01],[0-9]{1,2},[0-9]{1,2}(?:,[0-4]){12}",sample.strip()):
            print(sample.strip(),flush=True)
    for line in raw.splitlines():
        if re.fullmatch(r"ROOM numeric [01](?:,\d{1,4}){7}",line.strip()):
            print(line.strip(),flush=True)
    cursor=Cursor(expected)
    try:
        _feed(cursor,payload)
        cursor.finish()
    except Rejected:
        pass
    record=dict(meta,output=digest(payload),**cursor.state())
    print("Portrait phase",json.dumps(record,sort_keys=True,separators=(",",":")),flush=True)
    return cursor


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


def run(family):
    need(family in ('iPhone', 'iPad') and family in MODELS and platform.system()=="Darwin" and os.environ.get("GITHUB_ACTIONS")=="true"
         and os.environ.get("GITHUB_EVENT_NAME")=="push" and os.environ.get("GITHUB_REF")==BRANCH,
         "only the isolated macOS simulator branch may execute")
    stamp=verify(ROOT)
    check_context()
    deadline=time.monotonic()+20340
    xcodes=[(tuple(map(int,re.findall(r"\d+",p.name))),p/"Contents/Developer")
            for p in Path("/Applications").glob("Xcode_26*.app")
            if "beta" not in p.name.lower() and (p/"Contents/Developer").is_dir()]
    need(xcodes,"stable Xcode 26 unavailable")
    os.environ["DEVELOPER_DIR"]=str(max(xcodes)[1])
    def read(*args,timeout=125):
        return subprocess.check_output(args,cwd=ROOT,text=True,timeout=timeout).strip()
    def sim(*args,timeout=125):
        return read("xcrun","simctl",*args,timeout=timeout)
    print("Fixture",stamp,read("xcodebuild","-version"),flush=True)
    def component(*args,timeout):
        reply=subprocess.run(args,cwd=ROOT,stdin=subprocess.DEVNULL,stdout=subprocess.PIPE,
                             stderr=subprocess.STDOUT,text=True,errors="replace",timeout=timeout)
        return reply.returncode,reply.stdout
    installed=require_metal(component)
    print("Metal compiler ready", "after setup" if installed else "preinstalled", flush=True)
    before=available_devices(sim)
    title,device_type,runtime=select_hardware(before,family)
    print("Using",title,runtime,flush=True)
    tag="Temporary-portrait-"+str(uuid.uuid4())
    device=str(uuid.UUID(sim("create",tag,device_type,runtime))).upper()
    need(all(row["udid"].upper()!=device for rows in before["devices"].values() for row in rows),
         "simulator was already present")
    check_created(sim,device,tag,device_type,runtime)
    boot_requested=False
    try:
        with TemporaryDirectory(prefix="neutral-xc-") as temp:
            scratch=Path(temp).resolve()
            plan=compile_tests(device,scratch)
            boot_requested=True
            sim("bootstatus",device,"-b",timeout=600)
            executed=[]
            for group in GROUPS:
                executed.extend(run_group(family,device,tag,device_type,runtime,scratch,read,sim,stamp,plan,group,deadline))
            need(tuple(executed)==TESTS,"incomplete portrait expansion")
            print(json.dumps({"family":family,"model":title,"runtime":runtime,
                              "fixtureSHA256":stamp,"tests":executed},sort_keys=True),flush=True)
    finally:
        try:
            if boot_requested:
                sim("shutdown",device,timeout=90)
        finally:
            sim("delete",device,timeout=90)


if __name__=="__main__":
    need(len(sys.argv)==2,"supply iPhone or iPad")
    run(sys.argv[1])
