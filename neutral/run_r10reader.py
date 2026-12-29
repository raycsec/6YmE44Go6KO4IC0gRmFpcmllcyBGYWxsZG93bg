"""Isolated r10reader simulator tests. No device build, export, uploads or credentials."""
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
BRANCH="refs/heads/ci/circle-reader-phone-1310"
WORKFLOW=".github/workflows/r10reader.yml"
MANIFEST="r10reader-files.json"
MODELS={"iPhone": ("iPhone 17 Pro",),
        "iPad": ("iPad Pro 11-inch (M5)","iPad Pro 11-inch (M4)",
                 "iPad Pro 13-inch (M5)","iPad Pro 13-inch (M4)")}
TESTS=('testReader10RateAndHideReturnToPrompt', 'testReader10GenericFirstChoiceAndDirectory', 'testReader10HelpTextZoomAndFreshVisit', 'testColdSettingsFirstHit', 'testColdSettingsStable', 'testThirdColdSettingsPagesAndExitCancellation', 'testThirdTwentyPresetsRestoreWithoutCrossTalk', 'testThirdFeatureGatesPersistAndQuickPromptsStayIndependent', 'testCutinAndTextPlacementResetOnlyCurrentLayer', 'testFontScrollThumbSelectionAndDefault')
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


SCOPES={'iPhone': ['testThirdColdSettingsPagesAndExitCancellation', 'testThirdFeatureGatesPersistAndQuickPromptsStayIndependent']}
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
    need(all(name in LOCALE_HASHES or name in {"Sources/HalfRows.h","run_r10reader.py","Info.plist",WORKFLOW,UI_FILE,"Content/README.txt",
                      "Assets.xcassets/Contents.json","Assets.xcassets/AppIcon.appiconset/Contents.json",
                      "Assets.xcassets/AppIcon.appiconset/Icon.png","Settings.bundle/Root.plist",
                      "Fairies.xcodeproj/project.pbxproj","Fairies.xcodeproj/xcshareddata/xcschemes/Fairies.xcscheme",
                      "Fairies.xcodeproj/xcshareddata/xcschemes/FairiesChecks.xcscheme"}
             or re.fullmatch(r"Sources/[A-Za-z0-9_]+\.(?:swift|metal)",name) for name in found),"unexpected file")
    pins={
        ".github/workflows/r10reader.yml": "fc8a79bb42e802a7b1d71e67d1bbceee173cc070685f80a8daedc890eea3c874",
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
        "Sources/AdaptiveFrame.swift": "c0c3f9cc4c65db7c37d9aa036e284d376829e7007580ede711081448834afd58",
        "Sources/AdaptiveLayout.swift": "128cd8566c5e765c74903919f15a2cb2cccc4a45e3785fbf8fe1b326326f7fe4",
        "Sources/ArtCollection.swift": "efbeb157a65830a892b9e519b23e4af1e0bc7ac97ef1f298869963b7ad81159e",
        "Sources/ArtworkMenu.swift": "4ae23665b8c97cbd4a273d6ca84c4ab89345c74e05de6ae53f0c2dc2929c5bd8",
        "Sources/AudioRack.swift": "872873f706e12795c3f9cc1b58ebd86923c60e1e05f07535971ed2373b45bf9d",
        "Sources/AutomaticMeter.swift": "81276e9f86a94cb469d7f44670a4919ec9a522d1d9183c8a3e5640bb8fa0f99d",
        "Sources/CanvasGPU.metal": "f846fd3835732995b9713e566fc11e2571ec0191ceeae54ad785c99871a9c38c",
        "Sources/ClassicCover.swift": "9cf1f31b5311becad54dd65e518b501876ce79a79b9df6ced7753e85931191f8",
        "Sources/ClassicFiles.swift": "e5a903631ce043fbd5ee209720b6b65380650707476b8ad38aed68c1210c2248",
        "Sources/ClassicReader.swift": "c9215d5c9f20597152a279032d12f3420834b29e90db03a07a6665456af1f8b2",
        "Sources/ClassicSkin.swift": "91dd50b06e39a1b1b90780d62334387f0ea48557982eb0b785671dd769cfacd5",
        "Sources/CloudSaveLedger.swift": "2b43f446b3efd61245dc042f61b1a8836e55f73ffa678af25e4836fcda122eb8",
        "Sources/CloudSaves.swift": "0af6334b2db0bf4bd23647c8e9547bc24ea2f19c5afac1f8a8dd28be82f61119",
        "Sources/Demo.swift": "e7b4dc80e0f036f3c0683160aca2856e527c26cf5ef93f0552820df7d4d346ed",
        "Sources/ExportGrid.swift": "03933d536501a95761343e35d4dc6d6b943977dc961875a2dbad83f2a7e7fc83",
        "Sources/FairiesApp.swift": "6984c6a082a76401d35c5edfe698654877a9cb8c35ad68f85c0a8807e7b570bf",
        "Sources/FilmPlayer.swift": "28e8bb9152e836c2e800b07c0cde091c9d62817e1cd2e000603e621d6b5cc33f",
        "Sources/HalfRows.h": "707d712b80f3fcd7539aa5c6ebc5db9717c42d9faabc6316902590579e6311e2",
        "Sources/IllustratedPage.swift": "3c803877c1ac2ef9d04e3b7cc2ab3a136e614a151db13b41b121170aacfc6d7e",
        "Sources/InterfaceText.swift": "903b111a956cf1eb03f46dc71b14e9aac3d4452ddd64881d292cc76bfff43afd",
        "Sources/Library.swift": "4a7c81d88ab03698023a47a9b608a3bf9a32bbc89f8e7ac84757bf4e9be6bb37",
        "Sources/LiveVoiceOutput.swift": "8c17ea7d1e9f56cd545e10e68020e74ade63bdcf9c5a46e59602d0cb93f0508a",
        "Sources/MediaPaths.swift": "22f6a130f091174bcbe167e1ae2b26ba4d582831e6871a7b86204ef61c4d71d6",
        "Sources/MediaStage.swift": "049e8d92111fd29b272e56f24ae1eaffe959b83efc54156696f300042d4c5021",
        "Sources/MediaVolumeFeedback.swift": "8b8e666fe746c32d4192cd43e9a9bc21b5f89e59d926acb21e9d72b3f721426e",
        "Sources/MenuWorkarea.swift": "589bca1f02c4b7b966c05605a7b21a78568875a01f732fd88583575d9fb9c84f",
        "Sources/MetalStage.swift": "3a3708fbf281eee9701fb7d1a7d18cdd594e83d4009d588ac27e2ce7a773c880",
        "Sources/Narration.swift": "1e8b139c378bc1e5b034fcbd1574df264882584813e06849a31bf4bd5c034bde",
        "Sources/OriginalControls.swift": "c747be8887e2062b2cffee537c6eff5744b3f9b8f180b80306803c9e7d2e9469",
        "Sources/OriginalExtras.swift": "68e8fea5cdf516b95e2d82b3aa3494391a0888d0213fe16e77373194ded493f7",
        "Sources/OriginalPanels.swift": "1b6d32cfd047b89eb5cb30e76357de99c390c2c2003e24b30318536410acc664",
        "Sources/OriginalSettings.swift": "163bd2a3a7d76ecbff53308be0e82dae1d03d8532561d1364d9f3da64a390824",
        "Sources/OutsideControls.swift": "1c36d94d15ace558fab2091d52b7ca86e5b9a8c0758b1eeb133af9d343f885cd",
        "Sources/PacGraphic.swift": "fe691e03e704dad8b674d4b8eedfd413e5ca94798f8cef119e0e501d4c178e0a",
        "Sources/PackInstaller.swift": "ad7cbf6f56393123da4394ae6c13b378bdf5ccd68af5d24e274f7acd45cdb47b",
        "Sources/PortraitRoom.swift": "c0826d032734ab6df3a346b36c99577f33c03cad8c3df2f74c90149968287658",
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
        "Sources/Shelf.swift": "7f85502efc698c00b30b44075621f7625dfbf6950ea39d8784f39caf1252c9b5",
        "Sources/ShelfInteraction.swift": "ae439da68998aabf3256972d51c236154d21e76c5c7b04e81dc09d2063f8ae06",
        "Sources/ShelfPaging.swift": "d3a013dd223315a63de4e7d7768005219b6131c1420c8f5d2c5ec6c2ca2cdedf",
        "Sources/SimulatorChecks.swift": "6184326d938783c46e8ff66f02b6596bd1adf4c5e0b89cbc961bebef0ef4871d",
        "Sources/SpeechQueue.swift": "72deec147d0208bc90edb3a0a4f2f8732b918827ec36afa185617105cff9d71d",
        "Sources/SpeechWorkshop.swift": "a298fc5065068f2136a8d6cd45c9e0ddec7314a4525d03166c995a848e835e45",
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
        "Sources/SystemSound.swift": "13ac603447fae0008c38449451e1db40a7cbd7d5e86f0324be513e135fca849f",
        "Sources/VSANETalker.swift": "7c56d072a2402556d970e5737717133be9eedb3f1d3210feed91b4c3335028ef",
        "Sources/VSAudio.swift": "7b712eae8e0df40a70491f726373f526f349c7fb8fe4c6c1623369d5c26d1e9e",
        "Sources/VSContour.swift": "f73bb36f5c591b3ad807544fedd7fc0e52dc2757dc567e7d029c6853ff8bd08d",
        "Sources/VSCoreMLVocoder.swift": "e0155f2f7c0692c9e5c72014bdd635a12b77c5d6f4a2920318531d238000f1c8",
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
        "Sources/VSQwenStreamTrim.swift": "4c9f17542316096f4db01aa7e748946f1863bc64ab221a48733190b852efcc20",
        "Sources/VSQwenVoiceFiles.swift": "aeb1e52cabc34cec299692d8ddbc810cab2ee5631b7145e96c9e0cbc5ad565ba",
        "Sources/VSReference.swift": "6b886f9caba0647da178520f1cdf4b08a984c55e52b7fd643b8c971cf92fa966",
        "Sources/VSSampler.swift": "e79eb85dfd4d82c5536092d5628bb8b0632607f34289ba1b28f90c4d3a6cd97e",
        "Sources/VSSpeaker.swift": "0b758b7b3b6f86c6b9c5bd6e567301d6086fd7d70a0a032a70775005c814acfb",
        "Sources/VSSynthesis.swift": "80378edc6d7dcad90f0d589f95b848e36b72cee4950c37084a112c6373fa2dc2",
        "Sources/VSTokenizer.swift": "5e6107f37ba04b4f61e91898e650e60ba7ad2e0f778733dcd50772129d89f5b9",
        "Sources/VSTrial.swift": "347fd44d0525bb9c04cb2ea41c2d36c52543042a5accf37b00e75d86417b4306",
        "Sources/VSVocoderHead.swift": "ef1e3c5737014165be95f1e6d3cef2eb94c69186e703f70ace892dddb5d9eada",
        "Sources/VSVoiceCache.swift": "8b015c14a6f7ca79f83cbf35fbad957d1dce1a046a9e0bbca697adf4018ab8aa",
        "Sources/VSWeights.swift": "1153eb961ea4bd9b135feeda5a7355e56494dd5947cebc74050c570cb7eecdf6",
        "Sources/Visual.swift": "3e01815b95d9aaf06166ab176b8d906d5847eb5b6b00828d4f4b3341b6c90c2e",
        "Sources/VolumeMeterBounds.swift": "a1b938c64e45face2c196c4340130116eb0cdfe077ef7b98e35d53229d4bb563",
        "Tests/FairiesUITests.swift": "78c92a2f7171b49dee4d423a4fe6e2ea0dbb9f1db84fd355dd17c2dd48db2e16",
        "ja.lproj/AppShortcuts.strings": "bfaa408c61a7bf2bb0232ce9a6e94758990b786f6233c096027fbd24b098de60",
        "ja.lproj/InfoPlist.strings": "2943cbd0c1975727fb62a507a7092fb676244b721f7d84ad11407e1fd8b44410",
        "ja.lproj/Localizable.strings": "6aca0c295f76565a91a2af014e7211d4b57d76512b8f1e639077fc5ebb1841e6",
        "zh-Hans.lproj/AppShortcuts.strings": "2c1fd67c528f57b426e23757d127c822b41104803c38246c34d3a99d1de33a3c",
        "zh-Hans.lproj/InfoPlist.strings": "c94881c2584ce570a39a6059dd4c39a9ddee388b68bf8a45d35a7136f544dbe2",
        "zh-Hans.lproj/Localizable.strings": "4c10988f19fb8802e203b50e5a57c3546c16fbe2858b7b87f011e4ddc1b3c19d"
}
    need(set(found)==set(pins)|{"run_r10reader.py"} and all(found.get(k)==v for k,v in pins.items()),
         "unexpected simulator input")
    ui=(root/UI_FILE).read_text("utf8")
    need(tuple(re.findall(r"\bfunc\s+(test\w+)\s*\(",ui))==TESTS and len(TESTS)==len(set(TESTS)),
         "wrong methods")
    need(tuple(re.findall(r"final class (\w+)\s*:\s*XCTestCase",ui))==('IndependentReader10', 'IndependentSettings10'), "wrong target classes")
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


