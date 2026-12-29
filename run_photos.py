"""Geometric add-only simulator checks. No device build, export, uploads or credentials."""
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
BRANCH="refs/heads/ci/engine-catalog-136"
WORKFLOW=".github/workflows/photos.yml"
MANIFEST="photos-files.json"
MODELS={"iPhone": ("iPhone 17 Pro",),
        "iPad": ("iPad Pro 11-inch (M5)","iPad Pro 11-inch (M4)",
                 "iPad Pro 13-inch (M5)","iPad Pro 13-inch (M4)")}
TESTS=('testReaderExportsOnlySourcePixels', 'testChoiceExportsDoNotAnswer', 'testFocusedChoiceSurvivesHideAndExport', 'testManagementComparesRawAndCleanPNG', 'testCatalogEntries1', 'testCatalogEntries2', 'testCatalogEntries3', 'testCatalogEntries4', 'testCatalogEntries5', 'testCatalogEntries6', 'testCatalogEntries7', 'testCatalogViewer', 'testCatalogRetryPlate', 'testCatalogRetryPicture')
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


SCOPES={'iPad': ['testReaderExportsOnlySourcePixels', 'testChoiceExportsDoNotAnswer', 'testFocusedChoiceSurvivesHideAndExport', 'testManagementComparesRawAndCleanPNG', 'testCatalogEntries2', 'testCatalogEntries5', 'testCatalogRetryPicture'], 'iPhone': ['testChoiceExportsDoNotAnswer', 'testFocusedChoiceSurvivesHideAndExport', 'testManagementComparesRawAndCleanPNG', 'testCatalogEntries2', 'testCatalogRetryPlate']}
ACTIVE_FAMILY=None
def selection():
    wanted=SCOPES[ACTIVE_FAMILY]
    need(wanted==[TESTS[i-1] for i in ((2,3,4,6,13) if ACTIVE_FAMILY=="iPhone" else (1,2,3,4,6,9,14))],"unexpected catalogue case")
    return wanted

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
    need(all(name in LOCALE_HASHES or name in {"Sources/HalfRows.h","run_photos.py","Info.plist",WORKFLOW,UI_FILE,"Content/README.txt",
                      "Assets.xcassets/Contents.json","Assets.xcassets/AppIcon.appiconset/Contents.json",
                      "Assets.xcassets/AppIcon.appiconset/Icon.png","Settings.bundle/Root.plist",
                      "Fairies.xcodeproj/project.pbxproj","Fairies.xcodeproj/xcshareddata/xcschemes/Fairies.xcscheme",
                      "Fairies.xcodeproj/xcshareddata/xcschemes/FairiesChecks.xcscheme"}
             or re.fullmatch(r"Sources/[A-Za-z0-9_]+\.(?:swift|metal)",name) for name in found),"unexpected file")
    pins={
        ".github/workflows/photos.yml": "7f7ef17b744b5ecf190db3f3aeab5aff712c29b9a73d825d06a05a62a1917eba",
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
        "Sources/ArtCollection.swift": "3a8335473ebc29b69508122dac6f1eeec281eb3b6b8c29003bed01d6342923f2",
        "Sources/ArtworkMenu.swift": "4ae23665b8c97cbd4a273d6ca84c4ab89345c74e05de6ae53f0c2dc2929c5bd8",
        "Sources/AudioRack.swift": "df502f103f307e741c9786ce543b5a198932e46aa5ff1c36bcbc7089f84ba5c3",
        "Sources/AutomaticMeter.swift": "81276e9f86a94cb469d7f44670a4919ec9a522d1d9183c8a3e5640bb8fa0f99d",
        "Sources/CanvasGPU.metal": "f846fd3835732995b9713e566fc11e2571ec0191ceeae54ad785c99871a9c38c",
        "Sources/ClassicCover.swift": "138ff9e21afccbe6b03549e7a7e4a6c4cb80eda37efdbe8ca84e9b83433bc63f",
        "Sources/ClassicFiles.swift": "e5a903631ce043fbd5ee209720b6b65380650707476b8ad38aed68c1210c2248",
        "Sources/ClassicReader.swift": "ccb31e2f14645c2a9276b270e81e7c765b79217db15f1e2cdb46d7a9d135a2c9",
        "Sources/ClassicSkin.swift": "78ef5efaaae12995826611d393bfd4b0d937f034dd8d0210ef4cdae66339ce76",
        "Sources/CloudSaveLedger.swift": "4d5de846bc18f6ee0c63d02647b63cbaa2718236edf97d37c075fe1f9e2074ac",
        "Sources/CloudSaves.swift": "d23fe3422b7c20333dc128b94695e1fa5eebe66dfac0c0482b12be1093faf6e4",
        "Sources/Demo.swift": "2a88dff69e3f21f3ce70f672c38a85ee390c4a344915f86eb7dbcce3811bcace",
        "Sources/ExportGrid.swift": "03933d536501a95761343e35d4dc6d6b943977dc961875a2dbad83f2a7e7fc83",
        "Sources/FairiesApp.swift": "33464e6bf6c75939f1f4e3e1844c2c4ad1df76c8d8b209599524bb11383ca50e",
        "Sources/FilmPlayer.swift": "28e8bb9152e836c2e800b07c0cde091c9d62817e1cd2e000603e621d6b5cc33f",
        "Sources/HalfRows.h": "707d712b80f3fcd7539aa5c6ebc5db9717c42d9faabc6316902590579e6311e2",
        "Sources/IllustratedPage.swift": "32f54bae94a5bc4bc9a26f0111ed66f4548f30423b985a4325d8ec532e389562",
        "Sources/InterfaceText.swift": "903b111a956cf1eb03f46dc71b14e9aac3d4452ddd64881d292cc76bfff43afd",
        "Sources/Library.swift": "4a7c81d88ab03698023a47a9b608a3bf9a32bbc89f8e7ac84757bf4e9be6bb37",
        "Sources/LiveVoiceOutput.swift": "e7eb49b695fe826abfab5a48ab50177d5525d5ab7f6d53dbbd279d96439b7752",
        "Sources/MediaPaths.swift": "facd2245b628c4d4743c00fe822b282639d49e713388a39abd486e68f5d57ab0",
        "Sources/MediaStage.swift": "049e8d92111fd29b272e56f24ae1eaffe959b83efc54156696f300042d4c5021",
        "Sources/MediaVolumeFeedback.swift": "cbfe673de842827ee112d9c34d06b6950165b3010cb407d46ec45d89d6427d95",
        "Sources/MenuWorkarea.swift": "589bca1f02c4b7b966c05605a7b21a78568875a01f732fd88583575d9fb9c84f",
        "Sources/MetalStage.swift": "3a3708fbf281eee9701fb7d1a7d18cdd594e83d4009d588ac27e2ce7a773c880",
        "Sources/Narration.swift": "1e8b139c378bc1e5b034fcbd1574df264882584813e06849a31bf4bd5c034bde",
        "Sources/OriginalControls.swift": "8735039bca679721bee7c44b874dee87070d6637610998971eed5618efaaf0eb",
        "Sources/OriginalExtras.swift": "5c2652eeeb439de3d0089bea755672061a21ef956febf6d9a2b03de23fffb634",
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
        "Sources/Reading.swift": "351bbc94a51024249ce69ba35050437f644c864ad9382e91a93e7593369a20a0",
        "Sources/RenderBudget.swift": "1b4d01a4532c0f4f0003f2a4330a6a959eed25e7b8faac251eb3df14e4bf37ab",
        "Sources/RenderCore.swift": "00732aa115c9ed6555fa7ef1282bcac2620baae5cbfe555ac481ab7831f1d76e",
        "Sources/SaveBank.swift": "70e04435880abefa8fe0e58a65b1be075f75785acc128f661f04ca4f7e8b1ccc",
        "Sources/SaveTransfer.swift": "ccefdf9c883cbe71bcc5232b07d28d325248e0f223aec229203a2dc0f79ab885",
        "Sources/SceneExport.swift": "e4b3c5c9c359dc94fef695dd0cf6e3add4f400f8c9baba4b357b343cba41c2db",
        "Sources/Settings.swift": "c17a26581cf490ff7fd60f927397fb45d7f9bc196d44a87c5e456816f3a96327",
        "Sources/SharedModelStore.swift": "d0244b5dfcc2d9aae34a1f2c4b12b232ac9683bc79044ff63d4c058def74dc75",
        "Sources/Shelf.swift": "2cc238e7ea586511a1caeef5d235ad3500f071d17952d9a07037b76b586562af",
        "Sources/ShelfInteraction.swift": "ae439da68998aabf3256972d51c236154d21e76c5c7b04e81dc09d2063f8ae06",
        "Sources/ShelfPaging.swift": "d3a013dd223315a63de4e7d7768005219b6131c1420c8f5d2c5ec6c2ca2cdedf",
        "Sources/SimulatorChecks.swift": "c50d4e3a518d75a5cad7d788c48fc7a28e8271bbfeb40279c436a2eeacf2eeea",
        "Sources/SpeechQueue.swift": "eb706d2d86f0084849bd51f8703f6c5ee890f3a5f12b7ce35ebc62e9a1e14284",
        "Sources/SpeechWorkshop.swift": "b735a700d625554848a572e5802f45e6690bc305a390752c5e27acc251c8b0bd",
        "Sources/Stage.swift": "e3ee1495a63eec56e037c283378c69bb38f6e26047cf48ce1b26d4210ff79275",
        "Sources/StorageActions.swift": "2ea2dc018ade5d55ab53c405c032fee380f0b19e2fd2a7b5928714703f3146a1",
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
        "Tests/FairiesUITests.swift": "5d8fd2eaef57a214947292f106095eb0e623c70a9ab00b43167ca71af792cf67",
        "ja.lproj/AppShortcuts.strings": "bfaa408c61a7bf2bb0232ce9a6e94758990b786f6233c096027fbd24b098de60",
        "ja.lproj/InfoPlist.strings": "2943cbd0c1975727fb62a507a7092fb676244b721f7d84ad11407e1fd8b44410",
        "ja.lproj/Localizable.strings": "6aca0c295f76565a91a2af014e7211d4b57d76512b8f1e639077fc5ebb1841e6",
        "zh-Hans.lproj/AppShortcuts.strings": "2c1fd67c528f57b426e23757d127c822b41104803c38246c34d3a99d1de33a3c",
        "zh-Hans.lproj/InfoPlist.strings": "c94881c2584ce570a39a6059dd4c39a9ddee388b68bf8a45d35a7136f544dbe2",
        "zh-Hans.lproj/Localizable.strings": "4c10988f19fb8802e203b50e5a57c3546c16fbe2858b7b87f011e4ddc1b3c19d"
}
    need(set(found)==set(pins)|{"run_photos.py"} and all(found.get(k)==v for k,v in pins.items()),
         "unaudited source or resource")
    bridge=(root/"Sources/SimulatorChecks.swift").read_text("utf8")
    need(all(bridge.count("try await SyntheticRenderCheck."+name+"(in:paths)")==1
             for name in ("precisionProof","orientationProof","grdProof","ornamentProof")) and
         'OrnamentPixels.error(actual:actual,reference:control' in bridge and
         'PictureMarkup(page:page,language:language,source:UIImage(cgImage:source))' in bridge and
         'for code in 1...8 {' in bridge and 'components(view,expected:size)==expected' in bridge and
         'components(frame,expected:size)==expected' in bridge and 'GRDRamp.samplesInPNG(png)' in bridge and
         'PrintedOracle.matches(pixels,plate:plate)' in bridge and 'await MainActor.run { editionChecks=outcome }' in bridge and
         'try verifyPlate(samples,badge:badge' in bridge and 'reference != samples' in bridge,
         "missing add-only export and sample verification")
    ui=(root/UI_FILE).read_text("utf8")
    need(tuple(re.findall(r"\bfunc\s+(test\w+)\s*\(",ui))==TESTS,"test inventory mismatch")
    need('"-SpeechLocalMandarin","NO"' in ui and '"FAIRIES_SIMULATOR_PROFILE"' in ui and
         '"-SessionCheck"' in ui and '"-RenderProof","-PhotoProof"' in ui and
         'ui.tap("choice-export",minSide:44)' in ui and 'ui.tap("choice-hide",minSide:44)' in ui and
         'proof(ui,"HUD-off clean-hidden")' in ui and 'proof(ui,"HUD-on clean-visible")' in ui and
         'ui.tap("art-collection",minSide:44)' in ui and 'canvas.doubleTap()' in ui and
         'let canvas=artZoom(100,ui)' in ui and 'let hiddenSheet=artZoom(300,ui)' in ui and
         '"art-edition-sheet"' in ui and '"art-edition-original"' not in ui and
         'hiddenSheet.coordinate(withNormalizedOffset:' in ui and
         'XCTAssertFalse((button.value as? String)==expected' in ui and
         'Screen(edition:true)' in ui and 'app.launchArguments.append("-EditionProof")' in ui and
         'XCTAssertEqual(report,"p3-ok axis-ok grd-ok ornament-ok"' in ui and
         '"choice-export","clean-visible"' in ui and
         'savedEdition("art-edition-export","printed-page2-257x149",ui)' in ui and
         'savedEdition("art-edition-export","printed-page10-257x149",ui)' in ui and
         'savedEdition("art-edition-export","plate_page2-257x149",ui)' in ui and
         'savedEdition("art-edition-original-export","page2-514x298",ui)' in ui and
         'savedEdition("art-edition-original-export","page10-514x298",ui)' in ui and
         'savedEdition("art-edition-export","plate_page10-257x149",ui)' in ui and
         'XCTSkip' not in ui,"unexpected isolation or interaction")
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
            *["-only-testing:"+TARGET+"/"+TARGET+"/"+m for m in selection()],
            "-derivedDataPath",str(scratch/"DerivedData"),"-resultBundlePath",str(result),
            "-jobs","3","COPY_PHASE_STRIP=NO","STRIP_INSTALLED_PRODUCT=NO"]


