"""Neutral menu, focus and render checks. No device build, export, uploads or credentials."""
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
BRANCH="refs/heads/ci/engine-nav-fixes-136-pad"
WORKFLOW=".github/workflows/navigation.yml"
MANIFEST="navigation-files.json"
MODELS={"iPhone": ("iPhone 17 Pro",),
        "iPad": ("iPad Pro 11-inch (M5)","iPad Pro 11-inch (M4)",
                 "iPad Pro 13-inch (M5)","iPad Pro 13-inch (M4)")}
TESTS=('testAboutKeepsTextChoiceAcrossRotationButNotNextVisit', 'testManualCanRestoreRailsWhileZoomedAndExitOneLevel', 'testLockedGalleryCannotExportAfterDraftCancelAndReveal', 'testBilingualChoiceRowsStaySeparatedAndDoNotLeakIntoEnd', 'testFailedManualRestoresWithoutDismissOrExtraPageAdvance', 'testFirstReaderFrameOpensMenuAndResumesAtSameLine', 'testTitleFirstPictureTapRestoresBothRailsAndTextState', 'testLaunchChoiceCancelResetThenConfirm', 'testShortTitleNeedsHorizontalScrollBothWays', 'testGenericMenuRapidReentryAndEditorOwnership', 'testGenericChapterRouteReturnsToExactEntry', 'testOriginalNestedHelpAndOpacityKeepsParent', 'testOriginalSettingsHelpAndSpeedViewer', 'testClassicDirectPanelsAndGroupReturn', 'testThirdTitleAndReaderEdgesSurviveRotation', 'testSaveCommentSingleKeysBurstAndReopen', 'testRapidGalleryPageChangesKeepExportOnCurrentPixels', 'testSavedFrameTwoEntrancesKeepSecondPageAndBlockSlots', 'testSettingsInsertZoomReturnsToSameTabAndReadingLine', 'testDesktopZoomAndPanReturnOnlyToNestedHelp')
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
    need(found==listed["files"] and listed["tests"]==list(TESTS) and listed["selected"]==SCOPES,"stale simulator inventory")
    names=[p for p in found if p.startswith(".github/")]
    need(names==[WORKFLOW],"unexpected second workflow")
    need([p for p in found if p.startswith("Tests/")]==[UI_FILE],"unexpected test target")
    need([p for p in found if p.startswith("Content/")]==["Content/README.txt"],"unexpected content")
    need(found.get("Sources/HalfRows.h")=="707d712b80f3fcd7539aa5c6ebc5db9717c42d9faabc6316902590579e6311e2","native header changed")
    need(all(found.get(path)==pin for path,pin in LOCALE_HASHES.items()),"changed or missing language resources")
    need(all(name in LOCALE_HASHES or name in {"Sources/HalfRows.h","run_navigation.py","Info.plist",WORKFLOW,UI_FILE,"Content/README.txt",
                      "Assets.xcassets/Contents.json","Assets.xcassets/AppIcon.appiconset/Contents.json",
                      "Assets.xcassets/AppIcon.appiconset/Icon.png","Settings.bundle/Root.plist",
                      "Fairies.xcodeproj/project.pbxproj","Fairies.xcodeproj/xcshareddata/xcschemes/Fairies.xcscheme",
                      "Fairies.xcodeproj/xcshareddata/xcschemes/FairiesChecks.xcscheme"}
             or re.fullmatch(r"Sources/[A-Za-z0-9_]+\.(?:swift|metal)",name) for name in found),"unexpected file")
    pins={
        ".github/workflows/navigation.yml": "c09ef0659d085bbf22df433e1d7ea1268b2f633490e263157b532ffd92ede768",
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
        "Sources/ArtworkMenu.swift": "23afd29ad9cf71d984f1127ee88f8c0120c14b1f2be325f12060fb8f9a601fee",
        "Sources/AudioRack.swift": "df502f103f307e741c9786ce543b5a198932e46aa5ff1c36bcbc7089f84ba5c3",
        "Sources/AutomaticMeter.swift": "81276e9f86a94cb469d7f44670a4919ec9a522d1d9183c8a3e5640bb8fa0f99d",
        "Sources/CanvasGPU.metal": "f846fd3835732995b9713e566fc11e2571ec0191ceeae54ad785c99871a9c38c",
        "Sources/ClassicCover.swift": "94f0d5f1e367d552638d2cacc882a85f43b815d4d091a585b6f138c1df01c8eb",
        "Sources/ClassicFiles.swift": "e5a903631ce043fbd5ee209720b6b65380650707476b8ad38aed68c1210c2248",
        "Sources/ClassicReader.swift": "c9215d5c9f20597152a279032d12f3420834b29e90db03a07a6665456af1f8b2",
        "Sources/ClassicSkin.swift": "8c219a18f11039f8a9750518530e382c611f181aaaf35641d89cf52517e7a608",
        "Sources/CloudSaveLedger.swift": "4d5de846bc18f6ee0c63d02647b63cbaa2718236edf97d37c075fe1f9e2074ac",
        "Sources/CloudSaves.swift": "d23fe3422b7c20333dc128b94695e1fa5eebe66dfac0c0482b12be1093faf6e4",
        "Sources/Demo.swift": "e5d281dbb0bc121c998dbfff847774e398e8b8a732d2bee9003b23ad82cfb7c1",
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
        "Sources/OriginalExtras.swift": "6a967050a1642bba6f222c6d34546020d94c32b965a26aa7eb49de592f6c5ef6",
        "Sources/OriginalPanels.swift": "d47f04d5797d401c4aaa9228620f3c7f893f82f02f4ba484f30044db7a19463b",
        "Sources/OriginalSettings.swift": "a4969c8d00549fd9bf526c8256b182ed2bebb4fd0186934d23f82fcec819ce34",
        "Sources/OutsideControls.swift": "69873e5d6c7501f58254f9218541dd36e2c16467085c25201d466d9a1c4de78b",
        "Sources/PacGraphic.swift": "fe691e03e704dad8b674d4b8eedfd413e5ca94798f8cef119e0e501d4c178e0a",
        "Sources/PackInstaller.swift": "ad7cbf6f56393123da4394ae6c13b378bdf5ccd68af5d24e274f7acd45cdb47b",
        "Sources/PortraitRoom.swift": "38f2d84500dc6d3f9941eb2ddc45a843f27bdc1f0c20f3470282071426733efe",
        "Sources/Preferences.swift": "31a8496bb25e88128ca3118d8ddbfa4c371c723b91a2a1af5b3ebceef850561a",
        "Sources/ProfileDocuments.swift": "709b5986cd3bc246ee9935b7fa6460b8602059453ca0147346d665bf80019c3b",
        "Sources/ProfileStore.swift": "43a2633840d5b1ad418405ff93932d151071558b034063a74d0e965fa4e8bb75",
        "Sources/ProgressJournal.swift": "cad7e45b98007647d02c298047fff83b03055db6ebc01584b0ec29750408b1cf",
        "Sources/ReaderCore.swift": "62ad77611dbe7e251375d9e34a61a6314aeb9501eacfef8f0e3f3c7642d8595c",
        "Sources/ReaderInput.swift": "f9e44294cf39cee0c30af5d034543b55c31b5f9d4e44f1c3de2c51f785903ecc",
        "Sources/Reading.swift": "5756ad8a284337c5cf0b31f0fc323d10743c1bda28e8b2b590590bf67fb1a66b",
        "Sources/RenderBudget.swift": "1b4d01a4532c0f4f0003f2a4330a6a959eed25e7b8faac251eb3df14e4bf37ab",
        "Sources/RenderCore.swift": "00732aa115c9ed6555fa7ef1282bcac2620baae5cbfe555ac481ab7831f1d76e",
        "Sources/SaveBank.swift": "70e04435880abefa8fe0e58a65b1be075f75785acc128f661f04ca4f7e8b1ccc",
        "Sources/SaveTransfer.swift": "ccefdf9c883cbe71bcc5232b07d28d325248e0f223aec229203a2dc0f79ab885",
        "Sources/SceneExport.swift": "e4b3c5c9c359dc94fef695dd0cf6e3add4f400f8c9baba4b357b343cba41c2db",
        "Sources/Settings.swift": "c17a26581cf490ff7fd60f927397fb45d7f9bc196d44a87c5e456816f3a96327",
        "Sources/SharedModelStore.swift": "d0244b5dfcc2d9aae34a1f2c4b12b232ac9683bc79044ff63d4c058def74dc75",
        "Sources/Shelf.swift": "87fcc47fab4ca32506113342bf990affe64ab3373260e70a066d73d886f5dd4d",
        "Sources/ShelfInteraction.swift": "ae439da68998aabf3256972d51c236154d21e76c5c7b04e81dc09d2063f8ae06",
        "Sources/ShelfPaging.swift": "d3a013dd223315a63de4e7d7768005219b6131c1420c8f5d2c5ec6c2ca2cdedf",
        "Sources/SimulatorChecks.swift": "43aae87b864846d113a3924e4661fa8f6f0876f82af18a44d42140bbfb437fe0",
        "Sources/SpeechQueue.swift": "eb706d2d86f0084849bd51f8703f6c5ee890f3a5f12b7ce35ebc62e9a1e14284",
        "Sources/SpeechWorkshop.swift": "b735a700d625554848a572e5802f45e6690bc305a390752c5e27acc251c8b0bd",
        "Sources/Stage.swift": "5151a49e498055829a8b440ce15cf78270e1ec1beec465969df9e25550a0e996",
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
        "Tests/FairiesUITests.swift": "7366f8086e5b22f58b6b8d90b46b41ac27a02824522eaf6504f2559e1da69a67",
        "ja.lproj/AppShortcuts.strings": "bfaa408c61a7bf2bb0232ce9a6e94758990b786f6233c096027fbd24b098de60",
        "ja.lproj/InfoPlist.strings": "2943cbd0c1975727fb62a507a7092fb676244b721f7d84ad11407e1fd8b44410",
        "ja.lproj/Localizable.strings": "6aca0c295f76565a91a2af014e7211d4b57d76512b8f1e639077fc5ebb1841e6",
        "zh-Hans.lproj/AppShortcuts.strings": "2c1fd67c528f57b426e23757d127c822b41104803c38246c34d3a99d1de33a3c",
        "zh-Hans.lproj/InfoPlist.strings": "c94881c2584ce570a39a6059dd4c39a9ddee388b68bf8a45d35a7136f544dbe2",
        "zh-Hans.lproj/Localizable.strings": "4c10988f19fb8802e203b50e5a57c3546c16fbe2858b7b87f011e4ddc1b3c19d"
}
    need(set(found)==set(pins)|{"run_navigation.py"} and all(found.get(k)==v for k,v in pins.items()),
         "unaudited fixture input")
    ui=(root/UI_FILE).read_text("utf8")
    need(tuple(re.findall(r"\bfunc\s+(test\w+)\s*\(",ui))==TESTS,"test list changed")
    need('"-SessionCheck"' in ui and '"-SpeechLocalMandarin", "NO"' in ui and
         '"FAIRIES_SIMULATOR_PROFILE"' in ui and 'UUID().uuidString' in ui and
         'window.screenshot().image' in ui and 'XCTAttachment' not in ui and 'XCTSkip' not in ui,
         "isolation, image assertion or test policy changed")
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
            "-only-testing:"+TARGET+"/"+TARGET,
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



