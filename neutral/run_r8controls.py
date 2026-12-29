"""Isolated r8controls simulator tests. No device build, export, uploads or credentials."""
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
BRANCH="refs/heads/ci/engine-r8controls-retry-139"
WORKFLOW=".github/workflows/r8controls.yml"
MANIFEST="r8controls-files.json"
MODELS={"iPhone": ("iPhone 17 Pro",),
        "iPad": ("iPad Pro 11-inch (M5)","iPad Pro 11-inch (M4)",
                 "iPad Pro 13-inch (M5)","iPad Pro 13-inch (M4)")}
TESTS=('testInactiveFontPickerThenTextIntervalSurvivesRestart', 'testManualFrameStepWrapAndHintAfterReactivation', 'testHelpOverlayPlacementAfterSuspensionThenRewind', 'testSystemDeviceSwitchesReloadAndSearchKeepsSubmit', 'testMemoryFrameReturnsWithoutSlotWrite', 'testInsertLayeredEscapeKeepsTab', 'testStorageCancelInMemory', 'testManagementReadSettingsInMemory', 'testNativeInputMappingsRoundTripAndAppReset')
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


SCOPES={'iPhone': ['testSystemDeviceSwitchesReloadAndSearchKeepsSubmit', 'testNativeInputMappingsRoundTripAndAppReset'], 'iPad': ['testSystemDeviceSwitchesReloadAndSearchKeepsSubmit', 'testNativeInputMappingsRoundTripAndAppReset']}
ACTIVE_FAMILY=None

def chosen():
    methods=SCOPES[ACTIVE_FAMILY]
    need(0<len(methods)==len(set(methods)) and set(methods)<=set(TESTS),"invalid focused test selection")
    return methods

def ordinals():
    return {TESTS.index(name)+1 for name in chosen()}