NT1_SUITE='r10reader'
NT1_ORDERS={1: [106, 110, 112, 113, 114], 2: [202, 206, 208, 210, 211, 212], 7: [703, 704, 705, 706, 707, 708, 709, 710, 711, 712, 713, 714, 715, 716, 717, 718, 719, 720, 721, 722, 723, 725, 726]}
NT1_HELD=(703, 704, 705, 706, 707, 708, 709, 710, 711, 712, 713, 714, 715, 716, 717, 718, 719, 720, 721, 722, 723, 725, 726)
NT1_GROUPS=('IndependentReader10', 'IndependentReader10', 'IndependentReader10', 'IndependentSettings10', 'IndependentSettings10', 'IndependentSettings10', 'IndependentSettings10', 'IndependentSettings10', 'IndependentSettings10', 'IndependentSettings10')
NT1_UI='78c92a2f7171b49dee4d423a4fe6e2ea0dbb9f1db84fd355dd17c2dd48db2e16'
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

SM1_PLAN='dd68fc2be99b5ad0c684128299babb88ab14c44ab9f5af6be3a5d528a7e72c51'
SM1_HELD=[602, 603, 604, 605, 606, 607, 608, 609, 610, 802, 803, 810, 813, 814, 824, 825, 835, 839, 840]
SM1_ORDER={6: [602, 603, 604, 605, 606, 607, 608, 609, 610], 8: [802, 803, 805, 807, 809, 810, 812, 813, 814, 816, 819, 824, 825, 827, 830, 833, 835, 837, 839, 840, 842, 846]}
SM1_JOINED={6: [602, 603, 604, 605, 606, 607, 608, 609, 610], 8: [802, 803, 805, 807, 809, 810, 812, 813, 814, 816, 819, 824, 825, 827, 830, 833, 835, 837, 839, 840, 842, 846]}
def sm1_decode(raw,records,proof):
    # The enclosing runner has already accepted the entire XCTest result.
    lines=raw.splitlines()
    need(proof['records']==nt1_hash(records) and proof['n']==len(records) and
         proof['lines']==len(lines) and digest(raw.encode('utf8'))==proof['stdout'],'SM1 parent')
    requested={i for i in ordinals()}
    need(requested==set(SM1_ORDER),'SM1 scope')
    anchors={f"Test Case '-[{TARGET}.{NT1_GROUPS[i-1]} {TESTS[i-1]}]' ":i for i in requested}
    nt={row[0]:row for row in records}
    need(set(nt)==requested.intersection(NT1_ORDERS) and len(nt)==len(records),'SM1 NT1 mix')
    rows=[];seen=set();tokens=set();active=None
    for index,line in enumerate(lines,1):
        t=line.strip()
        if t.startswith('Test Case '):
            hit=re.fullmatch(r"(Test Case '-\[[A-Za-z0-9_.]+ [A-Za-z0-9_]+\]' )(started\.|passed \([0-9]+(?:\.[0-9]+)? seconds?\)\.)",t)
            need(hit and hit[1] in anchors,'SM1 invocation')
            code=anchors[hit[1]]
            if hit[2]=='started.':
                need(not active and code not in seen,'SM1 repeated')
                active=code;seen.add(code);opened=index;start=finish=0;stream=[];token=None
            else:
                need(active==code and finish and opened<start<finish<index,'SM1 unfinished')
                if code in nt:
                    _,outer,left,markers,right,bound,_=nt[code]
                    need((opened,index)==(outer,bound) and left<start<finish<right,'SM1 separate invocation')
                    joined=sorted(stream+markers)
                    need([k for _,k,_ in joined]==[k for k in SM1_JOINED[active] for _ in range(3)],'SM1 crossed NT1')
                rows.append([code,opened,start,stream,finish,index,nt1_hash(token)])
                active=None
            continue
        if not t.startswith('SM1'):continue
        h=re.fullmatch(r'SM1 ([1-9][0-9]{15}) ([1-9]) (0|[1-9][0-9]{2,4}) (begin|before|held|action|result|end)',t)
        need(h and int(h[2])==active and not finish,'SM1 misplaced')
        k=int(h[3]);phase=h[4]
        if phase=='begin':
            need(not start and not k and h[1] not in tokens,'SM1 reused')
            start=index;token=h[1];tokens.add(token)
            continue
        need(start and token==h[1],'SM1 mixed')
        order=SM1_ORDER[active]
        j=len(stream)
        if phase=='end':
            need(not k and j==3*len(order),'SM1 incomplete')
            finish=index
            continue
        stage=NT1_PHASES[phase]
        need(j<3*len(order) and k==order[j//3] and
             (stage==j%3+1 or (not j%3 and stage==4 and k in SM1_HELD)),'SM1 order')
        stream.append([index,k,stage])
    need(not active and seen==requested and len(rows)==len(seen),'SM1 missing method')
    header=dict(version=1,plan=SM1_PLAN,ui=NT1_UI,parent=nt1_hash(proof),records=nt1_hash(rows),n=len(rows))
    return header,rows

def sm1_emit(raw,records,proof):
    header,rows=sm1_decode(raw,records,proof)
    print('SM1 PROOF',nt1_json(header),flush=True)
    for row in rows:print('SM1 METHOD',nt1_json(row),flush=True)


def nt1_record(raw,summary,details,family,attempt,device,device_type,runtime):
    # The original verify_result has already validated every method, this
    # simulator's actual device identifier and OS. Require exact family as well.
    need(family in MODELS and re.fullmatch(r"com\.apple\.CoreSimulator\.SimDeviceType\."+family+r"-[A-Za-z0-9.-]+",device_type),
         "NT1 wrong device family")
    need(type(attempt)is int and attempt in ((1,2)if family=="iPhone"else (1,)),"NT1 attempt")
    need(matches_device(summary["devicesAndConfigurations"][0]["device"],device,runtime),"NT1 simulator changed")
    if "devices"in details:
        need(len(details["devices"])==1 and matches_device(details["devices"][0],device,runtime),"NT1 inconsistent result devices")
    need(gate(os.environ)==circle_context,"CircleCI identity changed")
    run=str(circle_context["job"]);retry="1"
    commit=circle_context["sha"]
    need(re.fullmatch("[1-9][0-9]{0,21}",run) and re.fullmatch("[1-9][0-9]{0,8}",retry) and
         re.fullmatch("[a-f0-9]{40}",commit),"NT1 run identity")
    manifest=digest((ROOT/MANIFEST).read_bytes())
    need(digest((ROOT/UI_FILE).read_bytes())==NT1_UI,"NT1 test changed")
    records=nt1_parse(raw)
    proof=dict(v=1,n=len(records),lines=len(raw.splitlines()),attempt=attempt,
               key=nt1_hash([SCHEMA,circle_context["workflow"],NT1_SUITE,run,int(retry),commit,family,runtime,manifest,NT1_UI]),
               stdout=digest(raw.encode("utf8")),native=nt1_hash([summary,details]),records=nt1_hash(records))
    sm1_emit(raw,records,proof)
    print("NT1 PROOF",nt1_json(proof),flush=True)
    for row in records:print("NT1 METHOD",nt1_json(row),flush=True)



"""Shared numeric failure diagnostics for two reviewed suites. No pass or action credit."""
import re
import json

def guard_point(text,m):
    def number(pattern,missing=-1):
        hit=re.search(pattern,text)
        return int(hit[1]) if hit else missing
    site=number(r"\bFairiesUITests\.swift:([1-9][0-9]{0,3})\b",0)
    caller=number(r"\bline=([1-9][0-9]{0,3})\b",0)
    state=number(r"\bNT1 state ([1-9][0-9]{2,3})\b",0)
    if state not in NT1_ORDERS.get(m,()):state=0
    labels=("unsafe scroll","Readiness/transition failed","unstable title","missing title window",
            "keyboard absent","keyboard unstable","scroll host lost","horizontal clipping",
            "no scroll area","ambiguous control","unreachable after","font-baseline-unavailable",
            "Font list is not scrollable","list moved","font-move-unavailable","return top",
            "no local row","Unreachable choice-0","Unreachable choice-1","Unreachable ending-scene-title",
            "Timed out choice-0 or advance","Timed out choice-1 or advance","Timed out ending-scene-title or advance",
            "snapshot","timed out","NT1 state","XCTAssert","XCTFail","not hittable","failed to launch")
    folded=text.casefold()
    reason=next((i+1 for i,t in enumerate(labels) if t.casefold() in folded),0)
    gate=0
    if NT1_SUITE=="r9reach" and reason==1:
        gate=20 if " gate=axes " in text else number(r"\bstage=([1-9]|1[0-9])\b",0)
    # One-based gate 20 means no invertible axes. Never substitute for gate 1.
    counters=[]
    hist=re.search(r"\bgates=([0-9]{1,6}(?:,[0-9]{1,6}){10})\b",text)
    samples=number(r"\bsamples=([0-9]{1,6})\b")
    if reason==3 and hist and sum(map(int,hist[1].split(",")))==samples:
        counters=list(map(int,hist[1].split(",")))
    rectangle=r"((?:-?[0-9]{1,5}|\?)(?:,(?:-?[0-9]{1,5}|\?)){3})"
    def box(coords):
        return [int(v) if v!="?" and abs(int(v))<=50000 else 50001 for v in coords.split(",")]
    rects=[]
    for i,name in enumerate(("app","owner","visible","actual","button","frame"),1):
        hit=re.search(r"\b"+name+"="+rectangle+r"(?![0-9,?])",text)
        if hit:rects.append([i,*box(hit[1])])
    nodes=[[*box(h[1]),int(h[2]=="true"),int(h[3]=="true")] for h in
           re.finditer(r"\["+rectangle+r"\] enabled=(true|false) hit=(true|false)\b",text)][:3]
    return [site,caller,reason,gate,state,number(r"\bafter ([0-9]{1,2}) drags\b"),
            number(r"\bphase=([0-9]{1,3})\b"),number(r"\bmatches=([0-9]{1,4})\b"),
            number(r"\bkeyboard=([0-9]{1,3})\b"),number(r"\bowners=([0-9]{1,3})\b"),
            samples,counters,rects,nodes]

def guard_emit(key,*data):
    print("Guard",key+"-v1",json.dumps([9 if NT1_SUITE=="r9reach" else 10,*data],separators=(",",":")),flush=True)

def guard_summary(summary,attempt):
    seen=set()
    for row in (summary.get("testFailures") or [])[:96]:
        if not isinstance(row,dict):continue
        names=re.findall(r"\btest\w+\b",str(row.get("testName","")))
        if len(names)!=1 or names[0] not in TESTS or names[0] in seen:continue
        seen.add(names[0])
        m=TESTS.index(names[0])+1
        guard_emit("issue",attempt,m,guard_point(str(row.get("failureText",""))[:8192],m))

def guard_progress(raw,attempt):
    # A failed prefix is diagnostic only. Keep every prior original NT1
    # transition and freeze at the first XCTest error, before cleanup.
    native={f"Test Case '-[{TARGET}.{group} {name}]' ":i for i,(group,name) in
            enumerate(zip(NT1_GROUPS,TESTS),1)}
    pattern=re.compile(r"(Test Case '-\[[A-Za-z0-9_.]+ [A-Za-z0-9_]+\]' )(started\.|(passed|failed) \([0-9]+(?:\.[0-9]+)? seconds?\)\.)")
    seen={};sessions=set();active=0
    def reject():
        guard_emit("invalid",attempt,1)
    for offset,row in enumerate(raw.splitlines(),1):
        line=row.strip()
        if line.startswith("Test Case "):
            hit=pattern.fullmatch(line)
            if not hit or hit[1] not in native:return reject()
            m=native[hit[1]]
            if hit[2]=="started.":
                if active or m in seen:return reject()
                active=m;challenge=None;ended=False;index=0
                seen[m]=rec=[m,0,offset,0,0,0,[],0,[]]
            else:
                if not active or active!=m:return reject()
                rec[1]=1 if hit[3]=="passed" else 2
                rec[3]=offset
                if rec[1]==1 and (rec[7] or (m in NT1_ORDERS and
                       (not ended or len(rec[6])!=3*len(NT1_ORDERS[m])))):return reject()
                active=0
            continue
        if not active:
            if line.startswith("NT1 "):return reject()
            continue
        if line.startswith("NT1 "):
            hit=NT1_RAW.fullmatch(line)
            if not hit or active not in NT1_ORDERS or ended:return reject()
            session,n,phase=hit[1],int(hit[2]),hit[3]
            if phase=="begin":
                if challenge or n!=active or session in sessions:return reject()
                challenge=session;sessions.add(session);rec[4]=offset
                continue
            if challenge!=session:return reject()
            if phase=="end":
                if n!=active:return reject()
                ended=True;rec[5]=offset
                continue
            order=NT1_ORDERS[active];code=NT1_PHASES[phase]
            if (index>=3*len(order) or order[index//3]!=n or
                not (code==1+index%3 or (code==4 and index%3==0 and n in NT1_HELD))):return reject()
            if not rec[7]:rec[6].append([offset,n,code])
            index+=1
        elif not rec[7] and ("error:" in line or "XCTAssert" in line or "XCTFail" in line):
            rec[7]=offset
            rec[8]=guard_point(line[:8192],active)
    for record in seen.values():guard_emit("step",attempt,*record)


def execute_tests(family,device,tag,device_type,runtime,scratch,read,sim):
    for attempt in (1,2):
        check_created(sim,device,tag,device_type,runtime,booted=True)
        command=invocation(device,scratch,attempt)
        bundle=command[command.index("-resultBundlePath")+1]
        need(not Path(bundle).exists(),"result bundle already exists")
        try:
            starting(attempt)
            outcome=subprocess.run(command,cwd=ROOT,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,
                                   text=True,errors="replace",timeout=7200)
        except subprocess.TimeoutExpired as failure:
            excerpts((failure.stdout or b"").decode("utf8","replace"))
            nt1_progress((failure.stdout or b"").decode("utf8","replace"),attempt)
            guard_progress((failure.stdout or b"").decode("utf8","replace"),attempt)
            raise
        for line in outcome.stdout.splitlines():
            if 'testFontScrollThumbSelectionAndDefault' in chosen() and re.fullmatch('RECHECK fontShift [0-9]{2,3} [0-9]{1,5} -?[0-9]{1,5}',line):
                print(line,flush=True)
            if 'testThirdTwentyPresetsRestoreWithoutCrossTalk' in chosen() and re.fullmatch('RECHECK preset [12] (?:[1-9]|10) [0-9]{1,2} [0-9]{1,5} [0-3]',line):
                print(line,flush=True)
            if re.fullmatch(r"RECHECK font [123]",line):
                print(line,flush=True)
            result=re.fullmatch(r"Test Case '-\[[A-Za-z0-9_.]+ (test\w+)\]' (started|passed|failed)(?: \([0-9.]+ seconds?\))?\.",line)
            if result and result[1] in chosen():
                print("RECHECK method",result[1],result[2],flush=True)
        excerpts(outcome.stdout)
        nt1_progress(outcome.stdout,attempt)
        guard_progress(outcome.stdout,attempt)
        def report(kind):
            return json.loads(read("xcrun","xcresulttool","get","test-results",kind,"--path",bundle))
        phase("summary")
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
        observe_summary(summary)
        guard_summary(summary,attempt)
        explain(summary,outcome.returncode)
        outcome.check_returncode()
        phase("details")
        details=report("tests")
        executed=verify_result(summary,details,device,runtime)
        phase("native")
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
    need(family=="iPhone" and platform.system()=="Darwin" and
         gate(os.environ)==circle_context,"approved CircleCI simulator only")
    stamp=verify(ROOT)
    phase("device")
    xcodes=[(tuple(map(int,re.findall(r"\d+",p.name))),p/"Contents/Developer")
            for p in Path("/Applications").glob("Xcode-26.6.app")
            if "beta" not in p.name.lower() and (p/"Contents/Developer").is_dir()]
    need(xcodes,"stable Xcode 26 unavailable")
    os.environ["DEVELOPER_DIR"]=str(max(xcodes)[1])
    def read(*args,timeout=125):
        return subprocess.check_output(args,cwd=ROOT,text=True,timeout=timeout).strip()
    def sim(*args,timeout=125):
        return read("xcrun","simctl",*args,timeout=timeout)
    need(os.environ["DEVELOPER_DIR"]==DEVELOPER and read("xcodebuild","-version")==XCODE,"unexpected Xcode")
    print("Fixture",stamp,XCODE,flush=True)
    def component(*args,timeout):
        reply=subprocess.run(args,cwd=ROOT,stdin=subprocess.DEVNULL,stdout=subprocess.PIPE,
                             stderr=subprocess.STDOUT,text=True,errors="replace",timeout=timeout)
        return reply.returncode,reply.stdout
    phase("metal")
    installed=require_metal(component)
    print("Metal compiler ready", "after setup" if installed else "preinstalled", flush=True)
    phase("discover")
    before=available_devices(sim)
    title,device_type,runtime=select_hardware(before,family)
    model(title,runtime)
    print("Using",title,runtime,flush=True)
    tag="Temporary-r10reader-"+str(uuid.uuid4())
    phase("create")
    device=str(uuid.UUID(sim("create",tag,device_type,runtime))).upper()
    need(all(row["udid"].upper()!=device for rows in before["devices"].values() for row in rows),
         "simulator was already present")
    check_created(sim,device,tag,device_type,runtime)
    try:
        phase("boot")
        sim("bootstatus",device,"-b",timeout=600)
        with TemporaryDirectory(prefix="neutral-xc-") as temp:
            scratch=Path(temp)
            print("Running r10reader XCTest on",title,flush=True)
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
