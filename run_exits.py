"""Explicit exit and restart in disposable simulators. No device build, export, uploads or credentials."""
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
BRANCH="refs/heads/ci/engine-exits"
WORKFLOW=".github/workflows/exits.yml"
MANIFEST="exits-files.json"
MODELS={"iPhone": ("iPhone 17 Pro",),
        "iPad": ("iPad Pro 11-inch (M5)","iPad Pro 11-inch (M4)",
                 "iPad Pro 13-inch (M5)","iPad Pro 13-inch (M4)")}
TESTS=('testFirstTitleExit', 'testFirstReaderExit', 'testIITitleExit', 'testIIReaderExit', 'testWindTitleExit', 'testWindReaderExit', 'testIIITitleExit', 'testIIIReaderExit')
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
    "Settings.bundle/Root.plist": "98c36c00b2dec72adf89a67f6d8a2ab00074c24f58ac87fcbb06c37ccc2abce2",
    "Settings.bundle/ja.lproj/Root.strings": "79163cfc99aca97820c1c8d702b4e87e89388558406fdfc72d1fd60bb86b0b80",
    "Settings.bundle/zh-Hans.lproj/Root.strings": "fcfc19c6b78caa577dacd600f80c1c989e9a822a0967130c925d48a57a9d39da",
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
    need(all(name in LOCALE_HASHES or name in {"Sources/HalfRows.h","run_exits.py","Info.plist",WORKFLOW,UI_FILE,"Content/README.txt",
                      "Assets.xcassets/Contents.json","Assets.xcassets/AppIcon.appiconset/Contents.json",
                      "Assets.xcassets/AppIcon.appiconset/Icon.png","Settings.bundle/Root.plist",
                      "Fairies.xcodeproj/project.pbxproj","Fairies.xcodeproj/xcshareddata/xcschemes/Fairies.xcscheme",
                      "Fairies.xcodeproj/xcshareddata/xcschemes/FairiesChecks.xcscheme"}
             or re.fullmatch(r"Sources/[A-Za-z0-9_]+\.(?:swift|metal)",name) for name in found),"unexpected file")
    pins={
        ".github/workflows/exits.yml": "97ca02e77e7ba8e2f85b3c993943630d8efc49e377fde8cc619b3a1b37916a2b",
        "Assets.xcassets/AppIcon.appiconset/Contents.json": "d93f046527ef836abb9875ec1ef3465b1230a7e414c00e54e07ed03b2d085159",
        "Assets.xcassets/AppIcon.appiconset/Icon.png": "9087966712ca2febc19ed98adc3d20848e9d95d0f40b88497fdace4a08f8fc92",
        "Assets.xcassets/Contents.json": "a3393322cd7b4c1e0aa93bebe09abaa91ad891290d1225b0b5d10b5c6f216025",
        "Content/README.txt": "3c40a334e05f222ece551e4c5fe3b49b13e9bd67e5fc00d5d5b3a914b80deaea",
        "Fairies.xcodeproj/project.pbxproj": "1bdeacf575d65869cd2f6dfac0902fe29c4524a96169ac4c8c3b9b157b14c0de",
        "Fairies.xcodeproj/xcshareddata/xcschemes/Fairies.xcscheme": "327d032bfb0d52c3aac6bebf0a229c077666d6200e034af868f96249dbd64264",
        "Fairies.xcodeproj/xcshareddata/xcschemes/FairiesChecks.xcscheme": "5506067408b959486064e8b1abed5b1f63f9e74dd4789653c41d52818993ad5b",
        "Info.plist": "98594b46f1259379f17321c6649793f076ab7417b73ec0d9b73d9446c932201a",
        "Settings.bundle/Root.plist": "98c36c00b2dec72adf89a67f6d8a2ab00074c24f58ac87fcbb06c37ccc2abce2",
        "Settings.bundle/ja.lproj/Root.strings": "79163cfc99aca97820c1c8d702b4e87e89388558406fdfc72d1fd60bb86b0b80",
        "Settings.bundle/zh-Hans.lproj/Root.strings": "fcfc19c6b78caa577dacd600f80c1c989e9a822a0967130c925d48a57a9d39da",
        "Sources/AdaptiveFrame.swift": "87dcbaabcded8002117b1a9d038f6750af1414e2b01f6e9462c185ca69376247",
        "Sources/AdaptiveLayout.swift": "f928f7aee2361b03a36a272a0df2d3906f240443eea60457435233d52c523773",
        "Sources/ArtCollection.swift": "26024614d43957b844f54a322ff0ab97f3679bc22871b79f2e9b27fd3df7b18d",
        "Sources/ArtworkMenu.swift": "223dc2a2d368f07504e21964b274928b56b6d377c9681ea2b77cd8fe984ca58c",
        "Sources/AudioRack.swift": "1b4077c41ac4c2d6d81b08e521dee75be8f92835947475ba973f0734c1eef1ff",
        "Sources/AutomaticMeter.swift": "2adb8829c38b77b851c2d50a9b1060bc0f21e8e95bd27a0b857fe28ff831c990",
        "Sources/CanvasGPU.metal": "f846fd3835732995b9713e566fc11e2571ec0191ceeae54ad785c99871a9c38c",
        "Sources/ClassicCover.swift": "6df4b4cbd30145ea4e84a8d101e33bd778bdd1fa0d0f1505d19b835cdd8b25f9",
        "Sources/ClassicFiles.swift": "a8ea09395dfdef13e198327f4604da6966f6dafc5bc41b4ea419595262057141",
        "Sources/ClassicReader.swift": "736c2714a07f2ee63d1a98be940c071820a018cc0c04c6d48e9cacc2cb6da32b",
        "Sources/ClassicSkin.swift": "91dd50b06e39a1b1b90780d62334387f0ea48557982eb0b785671dd769cfacd5",
        "Sources/CloudSaveLedger.swift": "d732c753177c7674718f03ba297c7b6c100624e1d8734deacc184606f9c623a5",
        "Sources/CloudSaves.swift": "338abb0c8a876d4d0fb252cbd5b0352f7ad0011dd059860edeb86fee87510127",
        "Sources/Demo.swift": "fd0e7ea5edecef596bea664876e9a54973e4cc0af7b7564006e2fff1709f9bac",
        "Sources/ExportGrid.swift": "03933d536501a95761343e35d4dc6d6b943977dc961875a2dbad83f2a7e7fc83",
        "Sources/FairiesApp.swift": "9ecfec1ef76a842c56f221210ff4fee0499c3c3032c79551447f146c8c8b9e35",
        "Sources/FilmPlayer.swift": "28e8bb9152e836c2e800b07c0cde091c9d62817e1cd2e000603e621d6b5cc33f",
        "Sources/HalfRows.h": "707d712b80f3fcd7539aa5c6ebc5db9717c42d9faabc6316902590579e6311e2",
        "Sources/IllustratedPage.swift": "588fc232f08e4b4baf6271a24455498d6c3be22b3e91a30a9b297be3a3abe258",
        "Sources/InterfaceText.swift": "f9f0346780d9ff8b4b9f64caf7c539ebb7d9e082a4d34b70d79cc2d3b038ccce",
        "Sources/Library.swift": "67ff8e5221970bd50e34880b3f3e37f55dc5e7775ff1f149e736f2b591dbad5a",
        "Sources/LiveVoiceOutput.swift": "e7eb49b695fe826abfab5a48ab50177d5525d5ab7f6d53dbbd279d96439b7752",
        "Sources/MediaPaths.swift": "8dcc65c19eeaf5c628716f4ef5a8ac07f907c98ed75b581b4e5fe647e27b310d",
        "Sources/MediaStage.swift": "7fa8e742cfc7a46d33539b455f92d0154197c5c3e4559e8302931f8494440914",
        "Sources/MediaVolumeFeedback.swift": "a0a654cfa826a7af415b9ade1755ef1de85bfd6231c69a093eb3fed0d24f9799",
        "Sources/MenuWorkarea.swift": "589bca1f02c4b7b966c05605a7b21a78568875a01f732fd88583575d9fb9c84f",
        "Sources/MetalStage.swift": "59d89ce9559576e4b776963d005fb5c43248c093f4d20c7286ca8e1d789c1d59",
        "Sources/Narration.swift": "1e8b139c378bc1e5b034fcbd1574df264882584813e06849a31bf4bd5c034bde",
        "Sources/OriginalControls.swift": "c747be8887e2062b2cffee537c6eff5744b3f9b8f180b80306803c9e7d2e9469",
        "Sources/OriginalExtras.swift": "40f447ecc809af2f06d4e3ba5b78fa2e3e8595c13d498d51cdff84e4ce56aa86",
        "Sources/OriginalPanels.swift": "d0c3c9281e7876eaa8996a94101b48adb29d78abb0cb1572203569bdecdb4c7a",
        "Sources/OriginalSettings.swift": "1f92f0ab05df1ff9e9ea340818e8d6f2a121dad995b452224fe9198ab6e177e7",
        "Sources/OutsideControls.swift": "3486ad0754379553e522a75835731674d19331fec1263d9a06e487374478eb4c",
        "Sources/PacGraphic.swift": "fe691e03e704dad8b674d4b8eedfd413e5ca94798f8cef119e0e501d4c178e0a",
        "Sources/PackInstaller.swift": "ad7cbf6f56393123da4394ae6c13b378bdf5ccd68af5d24e274f7acd45cdb47b",
        "Sources/PortraitRoom.swift": "3a607083d5220f8c61b279e0b0be0ff56b1ca7dd75d3d8485308002a3b45ba68",
        "Sources/Preferences.swift": "31a8496bb25e88128ca3118d8ddbfa4c371c723b91a2a1af5b3ebceef850561a",
        "Sources/ProfileDocuments.swift": "a3843b8ced6d22385af620bf8bd2cd8c103d3f1220ef4af4d534aef6db0243dd",
        "Sources/ProfileStore.swift": "43a2633840d5b1ad418405ff93932d151071558b034063a74d0e965fa4e8bb75",
        "Sources/ProgressJournal.swift": "cad7e45b98007647d02c298047fff83b03055db6ebc01584b0ec29750408b1cf",
        "Sources/ReaderCore.swift": "62ad77611dbe7e251375d9e34a61a6314aeb9501eacfef8f0e3f3c7642d8595c",
        "Sources/ReaderInput.swift": "b58778abecc911700c71b0468f563bfc91e9df91239e81ca3c3a10f7b49f1e1b",
        "Sources/Reading.swift": "16015154ff4549ed7972a3000ec3ca7507c1e9b4602fffab4a44105ca6aaba82",
        "Sources/RenderBudget.swift": "1b4d01a4532c0f4f0003f2a4330a6a959eed25e7b8faac251eb3df14e4bf37ab",
        "Sources/RenderCore.swift": "00732aa115c9ed6555fa7ef1282bcac2620baae5cbfe555ac481ab7831f1d76e",
        "Sources/SaveBank.swift": "70e04435880abefa8fe0e58a65b1be075f75785acc128f661f04ca4f7e8b1ccc",
        "Sources/SaveTransfer.swift": "bf09a728ce9b8a65cfe978b0246294aea0676de70642fcc9a3051b543676b2af",
        "Sources/SceneExport.swift": "e4b3c5c9c359dc94fef695dd0cf6e3add4f400f8c9baba4b357b343cba41c2db",
        "Sources/Settings.swift": "95c9b0598c01b1a03e2c1d83a96040188da49aafebdf7eef20544d51a11ad0be",
        "Sources/SharedModelStore.swift": "d0244b5dfcc2d9aae34a1f2c4b12b232ac9683bc79044ff63d4c058def74dc75",
        "Sources/Shelf.swift": "30fde7397a8b5051a6d2e3bd0a191e1a66700ca53348ed3cbc0b213568f39e1e",
        "Sources/ShelfInteraction.swift": "ae439da68998aabf3256972d51c236154d21e76c5c7b04e81dc09d2063f8ae06",
        "Sources/ShelfPaging.swift": "d3a013dd223315a63de4e7d7768005219b6131c1420c8f5d2c5ec6c2ca2cdedf",
        "Sources/SimulatorChecks.swift": "84814feb6ad00e92268bdc91d65ef6bd333313eb1833439d266442728923d9d0",
        "Sources/SpeechQueue.swift": "e0f207e700b81008f36b3915f49a9150e746626aee6e86e2d4b2c9cdf9ff749d",
        "Sources/SpeechWorkshop.swift": "865d7a1c17aba40081a938688b148f00ba2d76c2afb5163b0b848ac7b7f75f33",
        "Sources/Stage.swift": "8203fa7623dcc8c0396fa49f5b5e60e8bd598736ca3030c21466cd52afb4bc30",
        "Sources/StorageActions.swift": "2cab0bd35d0de91e589a5220acdec978931512c7c3daee0be026d31e9bbd7160",
        "Sources/StorageRequests.swift": "bc3ab39ccce56d6915b688e468524b87e755c2b29f9b22879db8d575252cac11",
        "Sources/StorageShortcuts.swift": "1b4ae3087623ddee959bb81b9b7dba094daee16e10d003d474e7a19cc2993692",
        "Sources/Story.swift": "a10abaef5b94a88072599f410860b2eace52e02117eaf2f19b8fdd25c27f4b92",
        "Sources/StoryArt.swift": "d75d1d543d07573f8a54362228da5ec197f1f0ae453dc07ea341eeb1110382b2",
        "Sources/StoryCollection.swift": "1b7f54c9ff55e235ad93f6d033983d61e777416df0685a4e1849943221115cbc",
        "Sources/StoryDecoder.swift": "b55d45b189e484d675cad7467347a841a5fd440cf96bd03ae6914863bad4b5cf",
        "Sources/StoryIndex.swift": "fccca69d6753e6439a5e67b82fa42b6dba89810a9b69578818a770961efebe45",
        "Sources/StoryProgram.swift": "73a83e98143d291e336f8f0b517a3100611d7b5a19d8ee12d5e8d363098e87b0",
        "Sources/StoryStage.swift": "36ce72d2665fe661951a4a1a2c81619f6787668bdad9ae2c05b82233290f5bb9",
        "Sources/StoryTheme.swift": "7a0f1a74af75025965057fa2e2d4be84539478af08c0aab5da77d111d8e77224",
        "Sources/SubtitlePages.swift": "70a56263a5b6fa244387d6a3280c38383140d249b632947641e045744be9ffbc",
        "Sources/SystemSound.swift": "51bc983aca6d857a1532c107695b0f36fa7fef29b9de982b5d4dcbba45476e12",
        "Sources/VSANETalker.swift": "629af63ee3fcfa0605b2fa244fd131e5c567a855e0aeefa43e60f4698fe369b1",
        "Sources/VSAudio.swift": "14cd887abfc09571e15340115435adbe34c071c10e7bb73bf8cd8e98c5a2c8b1",
        "Sources/VSContour.swift": "f73bb36f5c591b3ad807544fedd7fc0e52dc2757dc567e7d029c6853ff8bd08d",
        "Sources/VSCoreMLVocoder.swift": "52efd36c8cbaa8a9724e959bc8824b84b2659cf5d80f3402ace941f071b39ce1",
        "Sources/VSHostTables.swift": "fe7e11ca59c2b0059e675392b7c08a899b493970911b0c481a66188d9348eeee",
        "Sources/VSInstaller.swift": "09ba9e6517d090833cc4757339c19e81d97bb43e36abe4e1994a734d6955d39c",
        "Sources/VSKVPrefix.swift": "29a8aab244b07b6e666b3f7f9ff71dae176589380d436d082ffbf9f85b2dfd90",
        "Sources/VSModelImport.swift": "8d130028145ee2ea7a3039e0262c9d83069a2b21fa5cf1ecde3d58dcb6379bf0",
        "Sources/VSNPY.swift": "dcad058f564dcf6fd79b9d8c2bf9072af007dd2522265ea3057d6e1111a807d8",
        "Sources/VSProsody.swift": "37a5f3f4106668f23c4fa6bf46b903714a5eb013488ca22602396730e8b7b18f",
        "Sources/VSQwenANEEngine.swift": "a990c05da005cfa65ccf7e2a30ebcafa6cddca1275db3213e2e1f45dcafd9790",
        "Sources/VSQwenBreak.swift": "fa2599bbf972da200d0ef34b82f109dd3e6e68e460d75cfab2eaadb64a0a7507",
        "Sources/VSQwenMel.swift": "9c241806cb3803c1537bce628de252793009b7ec9aed941032e4415ec64f6616",
        "Sources/VSQwenSilence.swift": "f13e26aef08e02e76dfd0f79b373dc413f0354e245863b3209bdb7a0172b3816",
        "Sources/VSQwenStreamTrim.swift": "f43c0582961ba8c64908a4e0d296da25a392a737f051560f3e6c5c59c22ca09f",
        "Sources/VSQwenVoiceFiles.swift": "aeb1e52cabc34cec299692d8ddbc810cab2ee5631b7145e96c9e0cbc5ad565ba",
        "Sources/VSReference.swift": "6b886f9caba0647da178520f1cdf4b08a984c55e52b7fd643b8c971cf92fa966",
        "Sources/VSSampler.swift": "5357e1745eab69fc3f0132026fe52c40f5ad342af76e95d488e8603188ca9108",
        "Sources/VSSpeaker.swift": "0b758b7b3b6f86c6b9c5bd6e567301d6086fd7d70a0a032a70775005c814acfb",
        "Sources/VSSynthesis.swift": "7f435b0b98ea6d859e9d3c966c5451cf1b88f7db0ad64e2465f9c6112ce4d58e",
        "Sources/VSTokenizer.swift": "5e6107f37ba04b4f61e91898e650e60ba7ad2e0f778733dcd50772129d89f5b9",
        "Sources/VSTrial.swift": "dcb70dd07ca1117a1b419def468d80780614b13dd5fc5b9a3cf41665b749b6a0",
        "Sources/VSVocoderHead.swift": "ef1e3c5737014165be95f1e6d3cef2eb94c69186e703f70ace892dddb5d9eada",
        "Sources/VSVoiceCache.swift": "d15ab694c79086e24ed86f453c8d52199779d89d9d9358583a18c60cc77ff78a",
        "Sources/VSWeights.swift": "1153eb961ea4bd9b135feeda5a7355e56494dd5947cebc74050c570cb7eecdf6",
        "Sources/Visual.swift": "3e01815b95d9aaf06166ab176b8d906d5847eb5b6b00828d4f4b3341b6c90c2e",
        "Sources/VolumeMeterBounds.swift": "0f252875995cf6d00c75b12d1c753c8a08f8f08acfdecc39dc470ad6c21ba1cc",
        "Tests/FairiesUITests.swift": "c89f01220e78e4d91b0db2ece088535bf567f3989c33dde735da087ebd705dd3",
        "ja.lproj/AppShortcuts.strings": "bfaa408c61a7bf2bb0232ce9a6e94758990b786f6233c096027fbd24b098de60",
        "ja.lproj/InfoPlist.strings": "2943cbd0c1975727fb62a507a7092fb676244b721f7d84ad11407e1fd8b44410",
        "ja.lproj/Localizable.strings": "6aca0c295f76565a91a2af014e7211d4b57d76512b8f1e639077fc5ebb1841e6",
        "zh-Hans.lproj/AppShortcuts.strings": "2c1fd67c528f57b426e23757d127c822b41104803c38246c34d3a99d1de33a3c",
        "zh-Hans.lproj/InfoPlist.strings": "c94881c2584ce570a39a6059dd4c39a9ddee388b68bf8a45d35a7136f544dbe2",
        "zh-Hans.lproj/Localizable.strings": "4c10988f19fb8802e203b50e5a57c3546c16fbe2858b7b87f011e4ddc1b3c19d"
}
    need(set(found)==set(pins)|{"run_exits.py"} and all(found[k]==v for k,v in pins.items()),
         "unexpected exit input")
    need(set(listed)=={"tests","files"},"unexpected fixture metadata")
    ui=(root/UI_FILE).read_text("utf8")
    need(tuple(re.findall(r"\bfunc\s+(test\w+)\s*\(",ui))==TESTS and len(set(TESTS))==8 and
         re.findall(r"final class (\w+)\s*:\s*XCTestCase",ui)==["FairiesUITests"],"wrong methods")
    need(all(x in ui for x in ('"-SessionCheck"','"-ExitReceipt"','"-SpeechLocalMandarin","NO"',
         "FAIRIES_EXIT_PREVIOUS","FAIRIES_SIMULATOR_PROFILE","UUID().uuidString","XCTAssertNotEqual(pid,newPID)",
         "app.wait(for:.notRunning,timeout:18)","已取消退出","previous-line","resume-auto",
         "EXIT-PROBE verified","EXIT-PROBE restored","EXIT-FRAME","Blank screen after relaunch")) and
         ui.count("restoredFrame(restored)")==2 and ui.count(".screenshot()")==1 and
         all(x not in ui for x in ("XCTSkip","XCTExpectFailure","XCTAttachment","addUIInterruptionMonitor",
                                  ".terminate(","-UITestDemo",".write(",".pngData(",".pngRepresentation")),"unapproved shortcut")
    shelf=(root/"Sources/Shelf.swift").read_text("utf8")
    need("guard onApplicationExit != nil else {" in shelf and "guard completeReturnHome() else { return }" in shelf,
         "missing callback or home guards")
    screen=(root/"Sources/FairiesApp.swift").read_text("utf8")
    need(screen.count("_ = atexit {")==1 and "guard shelf.exitCommitted else { return }" in screen
         and "if witness { NeutralExitReceipt.prepare() }" in screen,"missing normal-exit receipt")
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

    thread=threading.Thread(target=collect,name="exit-xcode",daemon=True)
    thread.start()
    stage="build"
    seen=set()
    count=0
    current_case=None
    active_probe=False
    test_line=re.compile(r"^Test Case .{0,200}?\b("+"|".join(map(re.escape,TESTS))+r")\b.{0,10}?\b(started|passed|failed)\b")
    print("Exit live build started",flush=True)
    try:
        while True:
            now=time.monotonic()
            if now>=limit:
                raise subprocess.TimeoutExpired(command,timeout,output=bytes(output))
            if now>=heartbeat:
                print("Exit heartbeat",stage,"elapsed",int(now-start),"lines",count,flush=True)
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
            event=None
            if line.startswith(("SwiftCompile ","SwiftDriver ","CompileSwift ")):
                event="compiling"
            elif line.startswith(("Ld ","LinkStoryboards ")):
                event="linking"
            elif line.startswith(("Testing started","Test Suite ")):
                event="testing"
            elif line.startswith("Test Case "):
                match=test_line.match(line)
                active_probe=bool(match and match[2]=='started')
                if match:
                    current_case=match[1]
                    event=current_case+" "+match[2]
            elif current_case and line.startswith("EXIT-"):
                stage_row=re.fullmatch(r"EXIT-PROBE (armed|cancelled|write-refused|committing|terminated|verified|restored)",line.strip())
                frame=re.fullmatch(r"EXIT-FRAME ([1-9]\d{2,3}) ([1-9]\d{2,3}) ([1-9]\d{1,2})",line.strip())
                if active_probe and len(chunk)<=240:
                    # Only bounded, typed observations for the currently
                    # running method. Never alter the ordinary stage stream.
                    tag=re.escape(current_case)+r"\(\) "
                    step=r"(opening|armed|cancelled|write-refused|committing|terminated|verified|restored)"
                    key=r"(start|next-line|previous-line|resume|resume-auto|archive-list|exit|confirm|cancel|reader-menu|menu-tab-1|menu-actions|finish-session|panel-done|acknowledge)"
                    value=r"(?:x|-?[0-9]{1,8})"
                    box=value+r"(?:,"+value+r"){3}"
                    history=re.fullmatch(r"EXIT-HISTORY "+tag+r"(none|[A-Za-z]{1,30}\(\)) (none|"+step[1:-1]+r") (stopped|foreground|background|suspended|other)",line.strip())
                    boot=re.fullmatch(r"EXIT-BOOT "+tag+r"(initial|restart) (launch|foreground|window|receipt|ready)",line.strip())
                    touch=re.fullmatch(r"EXIT-TARGET "+tag+step+r" (dispatch|returned|reachable|detail) "+key+r" ([1-9][0-9]{0,4}) ("+box+r")",line.strip())
                    probe=re.fullmatch(r"EXIT-WINDOW "+tag+r"([1-9][0-9]{0,2}) (settle|state|proxy|exists|hit|frame|active|changed|stable) ([0-9]{1,7})",line.strip())
                    row=None
                    if probe and current_case+" stage terminated" in seen and current_case+" stage verified" not in seen:
                        row=("window",*probe.groups())
                    elif history and ((history[1]=="none" and history[2]=="none") or
                                    (history[1][:-2] in TESTS and history[2]!="none")):
                        row=("history",*history.groups())
                    elif boot:
                        row=("boot",*boot.groups())
                    elif touch and (touch[2]=="detail" or (touch[2]=="returned")==(touch[5]=="0,0,0,0")):
                        row=("target",*touch.groups())
                    if row:
                        print("Exit probe",current_case,*row,"elapsed",int(now-start),flush=True)
                if stage_row:
                    event=current_case+" stage "+stage_row[1]
                elif frame and int(frame[1])>int(frame[2]) and 10<int(frame[3])<=255:
                    event=current_case+" frame "+frame[1]+"x"+frame[2]+" contrast "+frame[3]
            elif "error:" in line or "XCTAssert" in line or "XCTFail" in line:
                event="diagnostic "+(current_case or stage.split()[0])
            if event and event not in seen:
                seen.add(event)
                stage=event
                print("Exit live",event,"elapsed",int(now-start),flush=True)
        try:
            code=process.wait(timeout=max(0,limit-time.monotonic()))
        except subprocess.TimeoutExpired:
            raise subprocess.TimeoutExpired(command,timeout,output=bytes(output)) from None
        print("Exit live xcodebuild exit",code,"elapsed",int(time.monotonic()-start),flush=True)
        return subprocess.CompletedProcess(command,code,output.decode("utf8","replace"))
    finally:
        if process.poll() is None:
            process.kill()
            process.wait()
        thread.join(timeout=2)


def execute_tests(family,device,tag,device_type,runtime,scratch,read,sim):
    for attempt in (1,2):
        check_created(sim,device,tag,device_type,runtime,booted=True)
        command=invocation(device,scratch,attempt)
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
        outcome.check_returncode()
        return verify_result(summary,report("tests"),device,runtime)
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
    tag="ExitProbe-"+str(uuid.uuid4())
    device=str(uuid.UUID(sim("create",tag,device_type,runtime))).upper()
    need(all(row["udid"].upper()!=device for rows in before["devices"].values() for row in rows),
         "simulator was already present")
    check_created(sim,device,tag,device_type,runtime)
    try:
        sim("bootstatus",device,"-b",timeout=600)
        with TemporaryDirectory(prefix="neutral-xc-") as temp:
            scratch=Path(temp)
            print("Running isolated exit XCTest on",title,flush=True)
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
