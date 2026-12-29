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
BRANCH="refs/heads/ci/engine-portrait-pad-1310"
WORKFLOW=".github/workflows/portrait.yml"
MANIFEST="portrait-files.json"
MODELS={"iPhone": ("iPhone 17 Pro",),
        "iPad": ("iPad Pro 11-inch (M5)","iPad Pro 11-inch (M4)",
                 "iPad Pro 13-inch (M5)","iPad Pro 13-inch (M4)")}
TESTS=('testIndexedHidden', 'testIndexedRetry', 'testIndexedThreeSlots')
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
        ".github/workflows/portrait.yml": "07929ce588de610d98596c67483aac946411fa743135c1ee984e44148ff9721e",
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
        "Sources/Demo.swift": "54481c5acae8f21b71d7d8af978ba717a84bf0feac364e6c10015c68a90f26ca",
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
        "Sources/OriginalExtras.swift": "461c10a21578501bb2ac8bcfd7f40c7980debdfdc6361de6851da7ad46b84a3a",
        "Sources/OriginalPanels.swift": "1b6d32cfd047b89eb5cb30e76357de99c390c2c2003e24b30318536410acc664",
        "Sources/OriginalSettings.swift": "163bd2a3a7d76ecbff53308be0e82dae1d03d8532561d1364d9f3da64a390824",
        "Sources/OutsideControls.swift": "1c36d94d15ace558fab2091d52b7ca86e5b9a8c0758b1eeb133af9d343f885cd",
        "Sources/PacGraphic.swift": "fe691e03e704dad8b674d4b8eedfd413e5ca94798f8cef119e0e501d4c178e0a",
        "Sources/PackInstaller.swift": "ad7cbf6f56393123da4394ae6c13b378bdf5ccd68af5d24e274f7acd45cdb47b",
        "Sources/PortraitRoom.swift": "461c420e7cd12e67661f4509eb748fe33a21a4bfe7d317ff272e6856749a4e2d",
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
        "Sources/SimulatorChecks.swift": "c3dbf94fc8c520588ba5edf9369f2ee846e5798cfdefb36447b821872c38ccf1",
        "Sources/SpeechQueue.swift": "f7a5c5dea92f3ce1b6ba50f583113faf5fe6363160464749465723d36893537b",
        "Sources/SpeechWorkshop.swift": "97c1c3e0f2aeebbfbcc29fb51c60580b1a548601fc8788f3704e3addbd675cd3",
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
        "Sources/SystemSound.swift": "96df82aeb55d40ddb44c98d8dbd9c16992c9effd096b77671622b01731a07719",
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
        "Tests/FairiesUITests.swift": "f6e8f43103ece96eac024fa53640081c2c23aeb1abf37622b8cac2702210cfc0",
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


def invocation(udid,scratch,attempt=1):
    canonical=str(uuid.UUID(udid)).upper()
    need(canonical==udid,"invalid simulator identifier")
    need(attempt in (1,2),"unexpected simulator attempt")
    result=scratch/("UI.xcresult" if attempt==1 else "UI-retry.xcresult")
    return ["xcodebuild","test","-project","Fairies.xcodeproj","-scheme","FairiesChecks",
            "-configuration","Debug","-sdk","iphonesimulator","-destination","platform=iOS Simulator,id="+udid,
            "-destination-timeout","180","-parallel-testing-enabled","NO",
            "-disableAutomaticPackageResolution","-skipPackageUpdates",
            "-only-testing:"+TARGET+"/IndexedPortraitTests/testIndexedHidden","-only-testing:"+TARGET+"/IndexedPortraitTests/testIndexedRetry","-only-testing:"+TARGET+"/IndexedPortraitTests/testIndexedThreeSlots",
            "-derivedDataPath",str(scratch/"DerivedData"),"-resultBundlePath",str(result),
            "-jobs","3","COPY_PHASE_STRIP=NO","STRIP_INSTALLED_PRODUCT=NO"]