def verify(root):
    found=inventory(root)
    listed=json.loads((root/MANIFEST).read_bytes())
    need(found==listed["files"] and listed["tests"]==list(TESTS) and listed["selected"]==SCOPES,"stale simulator inventory")
    names=[p for p in found if p.startswith(".github/")]
    need(names==[WORKFLOW],"unexpected second workflow")
    need([p for p in found if p.startswith("Tests/")]==[UI_FILE],"unexpected test target")
    need([p for p in found if p.startswith("Content/")]==["Content/README.txt"],"unexpected content")
    need(found.get("Sources/HalfRows.h")=="707d712b80f3fcd7539aa5c6ebc5db9717c42d9faabc6316902590579e6311e2","native header changed")
    need(all(found.get(path)==pin for path,pin in LOCALE_HASHES.items()),"changed or missing language resources")
    need(all(name in LOCALE_HASHES or name in {"Sources/HalfRows.h","run_r8controls.py","Info.plist",WORKFLOW,UI_FILE,"Content/README.txt",
                      "Assets.xcassets/Contents.json","Assets.xcassets/AppIcon.appiconset/Contents.json",
                      "Assets.xcassets/AppIcon.appiconset/Icon.png","Settings.bundle/Root.plist",
                      "Fairies.xcodeproj/project.pbxproj","Fairies.xcodeproj/xcshareddata/xcschemes/Fairies.xcscheme",
                      "Fairies.xcodeproj/xcshareddata/xcschemes/FairiesChecks.xcscheme"}
             or re.fullmatch(r"Sources/[A-Za-z0-9_]+\.(?:swift|metal)",name) for name in found),"unexpected file")
    pins={
        ".github/workflows/r8controls.yml": "36482db4f053da452cfafc1cb65e858b8ee1d4c006c4044b9449d9ca05d040e5",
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
        "Sources/AudioRack.swift": "e70e8821ac0cb6f16d241de8c53c12cb2bce901e17a2c43c29c88696641d1c71",
        "Sources/AutomaticMeter.swift": "81276e9f86a94cb469d7f44670a4919ec9a522d1d9183c8a3e5640bb8fa0f99d",
        "Sources/CanvasGPU.metal": "f846fd3835732995b9713e566fc11e2571ec0191ceeae54ad785c99871a9c38c",
        "Sources/ClassicCover.swift": "214358f19e5a0c172767f5222a3dde0007cdeca8254075a043b9bedb474c5315",
        "Sources/ClassicFiles.swift": "eebfe437cb05c5c5908f96b8b5634299f9fad496511e6bdd288842d74dbec30e",
        "Sources/ClassicReader.swift": "e8aace77506eb1ac7d54673ad2a987633ee12467ca266910c9934525d9835e6c",
        "Sources/ClassicSkin.swift": "91dd50b06e39a1b1b90780d62334387f0ea48557982eb0b785671dd769cfacd5",
        "Sources/CloudSaveLedger.swift": "2b43f446b3efd61245dc042f61b1a8836e55f73ffa678af25e4836fcda122eb8",
        "Sources/CloudSaves.swift": "0af6334b2db0bf4bd23647c8e9547bc24ea2f19c5afac1f8a8dd28be82f61119",
        "Sources/Demo.swift": "54481c5acae8f21b71d7d8af978ba717a84bf0feac364e6c10015c68a90f26ca",
        "Sources/ExportGrid.swift": "03933d536501a95761343e35d4dc6d6b943977dc961875a2dbad83f2a7e7fc83",
        "Sources/FairiesApp.swift": "99c15ab2eb38dbe6d02cbfff52d5723fe274ea371005de36b22f8e25fb62a225",
        "Sources/FilmPlayer.swift": "28e8bb9152e836c2e800b07c0cde091c9d62817e1cd2e000603e621d6b5cc33f",
        "Sources/HalfRows.h": "707d712b80f3fcd7539aa5c6ebc5db9717c42d9faabc6316902590579e6311e2",
        "Sources/IllustratedPage.swift": "3c803877c1ac2ef9d04e3b7cc2ab3a136e614a151db13b41b121170aacfc6d7e",
        "Sources/InterfaceText.swift": "903b111a956cf1eb03f46dc71b14e9aac3d4452ddd64881d292cc76bfff43afd",
        "Sources/Library.swift": "4a7c81d88ab03698023a47a9b608a3bf9a32bbc89f8e7ac84757bf4e9be6bb37",
        "Sources/LiveVoiceOutput.swift": "e7eb49b695fe826abfab5a48ab50177d5525d5ab7f6d53dbbd279d96439b7752",
        "Sources/MediaPaths.swift": "22f6a130f091174bcbe167e1ae2b26ba4d582831e6871a7b86204ef61c4d71d6",
        "Sources/MediaStage.swift": "f87e878fa6c4c1a780ea8bb926e0ce861d3a0c5daf23e1af54e1eef113fa15b8",
        "Sources/MediaVolumeFeedback.swift": "8b8e666fe746c32d4192cd43e9a9bc21b5f89e59d926acb21e9d72b3f721426e",
        "Sources/MenuWorkarea.swift": "589bca1f02c4b7b966c05605a7b21a78568875a01f732fd88583575d9fb9c84f",
        "Sources/MetalStage.swift": "3a3708fbf281eee9701fb7d1a7d18cdd594e83d4009d588ac27e2ce7a773c880",
        "Sources/Narration.swift": "1e8b139c378bc1e5b034fcbd1574df264882584813e06849a31bf4bd5c034bde",
        "Sources/OriginalControls.swift": "c747be8887e2062b2cffee537c6eff5744b3f9b8f180b80306803c9e7d2e9469",
        "Sources/OriginalExtras.swift": "b2ad5218a6e74960e05ee53ca6a5297896bcbc2c1d68a9c7486528dc45dd0b49",
        "Sources/OriginalPanels.swift": "1b6d32cfd047b89eb5cb30e76357de99c390c2c2003e24b30318536410acc664",
        "Sources/OriginalSettings.swift": "8b01d61a73049b4871272833108ac556cac4d939049c2099b39979a3246dfa73",
        "Sources/OutsideControls.swift": "85037de38affd01505a74649ef1af33d8b349575c64e2db078dabd27ac74b4bf",
        "Sources/PacGraphic.swift": "fe691e03e704dad8b674d4b8eedfd413e5ca94798f8cef119e0e501d4c178e0a",
        "Sources/PackInstaller.swift": "ad7cbf6f56393123da4394ae6c13b378bdf5ccd68af5d24e274f7acd45cdb47b",
        "Sources/PortraitRoom.swift": "75d58e29d16a8b664917f20869f3ec229515a47271142c5355fbfa96240b832b",
        "Sources/Preferences.swift": "31a8496bb25e88128ca3118d8ddbfa4c371c723b91a2a1af5b3ebceef850561a",
        "Sources/ProfileDocuments.swift": "709b5986cd3bc246ee9935b7fa6460b8602059453ca0147346d665bf80019c3b",
        "Sources/ProfileStore.swift": "43a2633840d5b1ad418405ff93932d151071558b034063a74d0e965fa4e8bb75",
        "Sources/ProgressJournal.swift": "cad7e45b98007647d02c298047fff83b03055db6ebc01584b0ec29750408b1cf",
        "Sources/ReaderCore.swift": "62ad77611dbe7e251375d9e34a61a6314aeb9501eacfef8f0e3f3c7642d8595c",
        "Sources/ReaderInput.swift": "f9e44294cf39cee0c30af5d034543b55c31b5f9d4e44f1c3de2c51f785903ecc",
        "Sources/Reading.swift": "6c397d31bf5e5d76c070410dac1ce8ac91b8b7b326a6aa81e2ebbbcdaed212d2",
        "Sources/RenderBudget.swift": "1b4d01a4532c0f4f0003f2a4330a6a959eed25e7b8faac251eb3df14e4bf37ab",
        "Sources/RenderCore.swift": "00732aa115c9ed6555fa7ef1282bcac2620baae5cbfe555ac481ab7831f1d76e",
        "Sources/SaveBank.swift": "cc4276072c42e8034b8fa65c50ece0d155cbe8758a1a02965ad78a566c225669",
        "Sources/SaveTransfer.swift": "d69c97231056d58db3da4ad6af8e04e74ca90e9fdf944d82798ddf66bf046660",
        "Sources/SceneExport.swift": "e4b3c5c9c359dc94fef695dd0cf6e3add4f400f8c9baba4b357b343cba41c2db",
        "Sources/Settings.swift": "89d674553aa3e01a0a273bb395b84ba331012bbdedd6008778705d6413566938",
        "Sources/SharedModelStore.swift": "d0244b5dfcc2d9aae34a1f2c4b12b232ac9683bc79044ff63d4c058def74dc75",
        "Sources/Shelf.swift": "edbac4b24c6370e4b8b824bee4065b94cbe3e9e41cbfd73b8d4c5f749a396c9b",
        "Sources/ShelfInteraction.swift": "ae439da68998aabf3256972d51c236154d21e76c5c7b04e81dc09d2063f8ae06",
        "Sources/ShelfPaging.swift": "d3a013dd223315a63de4e7d7768005219b6131c1420c8f5d2c5ec6c2ca2cdedf",
        "Sources/SimulatorChecks.swift": "cc3fc6456ccf5db2c020bad13595109f2189ba63022306ffa7fdb20e9911cc83",
        "Sources/SpeechQueue.swift": "72deec147d0208bc90edb3a0a4f2f8732b918827ec36afa185617105cff9d71d",
        "Sources/SpeechWorkshop.swift": "6b89642482d031f48bf67aeb4f60a4407632ab3feeb5176ca089aefc2d10a73e",
        "Sources/Stage.swift": "7eb7578677eab82bb9bd4319de1d8622098fcd82aeb99e99f4627a5267cea192",
        "Sources/StorageActions.swift": "d493ac3039ba8c68323b8e64c05f68f54b0b129b2ceb4fd287caa933ef62d821",
        "Sources/StorageRequests.swift": "c9473f6d1cae030199f1e52a549661d5d91686fb4e19ca2a06d713a76926c78d",
        "Sources/StorageShortcuts.swift": "1b4ae3087623ddee959bb81b9b7dba094daee16e10d003d474e7a19cc2993692",
        "Sources/Story.swift": "a10abaef5b94a88072599f410860b2eace52e02117eaf2f19b8fdd25c27f4b92",
        "Sources/StoryArt.swift": "a7f13b36a2c54f8a27b7aa16cfeab542c7e331c10002511179429476abaf9a01",
        "Sources/StoryCollection.swift": "1b7f54c9ff55e235ad93f6d033983d61e777416df0685a4e1849943221115cbc",
        "Sources/StoryDecoder.swift": "b55d45b189e484d675cad7467347a841a5fd440cf96bd03ae6914863bad4b5cf",
        "Sources/StoryIndex.swift": "600c3473eb6325f716d04c71767dd1ff4386ba0b1ab510a4853c0ea7f1422b70",
        "Sources/StoryProgram.swift": "6cc8480bbe96471d704cc0049337357727c25bdae85c41f790e2d06783e162c1",
        "Sources/StoryStage.swift": "36ce72d2665fe661951a4a1a2c81619f6787668bdad9ae2c05b82233290f5bb9",
        "Sources/StoryTheme.swift": "7a0f1a74af75025965057fa2e2d4be84539478af08c0aab5da77d111d8e77224",
        "Sources/SubtitlePages.swift": "70a56263a5b6fa244387d6a3280c38383140d249b632947641e045744be9ffbc",
        "Sources/SystemSound.swift": "cedd522024de03d3a3a53141f044b95e1526a391543d630bb060763dfb234ef0",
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
        "Sources/VSSynthesis.swift": "80378edc6d7dcad90f0d589f95b848e36b72cee4950c37084a112c6373fa2dc2",
        "Sources/VSTokenizer.swift": "5e6107f37ba04b4f61e91898e650e60ba7ad2e0f778733dcd50772129d89f5b9",
        "Sources/VSTrial.swift": "dcb70dd07ca1117a1b419def468d80780614b13dd5fc5b9a3cf41665b749b6a0",
        "Sources/VSVocoderHead.swift": "ef1e3c5737014165be95f1e6d3cef2eb94c69186e703f70ace892dddb5d9eada",
        "Sources/VSVoiceCache.swift": "8b015c14a6f7ca79f83cbf35fbad957d1dce1a046a9e0bbca697adf4018ab8aa",
        "Sources/VSWeights.swift": "1153eb961ea4bd9b135feeda5a7355e56494dd5947cebc74050c570cb7eecdf6",
        "Sources/Visual.swift": "3e01815b95d9aaf06166ab176b8d906d5847eb5b6b00828d4f4b3341b6c90c2e",
        "Sources/VolumeMeterBounds.swift": "a1b938c64e45face2c196c4340130116eb0cdfe077ef7b98e35d53229d4bb563",
        "Tests/FairiesUITests.swift": "e94fd44fc0a00dacc01c4b1f9d9fc032d3b1144026a52731e68eb06dc835c93d",
        "ja.lproj/AppShortcuts.strings": "bfaa408c61a7bf2bb0232ce9a6e94758990b786f6233c096027fbd24b098de60",
        "ja.lproj/InfoPlist.strings": "2943cbd0c1975727fb62a507a7092fb676244b721f7d84ad11407e1fd8b44410",
        "ja.lproj/Localizable.strings": "6aca0c295f76565a91a2af014e7211d4b57d76512b8f1e639077fc5ebb1841e6",
        "zh-Hans.lproj/AppShortcuts.strings": "2c1fd67c528f57b426e23757d127c822b41104803c38246c34d3a99d1de33a3c",
        "zh-Hans.lproj/InfoPlist.strings": "c94881c2584ce570a39a6059dd4c39a9ddee388b68bf8a45d35a7136f544dbe2",
        "zh-Hans.lproj/Localizable.strings": "4c10988f19fb8802e203b50e5a57c3546c16fbe2858b7b87f011e4ddc1b3c19d"
}
    need(set(found)==set(pins)|{"run_r8controls.py"} and all(found.get(k)==v for k,v in pins.items()),
         "unexpected simulator input")
    ui=(root/UI_FILE).read_text("utf8")
    need(tuple(re.findall(r"\bfunc\s+(test\w+)\s*\(",ui))==TESTS and len(TESTS)==len(set(TESTS)),
         "wrong methods")
    need(tuple(re.findall(r"final class (\w+)\s*:\s*XCTestCase",ui))==('IndependentInput8', 'FairiesUITests', 'NeutralManagementRoutesTests', 'IndependentMapping8'), "wrong target classes")
    need("FAIRIES_SIMULATOR_PROFILE" in ui and "UUID().uuidString" in ui and
         "SpeechLocalMandarin" in ui and "XCTSkip" not in ui and "XCTAttachment" not in ui,
         "isolation or test restrictions")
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