def live_test(command, *, cwd, timeout, interval=45):
    import queue
    import threading
    import time

    start=time.monotonic()
    limit=start+timeout
    heartbeat=start+interval
    output=bytearray()
    pending=queue.SimpleQueue()
    process=subprocess.Popen(command,cwd=cwd,stdin=subprocess.DEVNULL,stdout=subprocess.PIPE,
                             stderr=subprocess.STDOUT)
    def collect():
        try:
            with process.stdout as pipe:
                for line in pipe:
                    pending.put(line)
        except Exception as failure:
            pending.put(failure)
        finally:
            pending.put(None)

    thread=threading.Thread(target=collect,name="navigation-xcode",daemon=True)
    thread.start()
    stage="build"
    seen=set()
    count=0
    current_case=None
    cw_step=0
    pd_id=0
    pd_cases={'testSettingsInsertZoomReturnsToSameTabAndReadingLine': 1, 'testDesktopZoomAndPanReturnOnlyToNestedHelp': 2, 'testSavedFrameTwoEntrancesKeepSecondPageAndBlockSlots': 3}
    last_ax=None
    ax_marker=re.compile('^NAV-AX (?:launch|settle|window|geometry|title-query|title|ready|unique|hit|touch|absent|list|locate|submenu|id|title-fallback|native-tap|cover) (?:other|start|resume|load|pick-page|settings|settings-tab-0|chapters|album|manage|update-pack|panel-done|title-picture|next-line|reader-menu|menu-tab-1|menu-tab-2|menu-tab-3|return-home|confirm|menu-saves|menu-load|switch-slots|game-settings|menu-gallery|gallery-count|menu-history|current-transcript|menu-library|chapter-search|menu-speakers|settings-tab-3|menu-chronicle|classic-save|next-page|save-19|save-and-stay|saved-pictures|saved-picture-19|view-slot-image|saved-frame-close|saved-frame-original|saved-frame-export|slot-comment-field|saved-frame-hide|saved-frame-text|saved-frame-label|saved-frame-sheet) [1-9][0-9]{0,3}$')
    # Only method-scoped integer fields from the four fixed diagnostics. A
    # missing, duplicate or malformed frame stops this stream, never XCTest.
    d1_names=("testOriginalSettingsHelpAndSpeedViewer","testShortTitleNeedsHorizontalScrollBothWays",
              "testThirdTitleAndReaderEdgesSurviveRotation","testTitleFirstPictureTapRestoresBothRailsAndTextState")
    d1_match=re.compile(rb"NAV-D1(?: (?:0|[1-9][0-9]{0,7})){9}\r?\n")
    d1_active=d1_serial=d1_ms=0
    def d1_valid(row):
        case,serial,phase,site,target,seen,n,stable,ms=row
        if case!=d1_active or not 1<=case<=4 or not 1<=serial==d1_serial+1<=768:return False
        if not 1<=site<=9999 or not d1_ms<=ms<=5400000 or n>99999 or stable>4:return False
        if (phase==1)!=(serial==1) or (phase!=26 and stable):return False
        if phase not in (6,22,23,24,25,26,42,62,96) and n:return False
        if phase in (1,4,5):return target==3 and seen==9
        if phase in (2,3,6):return target==3 and seen<=6 and (phase!=6 or n>0)
        if 20<=phase<=26:
            if case not in (3,4) or target not in (3,4):return False
            if phase<=21:return seen==9
            return n>0 and seen<=6 and (phase==22)==(seen!=target) and stable<n
        if phase==91:return target<=6 and seen<=6
        if phase in (92,93):return 1<=target<=4 and seen==9
        if target!=9 or seen!=9:return False
        if phase==42:return case==1 and 1<=n<=5
        if phase==62:return case==3 and 1<=n<=7
        if phase==96:return n>0
        return (phase in (7,8,90) or 10<=phase<=17 or 30<=phase<=35 or
                (40<=phase<=43,50<=phase<=56,60<=phase<=64,70<=phase<=75)[case-1])
    test_line=re.compile(r"^Test Case .{0,200}?\b("+"|".join(map(re.escape,TESTS))+r")\b.{0,10}?\b(started|passed|failed)\b")
    print("Navigation live build started",flush=True)
    try:
        while True:
            now=time.monotonic()
            if now>=limit:
                raise subprocess.TimeoutExpired(command,timeout,output=bytes(output))
            if now>=heartbeat:
                print("Navigation heartbeat",stage,"elapsed",int(now-start),"lines",count,flush=True)
                heartbeat=now+interval
            try:
                chunk=pending.get(timeout=max(0,min(limit,heartbeat)-now))
            except queue.Empty:
                continue
            if chunk is None:
                break
            if isinstance(chunk,Exception):
                raise chunk
            count+=1
            output.extend(chunk)
            # Never forward general compiler output, host paths, arguments,
            # test messages, credentials or device identifiers in live logs.
            line=chunk[:400].decode("utf8","replace").lstrip()
            if line.startswith("Test Case "):
                pd_case=test_line.match(line)
                pd_id=pd_cases.get(pd_case[1],0) if pd_case and pd_case[2]=="started" else 0
                pd_step=1 if pd_id==3 else 4
            elif pd_id and chunk.startswith(b"NAV-PD136 "):
                match_pd=re.fullmatch(rb"NAV-PD136 [1-3] [1-7](?: (?:0|[1-9][0-9]{0,5})){0,25}\r?\n",chunk)
                valid_pd=False
                if match_pd:
                    tag,phase,*pd=[int(n) for n in chunk.split()[1:]]
                    if tag==pd_id and (phase==pd_step or (phase==7 and pd_step==6)):
                        if phase==1:valid_pd=not pd
                        elif phase==2:
                            valid_pd=(len(pd)==4 and 0<=pd[1]<=pd[0]<=9999 and 1<=pd[0] and pd[2]<=min(pd[0],3))
                        elif phase==3:valid_pd=pd in ([0],[1])
                        else:valid_pd=pd==[0] or (len(pd)==25 and pd[0]==1 and max(pd[1:17])<=9999
                            and pd[12]<=511 and pd[13]<=1023 and pd[14]<=4 and max(pd[17:])<=10000
                            and pd[23]<=7 and pd[24]<=1)
                if valid_pd:
                    print("Navigation PD136",tag,phase,*pd,flush=True)
                    pd_step+=1
                    if phase>=6 or (phase==3 and pd==[0]):pd_id=0
                else:pd_id=0
            if line.startswith("Test Case "):
                cw_case=test_line.match(line)
                cw_step=1 if cw_case and cw_case[1]=="testGenericMenuRapidReentryAndEditorOwnership" and cw_case[2]=="started" else 0
            elif 1<=cw_step<=4 and chunk.startswith(b"NAV-CW136 "):
                match_cw=re.fullmatch(rb"NAV-CW136 ([1-4]) ([1-9][0-9]{2}) ([1-9][0-9]{2}) ([1-9][0-9]{1,2}) ([1-9][0-9]{1,2}) ([1-2][0-9]{5}(?:,(?:0|[1-9][0-9]{0,2})){8})\r?\n",chunk)
                emit_cw=False
                if match_cw and int(match_cw[1])==cw_step:
                    cap=[int(part) for part in match_cw[6].split(b",")]
                    if 131072<=cap[0]<=262143 and max(cap[1:])<=255:
                        print("Navigation CW136",*[int(match_cw[k]) for k in range(1,6)],*cap,flush=True)
                        emit_cw=True
                cw_step=cw_step+1 if emit_cw else 0
            if line.startswith("Test Case "):
                marker=test_line.match(line)
                d1_active=d1_serial=d1_ms=0
                if marker and marker[2]=="started" and marker[1] in d1_names:
                    d1_active=d1_names.index(marker[1])+1
            elif d1_active and chunk.startswith(b"NAV-D1"):
                if len(chunk)<=110 and d1_match.fullmatch(chunk):
                    row=[int(field) for field in chunk.split()[1:]]
                    if d1_valid(row):
                        d1_serial,d1_ms=row[1],row[-1]
                        print("Navigation D1",*row,flush=True)
                    else:d1_active=0
                else:d1_active=0
            event=None
            if line.startswith(("SwiftCompile ","SwiftDriver ","CompileSwift ")):
                event="compiling"
            elif line.startswith(("Ld ","LinkStoryboards ")):
                event="linking"
            elif line.startswith(("Testing started","Test Suite ")):
                event="testing"
            elif line.startswith("Test Case "):
                match=test_line.match(line)
                if match:
                    current_case=match[1]
                    last_ax=None
                    event=current_case+" "+match[2]
            elif current_case in ('testClassicDirectPanelsAndGroupReturn', 'testFirstReaderFrameOpensMenuAndResumesAtSameLine', 'testSavedFrameTwoEntrancesKeepSecondPageAndBlockSlots', 'testBilingualChoiceRowsStaySeparatedAndDoNotLeakIntoEnd', 'testOriginalNestedHelpAndOpacityKeepsParent', 'testSaveCommentSingleKeysBurstAndReopen', 'testSettingsInsertZoomReturnsToSameTabAndReadingLine', 'testShortTitleNeedsHorizontalScrollBothWays') and ax_marker.fullmatch(line.strip()):
                last_ax=line.strip()[7:]
            elif "error:" in line or "XCTAssert" in line or "XCTFail" in line:
                if last_ax is not None:
                    print("Navigation AX",current_case,last_ax,flush=True)
                    last_ax=None
                event="diagnostic "+(current_case or stage.split()[0])
            if event and event not in seen:
                seen.add(event)
                stage=event
                print("Navigation live",event,"elapsed",int(now-start),flush=True)
        try:
            code=process.wait(timeout=max(0,limit-time.monotonic()))
        except subprocess.TimeoutExpired:
            raise subprocess.TimeoutExpired(command,timeout,output=bytes(output)) from None
        print("Navigation live xcodebuild exit",code,"elapsed",int(time.monotonic()-start),flush=True)
        return subprocess.CompletedProcess(command,code,output.decode("utf8","replace"))
    finally:
        if process.poll() is None:
            process.kill()
            process.wait()
        thread.join(timeout=2)