def matches_device(machine,device,runtime):
    expected=runtime.split(".iOS-",1)[1].replace("-",".")
    return (machine["platform"]=="iOS Simulator" and machine["deviceId"].upper()==device
            and (machine["osVersion"]==expected or machine["osVersion"].startswith(expected+".")))


def verify_result(summary,details,device,runtime):
    need(summary.get("result")=="Passed" and summary.get("totalTestCount")==len(TESTS) and
         summary.get("passedTests")==len(TESTS) and summary.get("failedTests")==0 and
         summary.get("skippedTests")==0 and summary.get("expectedFailures",0)==0 and
         not summary.get("testFailures"),"tests did not pass exactly once each")
    reports=summary["devicesAndConfigurations"]
    need(len(reports)==1 and reports[0]["passedTests"]==len(TESTS) and reports[0]["failedTests"]==0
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
    need(Counter(executed)==Counter(TESTS),"unexpected, duplicate or missing test")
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
IP1_EXPECTED=tuple(Event(*row) for row in ((1, 0, -1, "Test Case '-[FairiesUITests.IndexedPortraitTests testIndexedGroups]' started."), (1, 0, 0, 'IP1 1 0 0'), (1, 0, 1, 'IP1 1 0 1'), (1, 1, 2, 'IP1 1 1 2'), (1, 1, 3, 'IP1 1 1 3'), (1, 1, 4, 'IP1 1 1 4'), (1, 2, 2, 'IP1 1 2 2'), (1, 2, 3, 'IP1 1 2 3'), (1, 2, 4, 'IP1 1 2 4'), (1, 3, 2, 'IP1 1 3 2'), (1, 3, 3, 'IP1 1 3 3'), (1, 3, 4, 'IP1 1 3 4'), (1, 4, 2, 'IP1 1 4 2'), (1, 4, 3, 'IP1 1 4 3'), (1, 4, 4, 'IP1 1 4 4'), (1, 5, 2, 'IP1 1 5 2'), (1, 5, 3, 'IP1 1 5 3'), (1, 5, 4, 'IP1 1 5 4'), (1, 6, 2, 'IP1 1 6 2'), (1, 6, 3, 'IP1 1 6 3'), (1, 6, 4, 'IP1 1 6 4'), (1, 7, 2, 'IP1 1 7 2'), (1, 7, 3, 'IP1 1 7 3'), (1, 7, 4, 'IP1 1 7 4'), (1, 8, 2, 'IP1 1 8 2'), (1, 8, 3, 'IP1 1 8 3'), (1, 8, 4, 'IP1 1 8 4'), (1, 9, 2, 'IP1 1 9 2'), (1, 9, 3, 'IP1 1 9 3'), (1, 9, 4, 'IP1 1 9 4'), (1, 10, 2, 'IP1 1 10 2'), (1, 10, 3, 'IP1 1 10 3'), (1, 10, 4, 'IP1 1 10 4'), (1, 11, 2, 'IP1 1 11 2'), (1, 11, 3, 'IP1 1 11 3'), (1, 11, 4, 'IP1 1 11 4'), (1, 12, 2, 'IP1 1 12 2'), (1, 12, 3, 'IP1 1 12 3'), (1, 12, 4, 'IP1 1 12 4'), (1, 13, 2, 'IP1 1 13 2'), (1, 13, 3, 'IP1 1 13 3'), (1, 13, 4, 'IP1 1 13 4'), (1, 14, 2, 'IP1 1 14 2'), (1, 14, 3, 'IP1 1 14 3'), (1, 14, 4, 'IP1 1 14 4'), (1, 15, 2, 'IP1 1 15 2'), (1, 15, 3, 'IP1 1 15 3'), (1, 15, 4, 'IP1 1 15 4'), (1, 16, 2, 'IP1 1 16 2'), (1, 16, 3, 'IP1 1 16 3'), (1, 16, 4, 'IP1 1 16 4'), (1, 17, 2, 'IP1 1 17 2'), (1, 17, 3, 'IP1 1 17 3'), (1, 17, 4, 'IP1 1 17 4'), (1, 17, 5, 'IP1 1 17 5'), (1, 17, 6, "Test Case '-[FairiesUITests.IndexedPortraitTests testIndexedGroups]' passed"), (4, 0, -1, "Test Case '-[FairiesUITests.IndexedPortraitTests testIndexedHidden]' started."), (4, 0, 0, 'IP1 4 0 0'), (4, 0, 1, 'IP1 4 0 1'), (4, 1, 2, 'IP1 4 1 2'), (4, 1, 3, 'IP1 4 1 3'), (4, 1, 4, 'IP1 4 1 4'), (4, 2, 2, 'IP1 4 2 2'), (4, 2, 3, 'IP1 4 2 3'), (4, 2, 4, 'IP1 4 2 4'), (4, 3, 2, 'IP1 4 3 2'), (4, 3, 3, 'IP1 4 3 3'), (4, 3, 4, 'IP1 4 3 4'), (4, 4, 2, 'IP1 4 4 2'), (4, 4, 3, 'IP1 4 4 3'), (4, 4, 4, 'IP1 4 4 4'), (4, 5, 2, 'IP1 4 5 2'), (4, 5, 3, 'IP1 4 5 3'), (4, 5, 4, 'IP1 4 5 4'), (4, 6, 2, 'IP1 4 6 2'), (4, 6, 3, 'IP1 4 6 3'), (4, 6, 4, 'IP1 4 6 4'), (4, 7, 2, 'IP1 4 7 2'), (4, 7, 3, 'IP1 4 7 3'), (4, 7, 4, 'IP1 4 7 4'), (4, 8, 2, 'IP1 4 8 2'), (4, 8, 3, 'IP1 4 8 3'), (4, 8, 4, 'IP1 4 8 4'), (4, 9, 2, 'IP1 4 9 2'), (4, 9, 3, 'IP1 4 9 3'), (4, 9, 4, 'IP1 4 9 4'), (4, 10, 2, 'IP1 4 10 2'), (4, 10, 3, 'IP1 4 10 3'), (4, 10, 4, 'IP1 4 10 4'), (4, 10, 5, 'IP1 4 10 5'), (4, 10, 6, "Test Case '-[FairiesUITests.IndexedPortraitTests testIndexedHidden]' passed"), (6, 0, -1, "Test Case '-[FairiesUITests.IndexedPortraitTests testIndexedPageReturn]' started."), (6, 0, 0, 'IP1 6 0 0'), (6, 0, 1, 'IP1 6 0 1'), (6, 1, 2, 'IP1 6 1 2'), (6, 1, 3, 'IP1 6 1 3'), (6, 1, 4, 'IP1 6 1 4'), (6, 2, 2, 'IP1 6 2 2'), (6, 2, 3, 'IP1 6 2 3'), (6, 2, 4, 'IP1 6 2 4'), (6, 3, 2, 'IP1 6 3 2'), (6, 3, 3, 'IP1 6 3 3'), (6, 3, 4, 'IP1 6 3 4'), (6, 4, 2, 'IP1 6 4 2'), (6, 4, 3, 'IP1 6 4 3'), (6, 4, 4, 'IP1 6 4 4'), (6, 5, 2, 'IP1 6 5 2'), (6, 5, 3, 'IP1 6 5 3'), (6, 5, 4, 'IP1 6 5 4'), (6, 6, 2, 'IP1 6 6 2'), (6, 6, 3, 'IP1 6 6 3'), (6, 6, 4, 'IP1 6 6 4'), (6, 7, 2, 'IP1 6 7 2'), (6, 7, 3, 'IP1 6 7 3'), (6, 7, 4, 'IP1 6 7 4'), (6, 8, 2, 'IP1 6 8 2'), (6, 8, 3, 'IP1 6 8 3'), (6, 8, 4, 'IP1 6 8 4'), (6, 9, 2, 'IP1 6 9 2'), (6, 9, 3, 'IP1 6 9 3'), (6, 9, 4, 'IP1 6 9 4'), (6, 10, 2, 'IP1 6 10 2'), (6, 10, 3, 'IP1 6 10 3'), (6, 10, 4, 'IP1 6 10 4'), (6, 11, 2, 'IP1 6 11 2'), (6, 11, 3, 'IP1 6 11 3'), (6, 11, 4, 'IP1 6 11 4'), (6, 11, 5, 'IP1 6 11 5'), (6, 11, 6, "Test Case '-[FairiesUITests.IndexedPortraitTests testIndexedPageReturn]' passed"), (5, 0, -1, "Test Case '-[FairiesUITests.IndexedPortraitTests testIndexedRetry]' started."), (5, 0, 0, 'IP1 5 0 0'), (5, 0, 1, 'IP1 5 0 1'), (5, 1, 2, 'IP1 5 1 2'), (5, 1, 3, 'IP1 5 1 3'), (5, 1, 4, 'IP1 5 1 4'), (5, 2, 2, 'IP1 5 2 2'), (5, 2, 3, 'IP1 5 2 3'), (5, 2, 4, 'IP1 5 2 4'), (5, 3, 2, 'IP1 5 3 2'), (5, 3, 3, 'IP1 5 3 3'), (5, 3, 4, 'IP1 5 3 4'), (5, 4, 2, 'IP1 5 4 2'), (5, 4, 3, 'IP1 5 4 3'), (5, 4, 4, 'IP1 5 4 4'), (5, 5, 2, 'IP1 5 5 2'), (5, 5, 3, 'IP1 5 5 3'), (5, 5, 4, 'IP1 5 5 4'), (5, 6, 2, 'IP1 5 6 2'), (5, 6, 3, 'IP1 5 6 3'), (5, 6, 4, 'IP1 5 6 4'), (5, 7, 2, 'IP1 5 7 2'), (5, 7, 3, 'IP1 5 7 3'), (5, 7, 4, 'IP1 5 7 4'), (5, 8, 2, 'IP1 5 8 2'), (5, 8, 3, 'IP1 5 8 3'), (5, 8, 4, 'IP1 5 8 4'), (5, 9, 2, 'IP1 5 9 2'), (5, 9, 3, 'IP1 5 9 3'), (5, 9, 4, 'IP1 5 9 4'), (5, 9, 5, 'IP1 5 9 5'), (5, 9, 6, "Test Case '-[FairiesUITests.IndexedPortraitTests testIndexedRetry]' passed"), (3, 0, -1, "Test Case '-[FairiesUITests.IndexedPortraitTests testIndexedThreeSlots]' started."), (3, 0, 0, 'IP1 3 0 0'), (3, 0, 1, 'IP1 3 0 1'), (3, 1, 2, 'IP1 3 1 2'), (3, 1, 3, 'IP1 3 1 3'), (3, 1, 4, 'IP1 3 1 4'), (3, 2, 2, 'IP1 3 2 2'), (3, 2, 3, 'IP1 3 2 3'), (3, 2, 4, 'IP1 3 2 4'), (3, 3, 2, 'IP1 3 3 2'), (3, 3, 3, 'IP1 3 3 3'), (3, 3, 4, 'IP1 3 3 4'), (3, 4, 2, 'IP1 3 4 2'), (3, 4, 3, 'IP1 3 4 3'), (3, 4, 4, 'IP1 3 4 4'), (3, 5, 2, 'IP1 3 5 2'), (3, 5, 3, 'IP1 3 5 3'), (3, 5, 4, 'IP1 3 5 4'), (3, 6, 2, 'IP1 3 6 2'), (3, 6, 3, 'IP1 3 6 3'), (3, 6, 4, 'IP1 3 6 4'), (3, 7, 2, 'IP1 3 7 2'), (3, 7, 3, 'IP1 3 7 3'), (3, 7, 4, 'IP1 3 7 4'), (3, 8, 2, 'IP1 3 8 2'), (3, 8, 3, 'IP1 3 8 3'), (3, 8, 4, 'IP1 3 8 4'), (3, 9, 2, 'IP1 3 9 2'), (3, 9, 3, 'IP1 3 9 3'), (3, 9, 4, 'IP1 3 9 4'), (3, 10, 2, 'IP1 3 10 2'), (3, 10, 3, 'IP1 3 10 3'), (3, 10, 4, 'IP1 3 10 4'), (3, 11, 2, 'IP1 3 11 2'), (3, 11, 3, 'IP1 3 11 3'), (3, 11, 4, 'IP1 3 11 4'), (3, 12, 2, 'IP1 3 12 2'), (3, 12, 3, 'IP1 3 12 3'), (3, 12, 4, 'IP1 3 12 4'), (3, 13, 2, 'IP1 3 13 2'), (3, 13, 3, 'IP1 3 13 3'), (3, 13, 4, 'IP1 3 13 4'), (3, 14, 2, 'IP1 3 14 2'), (3, 14, 3, 'IP1 3 14 3'), (3, 14, 4, 'IP1 3 14 4'), (3, 15, 2, 'IP1 3 15 2'), (3, 15, 3, 'IP1 3 15 3'), (3, 15, 4, 'IP1 3 15 4'), (3, 16, 2, 'IP1 3 16 2'), (3, 16, 3, 'IP1 3 16 3'), (3, 16, 4, 'IP1 3 16 4'), (3, 17, 2, 'IP1 3 17 2'), (3, 17, 3, 'IP1 3 17 3'), (3, 17, 4, 'IP1 3 17 4'), (3, 18, 2, 'IP1 3 18 2'), (3, 18, 3, 'IP1 3 18 3'), (3, 18, 4, 'IP1 3 18 4'), (3, 19, 2, 'IP1 3 19 2'), (3, 19, 3, 'IP1 3 19 3'), (3, 19, 4, 'IP1 3 19 4'), (3, 20, 2, 'IP1 3 20 2'), (3, 20, 3, 'IP1 3 20 3'), (3, 20, 4, 'IP1 3 20 4'), (3, 21, 2, 'IP1 3 21 2'), (3, 21, 3, 'IP1 3 21 3'), (3, 21, 4, 'IP1 3 21 4'), (3, 22, 2, 'IP1 3 22 2'), (3, 22, 3, 'IP1 3 22 3'), (3, 22, 4, 'IP1 3 22 4'), (3, 22, 5, 'IP1 3 22 5'), (3, 22, 6, "Test Case '-[FairiesUITests.IndexedPortraitTests testIndexedThreeSlots]' passed")))
IP1_CONTRACT='00f8ccb064db0fbe1c02698d8223f2de95206e7f0f8f3542a92683e231d202ad'
IP1_EXPECTED=tuple(x for x in IP1_EXPECTED if x.method in (4,5,3))
def ip1_observe(raw,family,attempt):
    for sample in raw.splitlines():
        if re.fullmatch(r"ROOM view [0-9]{1,2},[01],[0-9]{1,2},[0-9]{1,2}(?:,[0-4]){12}",sample.strip()):
            print(sample.strip(),flush=True)
    for line in raw.splitlines():
        if re.fullmatch(r"ROOM numeric [01](?:,\d{1,4}){7}",line.strip()):
            print(line.strip(),flush=True)
    cursor=Cursor(IP1_EXPECTED)
    payload=raw.encode("utf8","strict")
    try:
        _feed(cursor,payload)
        cursor.finish()
    except Rejected:
        pass
    record=dict(family=family,attempt=attempt,contract=IP1_CONTRACT,output=digest(payload),**cursor.state())
    print("Portrait phase",json.dumps(record,sort_keys=True,separators=(",",":")),flush=True)
    return cursor


def ip1_confirm(cursor,executed,family,attempt):
    need(cursor.closed and not cursor.error and len(cursor.positions)==len(IP1_EXPECTED),
         "portrait sequence incomplete")
    need(tuple(executed)==TESTS,"portrait native result order changed")
    record=dict(family=family,attempt=attempt,contract=IP1_CONTRACT,positions=cursor.positions)
    print("Portrait verified",json.dumps(record,sort_keys=True,separators=(",",":")),flush=True)

def pad139(raw,family,attempt,timedout):
    # Observe each native start/end and its own exact IP1 prefix, including
    # after a sibling failure. No observation can satisfy ip1_confirm.
    events=[]; probes=[]; stream=[]; current=None
    order=(4,5,3)
    per={i:tuple(e for e in IP1_EXPECTED if e.method==i) for i in order}
    native=re.compile(r"Test Case '-\[FairiesUITests\.IndexedPortraitTests (testIndexed[A-Za-z0-9]+)\]' (started|passed|failed)(?: \([0-9.]+ seconds?\))?\.")
    for number,line in enumerate(raw.splitlines(),1):
        line=line.strip()
        match=native.fullmatch(line)
        if match and match[1] in TESTS:
            item=order[TESTS.index(match[1])]
            if match[2]=='started':
                current=item
                stream=[]
            events.append([number,item,match[2]])
            if current==item and match[2]!='started':
                current=None
            continue
        if not current:continue
        if re.fullmatch(r'IP1 [0-9]{1,2} [0-9]{1,3} [0-5]',line):
            # Keep actual line ordinals. A first broken prefix invalidates
            # this method only, not the diagnostic for its later sibling.
            stream.append(line)
            continue
        if re.fullmatch(r'ROOM gate -?[0-9]{1,5}(?:,-?[0-9]{1,5}){35}',line):
            accepted=bool(stream and stream==[e.text for e in per[current][1:1+len(stream)]])
            last=[int(x) for x in stream[-1].split()[1:]] if accepted else None
            probes.append([number,current,last,list(map(int,line.split()[-1].split(',')))])
    record=dict(attempt=attempt,family=family,contract=IP1_CONTRACT,output=digest(raw.encode('utf8')),
                timedout=timedout,events=events[:8],probes=probes[:4],
                overflow=len(events)>8 or len(probes)>4)
    print("Pad detail",json.dumps(record,sort_keys=True,separators=(",",":")),flush=True)


def execute_tests(family,device,tag,device_type,runtime,scratch,read,sim):
    for attempt in (1,2):
        check_created(sim,device,tag,device_type,runtime,booted=True)
        command=invocation(device,scratch,attempt)
        bundle=command[command.index("-resultBundlePath")+1]
        need(not Path(bundle).exists(),"result bundle already exists")
        try:
            outcome=subprocess.run(command,cwd=ROOT,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,
                                   text=True,errors="replace",timeout=5400)
        except subprocess.TimeoutExpired as failure:
            pad139((failure.stdout or b"").decode("utf8","replace"),family,attempt,True)
            excerpts((failure.stdout or b"").decode("utf8","replace"))
            raise
        pad139(outcome.stdout,family,attempt,False)
        cursor=ip1_observe(outcome.stdout,family,attempt)
        excerpts(outcome.stdout)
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
        explain(summary,outcome.returncode)
        outcome.check_returncode()
        executed=verify_result(summary,report("tests"),device,runtime)
        ip1_confirm(cursor,executed,family,attempt)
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
    need(family=="iPad" and family in MODELS and platform.system()=="Darwin" and os.environ.get("GITHUB_ACTIONS")=="true"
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
    tag="Temporary-portrait-"+str(uuid.uuid4())
    device=str(uuid.UUID(sim("create",tag,device_type,runtime))).upper()
    need(all(row["udid"].upper()!=device for rows in before["devices"].values() for row in rows),
         "simulator was already present")
    check_created(sim,device,tag,device_type,runtime)
    try:
        sim("bootstatus",device,"-b",timeout=600)
        with TemporaryDirectory(prefix="neutral-xc-") as temp:
            scratch=Path(temp)
            print("Running isolated portrait XCTest on",title,flush=True)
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