def invocation(udid,scratch,attempt=1):
    canonical=str(uuid.UUID(udid)).upper()
    need(canonical==udid,"invalid simulator identifier")
    need(attempt in (1,2),"unexpected simulator attempt")
    result=scratch/("UI.xcresult" if attempt==1 else "UI-retry.xcresult")
    return ["xcodebuild","test","-project","Fairies.xcodeproj","-scheme","FairiesChecks",
            "-configuration","Debug","-sdk","iphonesimulator","-destination","platform=iOS Simulator,id="+udid,
            "-destination-timeout","180","-parallel-testing-enabled","NO",
            "-disableAutomaticPackageResolution","-skipPackageUpdates",
            *["-only-testing:"+TARGET+"/"+NT1_GROUPS[i-1]+"/"+TESTS[i-1] for i in sorted(ordinals())],
            "-derivedDataPath",str(scratch/"DerivedData"),"-resultBundlePath",str(result),
            "-jobs","3","COPY_PHASE_STRIP=NO","STRIP_INSTALLED_PRODUCT=NO"]


def matches_device(machine,device,runtime):
    expected=runtime.split(".iOS-",1)[1].replace("-",".")
    return (machine["platform"]=="iOS Simulator" and machine["deviceId"].upper()==device
            and (machine["osVersion"]==expected or machine["osVersion"].startswith(expected+".")))