def matches_device(machine,device,runtime):
    expected=runtime.split(".iOS-",1)[1].replace("-",".")
    return (machine["platform"]=="iOS Simulator" and machine["deviceId"].upper()==device
            and (machine["osVersion"]==expected or machine["osVersion"].startswith(expected+".")))


def verify_result(summary,details,device,runtime):
    need(summary.get("result")=="Passed" and summary.get("totalTestCount")==len(selection()) and
         summary.get("passedTests")==len(selection()) and summary.get("failedTests")==0 and
         summary.get("skippedTests")==0 and summary.get("expectedFailures",0)==0 and
         not summary.get("testFailures"),"tests did not pass exactly once each")
    reports=summary["devicesAndConfigurations"]
    need(len(reports)==1 and reports[0]["passedTests"]==len(selection()) and reports[0]["failedTests"]==0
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
    need(Counter(executed)==Counter(selection()),"unexpected, duplicate or missing test")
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


"""Inserted into the disposable geometry-only simulator runner."""


def photos_setup(device,tag,device_type,runtime,scratch,sim):
    import plistlib
    need(tag.startswith("PhotoProbe-") and str(uuid.UUID(tag[11:]))==tag[11:] and
         runtime.startswith("com.apple.CoreSimulator.SimRuntime.iOS-26-"),
         "dedicated new iOS simulator required")
    args=invocation(device,scratch)
    need(args[:2]==["xcodebuild","test"] and "-sdk" in args and
         args[args.index("-sdk")+1]=="iphonesimulator","simulator SDK expected")
    args[1]="build-for-testing"
    args.extend(["-showBuildTimingSummary","COMPILER_INDEX_STORE_ENABLE=NO"])
    args=[argument for argument in args if not argument.startswith("-only-testing:")]
    args[args.index("-resultBundlePath")+1]=str(scratch/"Photo-build.xcresult")
    output=photo_command(subprocess.run,args,cwd=ROOT,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,
                          text=True,errors="replace",timeout=2400 if device_type.startswith(
                              "com.apple.CoreSimulator.SimDeviceType.iPad-") else 1500)
    if output.returncode:
        raise subprocess.CalledProcessError(output.returncode,"photo-stage-8")
    app=scratch/"DerivedData/Build/Products/Debug-iphonesimulator/Fairies.app"
    need(app.is_dir() and app.resolve().is_relative_to(scratch.resolve()) and
         (app/"Info.plist").resolve().parent==app.resolve(),"invalid simulator product")
    info=plistlib.loads((app/"Info.plist").read_bytes())
    bundle="local.fairies.reader"
    need(info["CFBundleIdentifier"]==bundle and info.get("CFBundleSupportedPlatforms")==["iPhoneSimulator"]
         and info.get("NSPhotoLibraryAddUsageDescription") and "NSPhotoLibraryUsageDescription" not in info,
         "only a local simulator application with add-only access is permitted")
    check_created(sim,device,tag,device_type,runtime,booted=True)
    sim("install",device,str(app),timeout=240)
    check_created(sim,device,tag,device_type,runtime,booted=True)
    sim("privacy",device,"grant","photos-add",bundle)
    check_created(sim,device,tag,device_type,runtime,booted=True)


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
    print("Build profile-v1",json.dumps(data,separators=(",",":")),flush=True)


def photo_stage(args):
    commands={("xcodebuild","-version"):1,("xcodebuild","-downloadComponent"):3,
              ("xcodebuild","build-for-testing"):8,("xcodebuild","test-without-building"):11}
    head=tuple(args[:2])
    if head in commands: return commands[head]
    if tuple(args[:4])==("xcrun","--no-cache","--sdk","iphonesimulator"): return 2
    if tuple(args[:4])==("xcrun","xcresulttool","get","test-results"):
        return {"summary":12,"tests":13}.get(args[4],0)
    if head==("xcrun","simctl") and len(args)>2:
        if args[2]=="list": return 4 if "available" in args else 5
        return {"create":6,"bootstatus":7,"install":9,"privacy":10,"shutdown":14,"delete":15}.get(args[2],0)
    return 0


def photo_edition(raw, attempt):
    """Only a contiguous prefix from one actual XCTest method is diagnostic."""
    test="testManagementComparesRawAndCleanPNG"
    if type(attempt) is not int or attempt not in (1,2) or test not in TESTS:
        return None
    # Do not attach stray output from setup, a different case or a retry.
    case=re.compile(r"^Test Case '-\["+re.escape(TARGET+"."+TARGET)+
                    r" (test[A-Za-z0-9_]+)\]' (started\.|(?:passed|failed) \([0-9]+\.[0-9]+ seconds\)\.)$")
    stamp=re.compile(r"PNGEDITION-V1 (0|[1-9][0-9]?) (0|[1-9][0-9]{0,6})")
    seen=active=False
    times=[]
    for line in (raw or "").splitlines():
        line=line.strip()
        if line.startswith("Test Case '"):
            match=case.fullmatch(line)
            active=bool(match and match[1]==test and match[2]=="started.")
            if active and seen:return None
            seen=seen or active
            continue
        if not line.startswith("PNGEDITION-V1"):continue
        item=stamp.fullmatch(line)
        if not (active and item and int(item[1])==len(times)<44):return None
        ms=int(item[2])
        if ms>1500000 or (times and ms<times[-1]) or (not times and ms):return None
        times.append(ms)
    if not times:return None
    return [attempt,len(times),times]


"""Numeric-only interaction checks shared by the isolated runner and receipt reader."""
from hashlib import sha256
import json
import re

CATALOGUE_ROUTES = (
    (55, 56, 2, 45, 3, 52, 48, 54, 52, 45, 17, 45, 18, 45, 1, 57),
    (58, 55, 56, 19, 45, 20, 45, 21, 45, 1, 57),
    (55, 56, 9, 45, 10, 45, 11, 45, 12, 45, 13, 45, 14, 45, 15, 45, 1, 57),
    (55, 56, 16, 45, 4, 45, 5, 45, 6, 45, 7, 45, 8, 45, 1, 57),
    (55, 56, 22, 45, 23, 45, 24, 45, 25, 45, 26, 45, 27, 45, 28, 45, 1, 57),
    (55, 56, 29, 45, 30, 45, 31, 45, 32, 45, 33, 45, 34, 45, 35, 45, 1, 57),
    (55, 56, 36, 45, 37, 45, 38, 45, 39, 45, 40, 45, 41, 45, 42, 45, 1, 57),
    (55, 56, 17, 50, 49, 50, 53, 52, 51, 48, 53, 44, 51, 43, 52, 49, 45, 1, 57),
    (55, 56, 17, 47, 45, 1, 57),
    (55, 56, 17, 46, 45, 1, 57),
)


def catalogue_require(value):
    if not value:
        raise ValueError("unmatched catalogue interaction evidence")


def catalogue_json(value):
    return json.dumps(value, ensure_ascii=True, separators=(",", ":"))


def catalogue_summary(stamp, revision, run, family, model, runtime, version, xcode, attempt,
                      workflow, marks, spans, events):
    """Use a commit/run-bound digest, never the generated simulator tag or identifier."""
    check = catalogue_require
    check(type(stamp) is str and re.fullmatch(r"[a-f0-9]{64}", stamp))
    check(type(revision) is str and re.fullmatch(r"[a-f0-9]{40}", revision))
    check(type(run) is int and 0 < run < 10**20 and type(workflow) is int and 1 <= workflow <= 9999)
    check(family in ("iPhone", "iPad") and type(attempt) is int and
          (attempt == 1 or (attempt == 2 and family == "iPhone")))
    check(type(runtime) is str and re.fullmatch(r"com\.apple\.CoreSimulator\.SimRuntime\.iOS-26(?:-[0-9]+){1,2}", runtime))
    short = runtime.split("iOS-")[-1].replace("-", ".")
    check(type(version) is str and re.fullmatch(r"26(?:\.[0-9]+){1,2}", version) and
          (version == short or version.startswith(short + ".")))
    check(type(xcode) is str and re.fullmatch(r"26(?:\.[0-9]+){1,2}", xcode))
    device = 1 if family == "iPhone" else 2
    selected_routes=[CATALOGUE_ROUTES[TESTS.index(name)-4] for name in selection() if TESTS.index(name)>=4]
    expected_count=sum(len(route) for route in selected_routes)
    check(type(marks) is list and len(marks) == 2*len(selection()) and type(spans) is list and len(spans) == len(selected_routes))
    check(type(events) is list and len(events) == expected_count)
    order = []
    for i in range(0, 2*len(selection()), 2):
        start, finish = marks[i:i + 2]
        check(all(type(item) is list and len(item) == 2 and all(type(v) is int for v in item)
                  for item in (start, finish)))
        check(start[1] == 1 and finish == [start[0], 2])
        order.append(start[0])
    check(sorted(order) == sorted(TESTS.index(m)+1 for m in selection()))
    cursor = 0
    controls = set()
    for number, span in zip((m - 4 for m in order if m > 4), spans, strict=True):
        steps = CATALOGUE_ROUTES[number - 1]
        check(type(span) is list and len(span) == 4 and all(type(v) is int for v in span) and
              span == [number, cursor, cursor + len(steps), 1])
        for position, target in enumerate(steps, 1):
            row = events[cursor]
            check(type(row) is list and len(row) == 9 and all(type(v) is int for v in row))
            check(row[:4] == [device, number, position, target])
            width, height, dx, dy, gap = row[4:]
            check(439 <= min(width, height) <= max(width, height) <= 99999)
            if (number, position) in ((1, 8), (8, 11)):
                check(0 < dx < 1000 and 0 < dy < 1000)
            else:
                check(dx == dy == 0)
            if (number, position) == (1, 8):
                check(44 <= gap and 10 * gap <= min(width, height))
            else:
                check(gap == 0)
            controls.add(target)
            cursor += 1
    check(cursor == expected_count and controls == {i for batch in selected_routes for i in batch})
    identity = [stamp, revision, run, family, model, runtime, version, xcode, attempt,
                workflow, marks, spans, events]
    seal = sha256(catalogue_json(identity).encode("ascii")).hexdigest()
    return [seal, workflow, attempt, spans, events]


def catalogue_read(raw):
    # Read the complete XCTest stdout, without passing it to the receipt reader.
    # Cases may execute in any order, but each action belongs to one open case.
    check = catalogue_require
    item = re.compile(r"^CatalogStep-v1 ([12],(?:[1-9]|10),[1-9][0-9]?,[1-9][0-9]?(?:,[0-9]{1,5}){5})$")
    case = re.compile(r"^Test Case '-\[" + re.escape(TARGET + "." + TARGET) +
                      r" (test[A-Za-z0-9_]+)\]' (started\.|(passed|failed) \([0-9]+\.[0-9]+ seconds\)\.)$")
    marks, events, spans = [], [], []
    active = None
    first = 0
    if isinstance(raw, bytes):
        raw = raw.decode("utf8", "replace")
    for part in (raw or "").splitlines():
        line = part.strip()
        boundary = case.fullmatch(line)
        if boundary:
            check(boundary[1] in selection() and len(marks) < 2*len(selection()))
            index = TESTS.index(boundary[1]) + 1
            if not boundary[3]:
                check(active is None)
                active = index
                first = len(events)
                marks.append([index, 1])
            else:
                check(active == index and boundary[3] == "passed")
                if index > 4:
                    spans.append([index - 4, first, len(events), 1])
                marks.append([index, 2])
                active = None
        elif line.startswith("CatalogStep-v1"):
            match = item.fullmatch(line)
            check(match and len(events) < 148 and active is not None)
            values = [int(v) for v in match[1].split(",")]
            check(values[1] == active - 4 and values[2] == 1 + len(events) - first)
            events.append(values)
    check(active is None)
    return marks, spans, events


def catalogue_emit(raw, attempt, family, runtime, summary, context):
    stamp, model, xcode = context
    revision = os.environ.get("GITHUB_SHA", "")
    run = os.environ.get("GITHUB_RUN_ID", "")
    workflow = os.environ.get("GITHUB_RUN_ATTEMPT", "")
    catalogue_require(re.fullmatch(r"[1-9][0-9]{0,19}", run) and
                      re.fullmatch(r"[1-9][0-9]{0,3}", workflow) and model in MODELS[family])
    version = summary["devicesAndConfigurations"][0]["device"]["osVersion"]
    # verify_result has already matched this one XCResult to the simulator
    # created for the job. The family is also checked against every XCUI tap.
    proof = catalogue_summary(stamp, revision, int(run), family, model, runtime, version, xcode,
                              attempt, int(workflow), *catalogue_read(raw))
    print("Catalog-selected-v1", catalogue_json(proof), flush=True)


def photo_methods(raw,attempt,emit=True):
    # Scan before the generic 65-line excerpt truncates any early XCTest starts.
    if isinstance(raw,bytes): raw=raw.decode("utf8","replace")
    marks=[]
    case=re.compile(r"^Test Case '-\["+re.escape(TARGET+"."+TARGET)+
                    r" (test[A-Za-z0-9_]+)\]' (started\.|(passed|failed) \([0-9]+\.[0-9]+ seconds\)\.)$")
    for line in (raw or "").splitlines():
        match=case.fullmatch(line.strip())
        if match and match[1] in TESTS:
            marks.append([TESTS.index(match[1])+1,{None:1,"passed":2,"failed":3}[match[3]]])
    if emit:
        print("Photo cases-v1",json.dumps([attempt,len(marks),marks[:32]],separators=(",",":")),flush=True)
        edition=photo_edition(raw,attempt)
        if edition is not None:print("Photo edition-v1",json.dumps(edition,separators=(",",":")),flush=True)
    return any(phase==1 for _,phase in marks)


def photo_excerpt(raw,attempt):
    if isinstance(raw,bytes): raw=raw.decode("utf8","replace")
    if photo_methods(raw,attempt,False): excerpts(raw)


def photo_fault(raw,category):
    if isinstance(raw,bytes): raw=raw.decode("utf8","replace")
    markers=(r"\.swift:\d+:\d+: error:",r"linker command failed|undefined symbols for architecture",
             r"no space left on device",r"failed to install|unable to install",
             r"failed to launch|unable to launch|FBSOpenApplicationServiceErrorDomain",
             r"runner exited|lost connection to testmanagerd|runner crashed",
             r"^Test Suite .{1,120} started at ",r"timed out|timeout")
    numbers=[len(re.findall(pattern,raw or "",re.I|re.M)) for pattern in markers]
    print("Photo fault-v1",json.dumps([category,numbers],separators=(",",":")),flush=True)


def photo_command(call,args,*,timeout,attempt=1,**options):
    import time
    category=photo_stage(args)
    started=time.monotonic_ns()
    def note(state,code):
        cost=(time.monotonic_ns()-started)//1000000
        row=[category,attempt,timeout,state,cost,code]
        print("Photo phase-v1",json.dumps(row,separators=(",",":")),flush=True)
    note(1,0)
    try:
        result=call(args,timeout=timeout,**options)
    except subprocess.TimeoutExpired as exc:
        note(4,-1)
        if category==8: build_metrics(exc.stdout,8,0,attempt,(time.monotonic_ns()-started)//1000000)
        if category in (8,11): photo_fault(exc.stdout,category)
        if category==11: photo_methods(exc.stdout,attempt)
        raise subprocess.TimeoutExpired("photo-stage-"+str(category),timeout,output=exc.stdout) from None
    except subprocess.CalledProcessError as exc:
        note(3,exc.returncode)
        raise subprocess.CalledProcessError(exc.returncode,"photo-stage-"+str(category)) from None
    except (OSError,ValueError,TypeError):
        note(5,-1)
        raise
    code=getattr(result,"returncode",0)
    note(2 if code==0 else 3,code)
    if category==8: build_metrics(getattr(result,"stdout",""),8,0,attempt,(time.monotonic_ns()-started)//1000000)
    if code and category in (8,11): photo_fault(result.stdout,category)
    if category==11: photo_methods(result.stdout,attempt)
    return result


def execute_tests(family,device,tag,device_type,runtime,scratch,read,sim,context):
    for attempt in (1,2):
        command=invocation(device,scratch,attempt)
        command[1]="test-without-building"
        bundle=command[command.index("-resultBundlePath")+1]
        need(not Path(bundle).exists(),"result bundle already exists")
        try:
            outcome=photo_command(subprocess.run,command,attempt=attempt,cwd=ROOT,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,
                                   text=True,errors="replace",timeout=4100)
        except subprocess.TimeoutExpired as failure:
            photo_excerpt(failure.stdout or b"",attempt)
            raise
        photo_excerpt(outcome.stdout,attempt)
        def report(kind):
            return json.loads(read("xcrun","xcresulttool","get","test-results",kind,"--path",bundle))
        summary=report("summary")
        if family=="iPhone" and attempt==1 and outcome.returncode==65:
            try:
                retry=startup_failure(summary,report("tests"),outcome.stdout,device,runtime)
            except (subprocess.SubprocessError,ValueError,OSError):
                retry=False
            if retry:
                print("Catalog-retry-v1 [1,65]",flush=True)
                print("XCTest startup failure",json.dumps(dict(attempt=attempt,exitCode=outcome.returncode,
                      runner=TARGET+"-Runner",failure=AX_FAILURE,totalTestCount=1,**AX_COUNTS),sort_keys=True),
                      flush=True)
                check_created(sim,device,tag,device_type,runtime,booted=True)
                sim("shutdown",device)
                sim("bootstatus",device,"-b",timeout=600)
                check_created(sim,device,tag,device_type,runtime,booted=True)
                continue
        if type(summary.get("totalTestCount")) is int and summary["totalTestCount"]>0:
            explain(summary,outcome.returncode)
        else:
            counts={k:(summary[k] if type(summary.get(k)) is int and 0<=summary[k]<=100000 else None)
                    for k in ("passedTests","failedTests","skippedTests","totalTestCount")}
            counts["result"]=summary.get("result") if summary.get("result") in ("Failed","Passed") else "Unknown"
            print("Result",outcome.returncode,json.dumps(counts,sort_keys=True),flush=True)
        if outcome.returncode: raise subprocess.CalledProcessError(outcome.returncode,"photo-stage-11")
        verified=verify_result(summary,report("tests"),device,runtime)
        catalogue_emit(outcome.stdout,attempt,family,runtime,summary,context)
        return verified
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
    ACTIVE_FAMILY=family
    selection()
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
        return photo_command(subprocess.check_output,args,cwd=ROOT,text=True,timeout=timeout,stderr=subprocess.PIPE).strip()
    def sim(*args,timeout=125):
        return read("xcrun","simctl",*args,timeout=timeout)
    compiler=read("xcodebuild","-version")
    print("Fixture",stamp,compiler,flush=True)
    xcode=compiler.splitlines()[0].removeprefix("Xcode ")
    def component(*args,timeout):
        reply=photo_command(subprocess.run,args,cwd=ROOT,stdin=subprocess.DEVNULL,stdout=subprocess.PIPE,
                             stderr=subprocess.STDOUT,text=True,errors="replace",timeout=timeout)
        return reply.returncode,reply.stdout
    installed=require_metal(component)
    print("Metal compiler ready", "after setup" if installed else "preinstalled", flush=True)
    before=available_devices(sim)
    title,device_type,runtime=select_hardware(before,family)
    print("Using",title,runtime,flush=True)
    tag="PhotoProbe-"+str(uuid.uuid4())
    device=str(uuid.UUID(sim("create",tag,device_type,runtime))).upper()
    need(all(row["udid"].upper()!=device for rows in before["devices"].values() for row in rows),
         "simulator was already present")
    check_created(sim,device,tag,device_type,runtime)
    try:
        sim("bootstatus",device,"-b",timeout=600)
        with TemporaryDirectory(prefix="neutral-xc-") as temp:
            scratch=Path(temp)
            photos_setup(device,tag,device_type,runtime,scratch,sim)
            print("Running geometry XCTest on",title,flush=True)
            executed=execute_tests(family,device,tag,device_type,runtime,scratch,read,sim,(stamp,title,xcode))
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