SCOPES={'iPad': [['testGenericMenuRapidReentryAndEditorOwnership', 'testGenericChapterRouteReturnsToExactEntry'], ['testSettingsInsertZoomReturnsToSameTabAndReadingLine', 'testDesktopZoomAndPanReturnOnlyToNestedHelp', 'testSavedFrameTwoEntrancesKeepSecondPageAndBlockSlots']]}
FAMILY=None

def batch_cases(group):
    scope=SCOPES[FAMILY]
    need(type(group) is int and 1<=group<=len(scope),"invalid group")
    cases=scope[group-1]
    need(1<=len(cases)<=5 and all(c in TESTS for c in cases),"invalid membership")
    return tuple(cases)


def batch_invocation(device,scratch,attempt,group):
    cases=batch_cases(group)
    command=invocation(device,scratch,attempt)
    target="-only-testing:"+TARGET+"/"+TARGET
    need(command.count(target)==1,"ambiguous target")
    only=command.index(target)
    command[only:only+1]=[target+"/"+case for case in cases]
    pos=command.index("-resultBundlePath")+1
    basename=Path(command[pos]).name
    command[pos]=str(scratch/("group-"+str(group)+"-"+basename))
    return command


def verify_batch(summary,details,device,runtime,group):
    expected=batch_cases(group)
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