def verify_result(summary,details,device,runtime):
    need(summary.get("result")=="Passed" and summary.get("totalTestCount")==len(chosen()) and
         summary.get("passedTests")==len(chosen()) and summary.get("failedTests")==0 and
         summary.get("skippedTests")==0 and summary.get("expectedFailures",0)==0 and
         not summary.get("testFailures"),"tests did not pass exactly once each")
    reports=summary["devicesAndConfigurations"]
    need(len(reports)==1 and reports[0]["passedTests"]==len(chosen()) and reports[0]["failedTests"]==0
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
    need(Counter(executed)==Counter(chosen()),"unexpected, duplicate or missing test")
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


NT1_SUITE='r8controls'
NT1_ORDERS={1: [109], 2: [202, 205, 208, 212, 213, 217, 218], 3: [307, 308, 309, 312, 313, 314, 321, 324], 4: [433, 434, 435, 436]}
NT1_HELD=()
NT1_GROUPS=('IndependentInput8', 'IndependentInput8', 'IndependentInput8', 'IndependentInput8', 'FairiesUITests', 'FairiesUITests', 'NeutralManagementRoutesTests', 'NeutralManagementRoutesTests', 'IndependentMapping8')
NT1_UI='e94fd44fc0a00dacc01c4b1f9d9fc032d3b1144026a52731e68eb06dc835c93d'
NT1_PHASES={"before":1,"action":2,"result":3,"held":4}
NT1_RAW=re.compile(r"NT1 ([1-9][0-9]{15}) ([1-9][0-9]{0,3}) (begin|before|action|result|held|end)")

def nt1_json(item):
    return json.dumps(item,sort_keys=True,separators=(",",":"),ensure_ascii=True,allow_nan=False)

def nt1_hash(item):
    return digest(nt1_json(item).encode("ascii"))

def nt1_progress(raw,attempt):
    # Failure localization only. Never expose conditions, text, nonces or IDs.
    marks={}
    for row in raw.splitlines():
        hit=NT1_RAW.fullmatch(row.strip())
        if hit is None:continue
        number=int(hit[2]);phase=hit[3]
        method=number if phase in ("begin","end")else number//100
        if method not in NT1_ORDERS:continue
        if phase=="begin":marks[method]=[0,0,0]
        elif method in marks and phase=="end":marks[method][2]=1
        elif number in NT1_ORDERS[method] and method in marks:
            marks[method][:2]=[number,NT1_PHASES[phase]]
    for method,place in sorted(marks.items()):
        print("NT1 STATUS",attempt,method,*place,flush=True)

def nt1_parse(raw):
    # Xcode serial output for a single invocation. Never join two invocations.
    need(len(NT1_GROUPS)==len(TESTS),"NT1 method membership")
    native={f"Test Case '-[{TARGET}.{group} {test}]' ":i for i,(group,test)in
            enumerate(zip(NT1_GROUPS,TESTS),1)}
    need(len(native)==len(TESTS),"NT1 duplicate method")
    active=0;begun=set();seen=set();sessions=set();events=[];done=set();out=[]
    for index,row in enumerate(raw.splitlines(),1):
        line=row.strip()
        if line.startswith("Test Case "):
            match=re.fullmatch(r"(Test Case '-\[[A-Za-z0-9_.]+ [A-Za-z0-9_]+\]' )(started\.|passed \([0-9]+(?:\.[0-9]+)? seconds?\)\.)",line)
            need(match and match[1]in native,"NT1 unknown XCTest invocation")
            method=native[match[1]]
            if match[2]=="started.":
                need(not active and method not in seen,"NT1 repeated or nested case")
                seen.add(method);active=method;start=index;events=[]
            else:
                need(active==method,"NT1 wrong case")
                if active in NT1_ORDERS:
                    need(active in done,"NT1 missing terminal")
                    out.append([method,start,begin,events,finish,index,nt1_hash(session)])
                active=0
            continue
        if not line.startswith("NT1 "):continue
        match=NT1_RAW.fullmatch(line)
        need(match and active in NT1_ORDERS and active not in done,"NT1 misplaced marker")
        number=int(match[2]);stage=match[3]
        if stage=="begin":
            need(number==active and active not in begun and match[1]not in sessions,"NT1 reused method challenge")
            session=match[1];sessions.add(session);begun.add(active);begin=index
            continue
        need(active in begun and session==match[1],"NT1 mixed method challenge")
        order=NT1_ORDERS[active]
        if stage=="end":
            need(number==active and len(events)==3*len(order),"NT1 incomplete method")
            finish=index;done.add(active)
            continue
        k=len(events)
        need(k<3*len(order) and number==order[k//3],"NT1 wrong action")
        code=NT1_PHASES[stage]
        need(code==k%3+1 or (k%3==0 and code==4 and number in NT1_HELD),"NT1 wrong phase")
        events.append([index,number,code])
    need(not active and seen==ordinals() and done==(set(NT1_ORDERS) & ordinals()) and
         len(out)==len(done),"NT1 missing method")
    return out

def nt1_record(raw,summary,details,family,attempt,device,device_type,runtime):
    # The original verify_result has already validated every method, this
    # simulator's actual device identifier and OS. Require exact family as well.
    need(family in MODELS and re.fullmatch(r"com\.apple\.CoreSimulator\.SimDeviceType\."+family+r"-[A-Za-z0-9.-]+",device_type),
         "NT1 wrong device family")
    need(type(attempt)is int and attempt in ((1,2)if family=="iPhone"else (1,)),"NT1 attempt")
    need(matches_device(summary["devicesAndConfigurations"][0]["device"],device,runtime),"NT1 simulator changed")
    if "devices"in details:
        need(len(details["devices"])==1 and matches_device(details["devices"][0],device,runtime),"NT1 inconsistent result devices")
    run=os.environ.get("GITHUB_RUN_ID","");retry=os.environ.get("GITHUB_RUN_ATTEMPT","")
    commit=os.environ.get("GITHUB_SHA","")
    need(re.fullmatch("[1-9][0-9]{0,21}",run) and re.fullmatch("[1-9][0-9]{0,8}",retry) and
         re.fullmatch("[a-f0-9]{40}",commit),"NT1 run identity")
    manifest=digest((ROOT/MANIFEST).read_bytes())
    need(digest((ROOT/UI_FILE).read_bytes())==NT1_UI,"NT1 test changed")
    records=nt1_parse(raw)
    proof=dict(v=1,n=len(records),lines=len(raw.splitlines()),attempt=attempt,
               key=nt1_hash([NT1_SUITE,run,int(retry),commit,family,runtime,manifest,NT1_UI]),
               stdout=digest(raw.encode("utf8")),native=nt1_hash([summary,details]),records=nt1_hash(records))
    print("NT1 PROOF",nt1_json(proof),flush=True)
    for row in records:print("NT1 METHOD",nt1_json(row),flush=True)



# This helper runs only after an xcodebuild process has returned or timed out.
# Its output is numeric, unscored, and disjoint from NT1 proof records.
C8_SITES={1: (326, 327, 328, 329, 331, 333, 339, 340, 342, 343, 344, 345, 346, 348, 349, 350, 352, 353, 355, 356, 358, 359, 360, 361, 362, 363, 364, 365, 366, 367, 368, 369), 3: (430, 431, 432, 433, 434, 435, 436, 437, 438, 439, 440, 441, 442, 443, 444, 445, 446, 447, 448, 449, 450, 451, 452, 453, 454, 455, 456, 457, 458, 459, 460, 461, 462, 463, 464, 465, 466, 467), 4: (475, 552, 553, 554, 559, 566, 568, 569, 570, 571, 573, 574, 575, 576, 577, 578, 579, 580, 581, 582, 583, 584, 586, 587, 588, 589, 590, 591, 592, 593, 594, 595, 596, 597, 598, 599, 601, 604, 605, 606, 607, 608), 5: (880, 881, 882, 883, 884, 885, 886, 887, 888, 889, 890), 6: (896, 897, 898, 899, 900, 901, 902, 903, 904, 905, 906, 907, 908, 909), 9: (1447, 1450, 1455, 1460, 1465, 1469, 1478, 1482, 1487, 1490, 1495, 1500, 1505, 1509)}
C8_HELPERS={1: (247, 255, 259, 260, 261, 309, 310, 311, 313, 314, 316, 317, 319, 320), 2: (247, 255, 259, 260, 261, 309, 310, 311, 313, 314, 316, 317, 319, 320), 3: (247, 255, 259, 260, 261, 309, 310, 311, 313, 314, 316, 317, 319, 320), 4: (247, 255, 259, 260, 261, 309, 310, 311, 313, 314, 316, 317, 319, 320, 484, 485, 488, 489, 492, 495, 496, 503, 509, 514, 529, 530, 540, 541, 543, 544), 5: (625, 640, 644, 645, 650, 651, 652, 656, 668, 857, 858, 859, 860, 861, 862, 863, 864, 865, 866, 867, 868, 869, 870, 871, 872, 873, 874, 875, 823, 827), 6: (625, 640, 644, 645, 650, 651, 652, 656, 668, 857, 858, 859, 860, 861, 862, 863, 864, 865, 866, 867, 868, 869, 870, 871, 872, 873, 874, 875, 844, 849, 851)}
C8_LIMIT=1570
C8_CAUSES=(
    r"unexpectedly exited",r"application crashed",r"unexpected termination",
    r"lost connection to",r"terminated due to signal",r"uncaught exception",
    r"test runner crashed|crashed in|process crashed|runner exited",
    r"snapshot",r"not hittable|not hit.testable",r"not enabled|disabled",
    r"XCTAssertNotEqual",r"XCTAssertEqual",r"XCTAssertFalse",r"XCTAssertTrue",
    r"XCTAssertGreaterThan",r"XCTAssertLessThan",r"XCTAssert",r"XCTFail",
    r"failed to launch|unable to launch",r"timed out|timeout",r"\[\d+ checks in \d+s\]",
    r"Missing exact app input switches",r"input switch did not turn off",
    r"failed to reopen Settings",r"restore failed|restore page",r"NT1 state",
    r"ambiguous control|multiple matching",r"no matching|no matches|failed to find",
    r"scroll host lost|no scroll area|horizontal clipping|unsafe scroll|unreachable after",
    r"unstable title|missing title window",r"error domain",r"signal (?:SIG|[0-9])")
C8_ACTIVITY=(r"tap\b",r"(?:press|drag|swipe)\b",r"launch\b",r"activate\b",r"terminate\b",
             r"(?:get|request|fetch|take|wait for) .*snapshot",r"wait(?:ing)?\b",r"find\b",
             r"(?:type|send|enter) (?:text|key)",r"(?:set |change )?(?:device )?orientation",
             r"assertion failure",r"tear ?down")

def c8_problem(text):
    def number(pattern,missing=0,high=99999):
        m=re.search(pattern,text,re.I)
        return int(m[1]) if m and int(m[1])<=high else missing
    cause=next((i for i,x in enumerate(C8_CAUSES,1) if re.search(x,text,re.I)),0)
    signal=number(r"signal\s*[:=]?\s*(\d{1,2})\b",0,64)
    if not signal:
        signal=next((n for n,key in ((4,"ILL"),(5,"TRAP"),(6,"ABRT"),(9,"KILL"),(10,"BUS"),
              (11,"SEGV"),(13,"PIPE"),(15,"TERM")) if re.search(r"\bSIG"+key+r"\b",text,re.I)),0)
    actor=next((i for i,x in enumerate((r"test runner|xctrunner|uitests-runner",r"testmanagerd",
        r"coresimulator|simulator device",r"\bapplication\b|\bapp\b"),1) if re.search(x,text,re.I)),0)
    return [number(r"(?<!\w)FairiesUITests\.swift:(\d{1,5})\b",0,C8_LIMIT),
            number(r"\bline[= :]+(\d{1,5})\b",0,C8_LIMIT),cause,signal,actor,
            number(r"\[(\d{1,5}) checks in \d+s\]"),number(r"\[\d+ checks in (\d{1,4})s\]"),
            number(r"\bn=(\d{1,4})\b",-1),number(r"\bb=(\d{1,4})\b",-1)]

def c8_emit(tag,values):
    print("Control8",tag+"-v1",json.dumps(values,separators=(",",":")),flush=True)

def valid_retry(m,phase,x,y):
    if not all(type(v) is int for v in (m,phase,x,y)):return False
    if m==3:
        return phase in (1,2) and 1<=x<=y<=32 or phase==3 and x==y==0
    if m not in (4,9):return False
    if phase in (14,15,16):return 0<=x<=64 and 0<=y<=64
    if phase==1:return 0<=x<=16 and y==0
    if phase==2:return x==16 and y==0
    if phase==3:return 0<=x<=16 and 2<=y<=64
    if phase==4:return x==16 and y==0
    if phase==5:return x==16 and y in (0,1)
    if phase in (6,7):return 0<=x<16 and y in (0,1)
    return 8<=phase<=(8 if m==4 else 13) and 0<=x<=2 and y==0

def c8_progress(raw,attempt):
    retry_notes={}
    headers={f"Test Case '-[{TARGET}.{group} {name}]' ":i
             for i,(name,group) in enumerate(zip(TESTS,NT1_GROUPS),1)}
    seen={}
    bad={}
    active=0
    current=None
    for index,line in enumerate(raw.splitlines(),1):
        if index>10000000:break
        line=line.strip()
        if line.startswith("Test Case "):
            head=next((k for k in headers if line.startswith(k)),None)
            if not head:
                if active:bad[active]=1
                active=0
                continue
            m=headers[head]
            value=line[len(head):]
            if value=="started.":
                if active:bad[active]=1
                if m in seen:bad[m]=2
                current=[attempt,m,0,index,0,0,0,0,-1,0,0,0,0,0,0,[],[],[],[]]
                seen[m]=current
                active=m
                challenge=None
                continue
            final=re.fullmatch(r"(passed|failed) \(\d{1,6}(?:\.\d{1,6})? seconds?\)\.",value)
            if active!=m or not final:
                bad[m]=3
                if active:bad[active]=3
            else:
                current[2]=1 if final[1]=="passed" else 2
                current[4]=index
            active=0
            continue
        if not active or active in bad:continue
        if current[5]:
            if not current[13] and any(re.search(x,line,re.I) for x in C8_CAUSES[:7]):
                current[13:15]=[index,c8_problem(line)[2]]
            continue
        if line.startswith("RX8V1"):
            rows=retry_notes.setdefault(active,[])
            item=re.fullmatch(r"RX8V1 ([349]) ([1-9]|1[0-6]) (0|[1-9][0-9]?) (0|[1-9][0-9]?)",line)
            if rows is None:continue
            if not item or int(item[1])!=active or len(rows)>=24 or not valid_retry(*map(int,item.groups())):
                retry_notes[active]=None
            else:
                rows.append([index,*map(int,item.groups()[1:])])
            continue
        if line.startswith("CONTROL8ST "):
            marker=re.fullmatch(r"CONTROL8ST ([12]) ([1-4]) ([0-4]) ([01])",line)
            count=len(current[16])
            if (active!=3 or not C8_SITES or not marker or count>=8 or
                int(marker[1])!=1+count//4 or int(marker[2])!=1+count%4):
                bad[active]=5
            else:current[16].append([index,*map(int,marker.groups())])
            continue
        if line.startswith("CONTROL8AX "):
            marker=re.fullmatch(r"CONTROL8AX (865|869)"+r" ([0-9]{1,6})"*5,line)
            if (active not in (5,6) or not C8_SITES or not marker or len(current[18])>=2 or
                  current[7]!=int(marker[1]) or int(marker[1])!=(865,869)[len(current[18])]):
                bad[active]=7
            else:current[18].append([index,*map(int,marker.groups())])
            continue
        if line.startswith("CONTROL8G "):
            marker=re.fullmatch(r"CONTROL8G ([1-4]) ([0-2])(?:( -?[0-9]{1,8}){8})?",line)
            values=list(map(int,line.split()[1:])) if marker else []
            if (active!=3 or not C8_SITES or not marker or int(marker[1])!=len(current[17])+1 or
                len(values)!=(10 if values[1]==2 else 2) or any(abs(x)>50000000 for x in values[2:])):
                bad[active]=6
            else:current[17].append([index,*values])
            continue
        if line.startswith("CONTROL8V1 "):
            marker=re.fullmatch(r"CONTROL8V1 ([1-9][0-9]{0,3})(?: ([0-2]))?",line)
            if not marker:
                bad[active]=4
                continue
            site=int(marker[1])
            if site in C8_SITES.get(active,()):
                if (marker[2] is not None)!=(site in (566,568,569,570,571)):
                    bad[active]=4
                    continue
                current[6:9]=[site,0,int(marker[2]) if marker[2] is not None else -1]
            elif site in C8_HELPERS.get(active,()) and marker[2] is None:
                current[7]=site
            else:bad[active]=4
            continue
        if line.startswith("NT1 "):
            part=NT1_RAW.fullmatch(line)
            if not part:continue
            n=int(part[2]);phase=part[3]
            if phase=="begin" and n==active:challenge=part[1]
            elif phase=="end" and n==active:challenge=None
            elif challenge==part[1] and n in NT1_ORDERS.get(active,()) and phase in NT1_PHASES:
                current[11:13]=[n,NT1_PHASES[phase]]
            continue
        if line.startswith("CONTROL8"):
            bad[active]=4
            continue
        live=re.match(r"^t\s*=\s*(\d{1,5})(?:\.(\d{1,6}))?s\s+(.{1,500})",line)
        if live:
            key=next((i for i,x in enumerate(C8_ACTIVITY,1) if re.match(x,live[3],re.I)),0)
            if key:
                current[9:11]=[key,int(live[1])*1000+int((live[2] or "").ljust(3,"0")[:3])]
        if current[13]==0 and any(re.search(x,line,re.I) for x in C8_CAUSES[:7]):
            current[13:15]=[index,c8_problem(line)[2]]
        if current[13] or re.search(r"(?i)\berror:|\bXCTAssert\w* failed|\bXCTFail\b|"
             r"\bassertion failure\b|terminated due to signal|\bSIG(?:ABRT|KILL|SEGV|TRAP)\b|"
             r"\[\d+ checks in \d+s\]|\bNT1 state [1-9]\d*\b",line):
            current[5]=index
            current[15]=c8_problem(line)
    for m in sorted(set(seen)|set(bad)):
        if m in bad:c8_emit("invalid",[attempt,m,bad[m]])
        else:c8_emit("trace",seen[m])
    for m,rows in sorted(retry_notes.items()):
        if not rows or m in bad or m not in seen or m not in ordinals():continue
        v=seen[m]
        if v[2]==2 and v[3]<rows[0][0]<=rows[-1][0]<v[5]<v[4]:
            print("Retry8 trace-v1",json.dumps([attempt,m,v[3],v[4],v[5],rows],separators=(",",":")),flush=True)
    return {m:v for m,v in seen.items() if m not in bad}

def c8_summary(summary,attempt):
    if not isinstance(summary,dict) or not isinstance(summary.get("testFailures"),list):return
    seen=set()
    for row in summary["testFailures"][:64]:
        if not isinstance(row,dict):continue
        owners=re.findall(r"\btest[A-Za-z0-9_]+\b",str(row.get("testName","")))
        if len(owners)!=1 or owners[0] not in TESTS:continue
        m=TESTS.index(owners[0])+1
        if m in seen:continue
        seen.add(m)
        item=c8_problem(str(row.get("failureText",""))+" "+str(row.get("issueType","")))
        c8_emit("issue",[attempt,m,item])

# Numeric supplement only. Never creates or changes a test outcome.
import re,json

def valid_sample(row):
    if type(row) is not list or len(row)!=34 or any(type(x) is not int for x in row):return False
    if row[0] not in (1,2) or tuple(row[1:3]) not in ((5,858),(6,865),(6,869)):return False
    if any(not 1<=row[i]<=8192 for i in (3,4)) or any(not -8192<=row[i]<=8192 for i in (5,6)):return False
    if any(not 0<=row[i]<=8192 for i in (7,8)) or not 0<=row[9]<=2047:return False
    if any(not 0<=row[i]<=31 or not 0<=row[i+1]<=min(8,row[i]) for i in (10,12,14,16)):return False
    if row[18]==0:return not any(row[19:])
    if row[18]!=row[1]-4 or any(not 1<=row[i]<=8192 for i in (19,20,27,28)):return False
    if any(not 0<=row[i]<=8192 for i in (21,22,23,24)) or any(abs(row[i])>8192 for i in (25,26)):return False
    if row[21]+row[23]>row[20] or row[22]+row[24]>row[19]:return False
    return all(0<=row[i]<=31 for i in (29,30,31)) and 0<=row[32]<=6 and 0<=row[33]<=255

def frame8_progress(raw,attempt,trace8=None):
    headers={f"Test Case '-[{TARGET}.{group} {name}]' ":i
             for i,(name,group) in enumerate(zip(TESTS,NT1_GROUPS),1)}
    active=parent=site=0
    seen=set()
    bad=set()
    rows={}
    for index,line in enumerate(raw.splitlines(),1):
        if index>10000000:break
        line=line.strip()
        if line.startswith("Test Case "):
            head=next((k for k in headers if line.startswith(k)),None)
            method=headers.get(head,0)
            suffix=line[len(head):] if head else ""
            failed=re.fullmatch(r"failed \(\d{1,6}(?:\.\d{1,6})? seconds?\)\.",suffix)
            if active and (active!=method or not failed):bad.add(active)
            if suffix=="started.":
                if method in seen:bad.add(method)
                seen.add(method)
                active=method
            else:
                if method and (method!=active or not failed):bad.add(method)
                active=0
            parent=site=0
        elif active in (5,6):
            if line.startswith("CONTROL8V1 "):
                code=line.split()[1]
                if code in ("887","907"):parent=int(code)
                elif code.isascii() and code.isdecimal() and len(code)<=4 and int(code)>=880:parent=0
                site=int(code) if code in ("858","865","869") else 0
                if active in rows:bad.add(active)
            elif line.startswith("FRAME8V1"):
                if (active in rows or parent!=887+20*(active-5) or len(line)>240 or
                    not re.fullmatch(r"FRAME8V1 (?:0|-?[1-9][0-9]{0,3})(?:,(?:0|-?[1-9][0-9]{0,3})){31}",line)):
                    bad.add(active)
                    continue
                row=[attempt,active]+list(map(int,line[9:].split(",")))
                if trace8 is not None:
                    trace=trace8.get(active)
                    if (not trace or trace[:2]!=row[:2] or trace[2] not in (0,2) or
                        trace[6:8]!=[parent,site] or trace[5] and trace[5]<=index):bad.add(active)
                if not valid_sample(row) or site!=row[2]:bad.add(active)
                else:rows[active]=row
    for method,row in rows.items():
        if method not in bad:print("Frame8 geometry-v1",json.dumps(row,separators=(",",":")),flush=True)


def execute_tests(family,device,tag,device_type,runtime,scratch,read,sim):
    for attempt in (1,2):
        check_created(sim,device,tag,device_type,runtime,booted=True)
        sim("spawn",device,"launchctl","setenv","INPUT8_DISPOSABLE_SIMULATOR",device)
        need(sim("spawn",device,"launchctl","getenv","INPUT8_DISPOSABLE_SIMULATOR")==device,
             "missing disposable simulator marker")
        command=invocation(device,scratch,attempt)
        bundle=command[command.index("-resultBundlePath")+1]
        need(not Path(bundle).exists(),"result bundle already exists")
        try:
            outcome=subprocess.run(command,cwd=ROOT,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,
                                   text=True,errors="replace",timeout=5400)
        except subprocess.TimeoutExpired as failure:
            excerpts((failure.stdout or b"").decode("utf8","replace"))
            nt1_progress((failure.stdout or b"").decode("utf8","replace"),attempt)
            trace8=c8_progress((failure.stdout or b"").decode("utf8","replace"),attempt)
            frame8_progress((failure.stdout or b"").decode("utf8","replace"),attempt,trace8)
            raise
        for line in outcome.stdout.splitlines():
            if re.fullmatch(r"RECHECK font [123]",line):
                print(line,flush=True)
            result=re.fullmatch(r"Test Case '-\[[A-Za-z0-9_.]+ (test\w+)\]' (started|passed|failed)(?: \([0-9.]+ seconds?\))?\.",line)
            if result and result[1] in chosen():
                print("RECHECK method",result[1],result[2],flush=True)
        excerpts(outcome.stdout)
        nt1_progress(outcome.stdout,attempt)
        trace8=c8_progress(outcome.stdout,attempt)
        frame8_progress(outcome.stdout,attempt,trace8)
        def report(kind):
            return json.loads(read("xcrun","xcresulttool","get","test-results",kind,"--path",bundle))
        summary=report("summary")
        if family=="iPhone" and attempt==1 and outcome.returncode==65:
            try:
                retry=startup_failure(summary,report("tests"),outcome.stdout,device,runtime)
            except (subprocess.SubprocessError,ValueError,OSError):
                retry=False
            if retry:
                print("XCTest startup failure",json.dumps(dict(attempt=attempt,exitCode=outcome.returncode,
                      runner=TARGET+"-Runner",failure=AX_FAILURE,totalTestCount=1,**AX_COUNTS),sort_keys=True),
                      flush=True)
                check_created(sim,device,tag,device_type,runtime,booted=True)
                sim("shutdown",device)
                sim("bootstatus",device,"-b",timeout=600)
                check_created(sim,device,tag,device_type,runtime,booted=True)
                continue
        c8_summary(summary,attempt)
        explain(summary,outcome.returncode)
        outcome.check_returncode()
        details=report("tests")
        executed=verify_result(summary,details,device,runtime)
        nt1_record(outcome.stdout,summary,details,family,attempt,device,device_type,runtime)
        return executed
    raise AssertionError("unexpected simulator attempt")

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
    global ACTIVE_FAMILY
    need(family in SCOPES,"unknown simulator scope")
    ACTIVE_FAMILY=family
    need(family in MODELS and platform.system()=="Darwin" and os.environ.get("GITHUB_ACTIONS")=="true"
         and os.environ.get("GITHUB_EVENT_NAME")=="push" and os.environ.get("GITHUB_REF")==BRANCH,
         "only the isolated macOS simulator branch may execute")
    stamp=verify(ROOT)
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
    tag="Temporary-r8controls-"+str(uuid.uuid4())
    device=str(uuid.UUID(sim("create",tag,device_type,runtime))).upper()
    need(all(row["udid"].upper()!=device for rows in before["devices"].values() for row in rows),
         "simulator was already present")
    check_created(sim,device,tag,device_type,runtime)
    try:
        sim("bootstatus",device,"-b",timeout=600)
        with TemporaryDirectory(prefix="neutral-xc-") as temp:
            scratch=Path(temp)
            print("Running r8controls XCTest on",title,flush=True)
            executed=execute_tests(family,device,tag,device_type,runtime,scratch,read,sim)
            print(json.dumps({"family":family,"model":title,"runtime":runtime,
                              "fixtureSHA256":stamp,"tests":executed},sort_keys=True),flush=True)
    finally:
        try:
            sim("shutdown",device)
        finally:
            sim("delete",device)


if __name__=="__main__":
    need(len(sys.argv)==2,"supply iPhone or iPad")
    run(sys.argv[1])