def run_batch(family,device,tag,device_type,runtime,scratch,read,sim,group):
    for attempt in (1,2):
        command=batch_invocation(device,scratch,attempt,group)
        bundle=command[command.index("-resultBundlePath")+1]
        need(not Path(bundle).exists(),"result bundle already exists")
        try:
            outcome=live_test(command,cwd=ROOT,timeout=5400)
        except subprocess.TimeoutExpired as failure:
            excerpts((failure.stdout or b"").decode("utf8","replace"))
            raise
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
        if outcome.returncode:
            reports=summary.get("devicesAndConfigurations",[])
            if (outcome.returncode==65 and summary.get("failedTests",0)>0 and len(reports)==1 and
                    matches_device(reports[0]["device"],device,runtime)):
                print("Navigation failed group",group,flush=True)
                return None
            outcome.check_returncode()
        return verify_batch(summary,report("tests"),device,runtime,group)
    raise AssertionError("unexpected simulator attempt")

def execute_tests(family,device,tag,device_type,runtime,scratch,read,sim):
    observed=[]
    failed=[]
    scope=SCOPES[family]
    expected=[method for group in scope for method in group]
    need(FAMILY==family and 0<len(expected)==len(set(expected)) and set(expected)<=set(TESTS),"unexpected test plan")
    for group in range(1,len(scope)+1):
        check_created(sim,device,tag,device_type,runtime,booted=True)
        print("Running navigation group",group,"of",len(scope),flush=True)
        executed=run_batch(family,device,tag,device_type,runtime,scratch,read,sim,group)
        if executed is None:
            failed.append(group)
            continue
        need(Counter(executed)==Counter(batch_cases(group)),"unexpected group membership")
        print("Navigation batch",json.dumps(dict(group=group,tests=executed),sort_keys=True),flush=True)
        observed.extend(executed)
    need(not failed and Counter(observed)==Counter(expected),"navigation failed or incomplete: "+str(failed))
    return observed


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
    global FAMILY
    need(family in SCOPES,"untargeted family")
    FAMILY=family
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
    tag="Navigation-"+str(uuid.uuid4())
    device=str(uuid.UUID(sim("create",tag,device_type,runtime))).upper()
    need(all(row["udid"].upper()!=device for rows in before["devices"].values() for row in rows),
         "simulator was already present")
    check_created(sim,device,tag,device_type,runtime)
    try:
        sim("bootstatus",device,"-b",timeout=600)
        with TemporaryDirectory(prefix="neutral-xc-") as temp:
            scratch=Path(temp)
            print("Running isolated navigation XCTest on",title,flush=True)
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
