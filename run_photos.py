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
BRANCH="refs/heads/ci/engine-photos"
WORKFLOW=".github/workflows/photos.yml"
MANIFEST="photos-files.json"
MODELS={"iPhone": ("iPhone 17 Pro",),
        "iPad": ("iPad Pro 11-inch (M5)","iPad Pro 11-inch (M4)",
                 "iPad Pro 13-inch (M5)","iPad Pro 13-inch (M4)")}
TESTS=('testReaderExportsOnlySourcePixels', 'testChoiceExportsDoNotAnswer', 'testFocusedChoiceSurvivesHideAndExport', 'testManagementComparesRawAndCleanPNG')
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


def verify(root):
    found=inventory(root)
    listed=json.loads((root/MANIFEST).read_bytes())
    need(found==listed["files"] and listed["tests"]==list(TESTS),"stale simulator inventory")
    names=[p for p in found if p.startswith(".github/")]
    need(names==[WORKFLOW],"unexpected second workflow")
    need([p for p in found if p.startswith("Tests/")]==[UI_FILE],"unexpected test target")
    need([p for p in found if p.startswith("Content/")]==["Content/README.txt"],"unexpected content")
    need(found.get("Sources/HalfRows.h")=="707d712b80f3fcd7539aa5c6ebc5db9717c42d9faabc6316902590579e6311e2","native header changed")
    need(all(name in {"Sources/HalfRows.h","run_photos.py","Info.plist",WORKFLOW,UI_FILE,"Content/README.txt",
                      "Assets.xcassets/Contents.json","Assets.xcassets/AppIcon.appiconset/Contents.json",
                      "Assets.xcassets/AppIcon.appiconset/Icon.png","Settings.bundle/Root.plist",
                      "Fairies.xcodeproj/project.pbxproj","Fairies.xcodeproj/xcshareddata/xcschemes/Fairies.xcscheme",
                      "Fairies.xcodeproj/xcshareddata/xcschemes/FairiesChecks.xcscheme"}
             or re.fullmatch(r"Sources/[A-Za-z0-9_]+\.(?:swift|metal)",name) for name in found),"unexpected file")
    pins={
        ".github/workflows/photos.yml": "f7f2b8f09b59c64a217d9f80549c7da86a7469dd61bb78892f94d53e8ee38766",
        "Assets.xcassets/AppIcon.appiconset/Contents.json": "d93f046527ef836abb9875ec1ef3465b1230a7e414c00e54e07ed03b2d085159",
        "Assets.xcassets/AppIcon.appiconset/Icon.png": "9087966712ca2febc19ed98adc3d20848e9d95d0f40b88497fdace4a08f8fc92",
        "Assets.xcassets/Contents.json": "a3393322cd7b4c1e0aa93bebe09abaa91ad891290d1225b0b5d10b5c6f216025",
        "Content/README.txt": "3c40a334e05f222ece551e4c5fe3b49b13e9bd67e5fc00d5d5b3a914b80deaea",
        "Fairies.xcodeproj/project.pbxproj": "a0823d7673e27d5caa6b77af5f1432cf29f6b8e122854125b0e3a97a2ecd7611",
        "Fairies.xcodeproj/xcshareddata/xcschemes/Fairies.xcscheme": "327d032bfb0d52c3aac6bebf0a229c077666d6200e034af868f96249dbd64264",
        "Fairies.xcodeproj/xcshareddata/xcschemes/FairiesChecks.xcscheme": "5506067408b959486064e8b1abed5b1f63f9e74dd4789653c41d52818993ad5b",
        "Info.plist": "98594b46f1259379f17321c6649793f076ab7417b73ec0d9b73d9446c932201a",
        "Settings.bundle/Root.plist": "3f327fb32355980e8d22744e3e262df1c6df548b96e297f783e5eca84f43199c",
        "Sources/AdaptiveFrame.swift": "f6f87c88571ec7648360bf675d25b17cc2396a125e368149857753a30fa168f3",
        "Sources/AdaptiveLayout.swift": "f928f7aee2361b03a36a272a0df2d3906f240443eea60457435233d52c523773",
        "Sources/ArtCollection.swift": "c21ccb5188d02c1d3b7220aeb9e8213d0fee27e13f44f535b242fba69c7bcef6",
        "Sources/ArtworkMenu.swift": "55cea3522c4e3b19535083db5798bd91fb79d6298415f633fa9c2a3305e48855",
        "Sources/AudioRack.swift": "f2d439e9574a57dcaaa32a5a70ebac80c8cac9cc8265bf7cd2a669450055fd22",
        "Sources/AutomaticMeter.swift": "8438d50e0b28792deb43d56f2d0f31e22226d27468ee0fd081ad3f50df487d90",
        "Sources/CanvasGPU.metal": "f846fd3835732995b9713e566fc11e2571ec0191ceeae54ad785c99871a9c38c",
        "Sources/ClassicCover.swift": "f005f98df88b7434c62ac17dedceb0efa391bc3edafef39a64b5dfb424d0d088",
        "Sources/ClassicFiles.swift": "835872f2b301c877077e7a6f657d17f2efe0d07f1875cc1a7a3e7f92122ce29b",
        "Sources/ClassicReader.swift": "2bb132f977d21c88cb347e6a416f5b3ddd795538794351069892806f2dc4b821",
        "Sources/ClassicSkin.swift": "9b10fefdd2d75dbc56d15c8f78122ce5ab3d9b99a6afe36060a90e4abe99a4b9",
        "Sources/CloudSaveLedger.swift": "5a21bfa1605143795d3712e9d29bbf92169ac01db3a28a59ff0800a6e65b24f7",
        "Sources/CloudSaves.swift": "96c28dc6891ff4abd2487ec15fc577a84e3ded6f56ca1fcdacd24e1eacb7acd1",
        "Sources/Demo.swift": "e503bf51eb4c83160db7007b82b10839d9b51dc610f7d8167df143e345dbeed0",
        "Sources/ExportGrid.swift": "03933d536501a95761343e35d4dc6d6b943977dc961875a2dbad83f2a7e7fc83",
        "Sources/FairiesApp.swift": "0f31f97f47c48e91b4cae55d6cd74816fd27fa6c12f92ae228b01565fc8dd966",
        "Sources/FilmPlayer.swift": "cb98e63198b0a8e8c453fd9da0505fc5ac47082043ecc3643a71767c5e1881c1",
        "Sources/HalfRows.h": "707d712b80f3fcd7539aa5c6ebc5db9717c42d9faabc6316902590579e6311e2",
        "Sources/IllustratedPage.swift": "520fd22b0a74e90c0dc5fbb3b0da98d46e5b8e45dfc462bf721cc1d122a99161",
        "Sources/Library.swift": "c2c82845e2a51b256a411a2b46d05f790375a9a9fce27592d67b0e4c5e05d819",
        "Sources/MediaPaths.swift": "9466af12431d9503622822292242fedd5d1edd01b232115606a0262fe7a03e07",
        "Sources/MediaStage.swift": "c5da08373dffc659673438f2333b9945115538287e3de9e17c60c79d15b747c1",
        "Sources/MediaVolumeFeedback.swift": "a07dc839c49f7830dec4c3d95f7f64d36d25f7249fc638d145f8fa6bd4801aa8",
        "Sources/MenuWorkarea.swift": "589bca1f02c4b7b966c05605a7b21a78568875a01f732fd88583575d9fb9c84f",
        "Sources/MetalStage.swift": "89a0fb7d40f9c0f5ae20e2b3329e73b1f80b82c99b0f48e92d5cfb84e3a155df",
        "Sources/Narration.swift": "1e8b139c378bc1e5b034fcbd1574df264882584813e06849a31bf4bd5c034bde",
        "Sources/OriginalControls.swift": "ecac54ee87afbd41e637e033949a75979b1d25f74e265b5612535a653437ad75",
        "Sources/OriginalExtras.swift": "fb0790c8fa103e197902703741a36db15d294df39dcf2bd07269c69170f80cc7",
        "Sources/OriginalPanels.swift": "824bddcc8cc3f06f4d2bb2681ea90525666ad1244a311b0a1a977d049cf36662",
        "Sources/OriginalSettings.swift": "7e8d19adce3ebb1c77b38a777a6e53b7b5eca979a817222f954344357c883389",
        "Sources/OutsideControls.swift": "0c1e173434ab58fe0322b83df3c4c43565c53d01dda33d577fcb9940fd77e748",
        "Sources/PacGraphic.swift": "fe691e03e704dad8b674d4b8eedfd413e5ca94798f8cef119e0e501d4c178e0a",
        "Sources/PackInstaller.swift": "ad7cbf6f56393123da4394ae6c13b378bdf5ccd68af5d24e274f7acd45cdb47b",
        "Sources/PortraitRoom.swift": "cee2b64cffd7c6a22b3861f2e7e963db571fb4350f8d38d0de5556ec87f3a2b9",
        "Sources/Preferences.swift": "3db5c5452d3c398d82d8dd2d0483304fbbd5933d71505543e36ddba82d91eb9a",
        "Sources/ProfileDocuments.swift": "a3843b8ced6d22385af620bf8bd2cd8c103d3f1220ef4af4d534aef6db0243dd",
        "Sources/ProfileStore.swift": "43a2633840d5b1ad418405ff93932d151071558b034063a74d0e965fa4e8bb75",
        "Sources/ProgressJournal.swift": "75fc1789c9ca093d7e76b0db3874fad959a4e70840b89b7b08e264be2bd6e2e6",
        "Sources/ReaderCore.swift": "f20c0b4875de9d8046213bd3041529836a325e6511a9d13cda2bdd6cefa592db",
        "Sources/ReaderInput.swift": "1c41f7865fd03a0795723fd8db9a0ca4d769c09050ddab7aecd1f2d129dd464c",
        "Sources/Reading.swift": "18638b385d9a0d28f34b73827b2075099837d27c942bae66105e74134858655d",
        "Sources/RenderBudget.swift": "1b4d01a4532c0f4f0003f2a4330a6a959eed25e7b8faac251eb3df14e4bf37ab",
        "Sources/RenderCore.swift": "64b798327e73aac32bc285b6322a228628a436b9fbf514a6cb2eb49ef3cc9df6",
        "Sources/SaveBank.swift": "70e04435880abefa8fe0e58a65b1be075f75785acc128f661f04ca4f7e8b1ccc",
        "Sources/SaveTransfer.swift": "bf09a728ce9b8a65cfe978b0246294aea0676de70642fcc9a3051b543676b2af",
        "Sources/SceneExport.swift": "fb7f5c1aaab517329a84d103debaa2492d55918640e2f46d34425b174deb0368",
        "Sources/Settings.swift": "e621f653733e9a4f142581b00a376d6851abb21078d010d24fc55f7df1e0df8a",
        "Sources/SharedModelStore.swift": "d0244b5dfcc2d9aae34a1f2c4b12b232ac9683bc79044ff63d4c058def74dc75",
        "Sources/Shelf.swift": "e8f6553e88159bfc6152cafb80de071f5c3d837e42a331b1ee8c6dda4d0f5f3c",
        "Sources/ShelfInteraction.swift": "ae439da68998aabf3256972d51c236154d21e76c5c7b04e81dc09d2063f8ae06",
        "Sources/ShelfPaging.swift": "d3a013dd223315a63de4e7d7768005219b6131c1420c8f5d2c5ec6c2ca2cdedf",
        "Sources/SimulatorChecks.swift": "3fd5b08a195b2bb91a9414ca69fc6f1ed61d9907b55e9e6e2b88eda9540362e9",
        "Sources/SpeechQueue.swift": "94d66a7fdcc4e8ad99ca091a7ef90b1cd8a80a4f7edc60fbaeaf9e874cce29f1",
        "Sources/SpeechWorkshop.swift": "3dab5f8a75c0cf4381748593bdec707c63613630d75a5cd390e768480ab3039b",
        "Sources/Stage.swift": "ff7037ea69ce78ac8bb36595801b9d5f9551bacf0fc26c43b8cbf8539ad413be",
        "Sources/StorageActions.swift": "a0e841ac99632be9c1b6f9ed01c8b696291d42de99151b938fcd5ee894b6a5f3",
        "Sources/StorageRequests.swift": "bc3ab39ccce56d6915b688e468524b87e755c2b29f9b22879db8d575252cac11",
        "Sources/StorageShortcuts.swift": "1b4ae3087623ddee959bb81b9b7dba094daee16e10d003d474e7a19cc2993692",
        "Sources/Story.swift": "a10abaef5b94a88072599f410860b2eace52e02117eaf2f19b8fdd25c27f4b92",
        "Sources/StoryArt.swift": "d75d1d543d07573f8a54362228da5ec197f1f0ae453dc07ea341eeb1110382b2",
        "Sources/StoryCollection.swift": "1b7f54c9ff55e235ad93f6d033983d61e777416df0685a4e1849943221115cbc",
        "Sources/StoryDecoder.swift": "b55d45b189e484d675cad7467347a841a5fd440cf96bd03ae6914863bad4b5cf",
        "Sources/StoryIndex.swift": "3d0ef4bb963ad0f41263109b6ab5f85e7a80ebfa19d7e668db0662d8b10effed",
        "Sources/StoryProgram.swift": "73a83e98143d291e336f8f0b517a3100611d7b5a19d8ee12d5e8d363098e87b0",
        "Sources/StoryStage.swift": "36ce72d2665fe661951a4a1a2c81619f6787668bdad9ae2c05b82233290f5bb9",
        "Sources/StoryTheme.swift": "7a0f1a74af75025965057fa2e2d4be84539478af08c0aab5da77d111d8e77224",
        "Sources/SubtitlePages.swift": "072d5c312c073fef4ba2c75c21e334534544f6d8b8f476220f6572ef93543dd2",
        "Sources/SystemSound.swift": "b093bf21f37daf07707b93ae84e733a4182a51adc29bf79001e2d829a66f8ff9",
        "Sources/VSANETalker.swift": "629af63ee3fcfa0605b2fa244fd131e5c567a855e0aeefa43e60f4698fe369b1",
        "Sources/VSAudio.swift": "5b6028207c912b4130ff15457fc720b7105ad2a9d5c1b240c4fa0ed5cb3f08fa",
        "Sources/VSContour.swift": "f73bb36f5c591b3ad807544fedd7fc0e52dc2757dc567e7d029c6853ff8bd08d",
        "Sources/VSCoreMLVocoder.swift": "8235fdfb582beb3a839bc30757df0da7691d51ad6ff61c489faa1b679637977e",
        "Sources/VSHostTables.swift": "f61a63f92662a3ce4dc0439a5a9ba004a0e415b9755876da05b3b1079aaab4eb",
        "Sources/VSInstaller.swift": "ddcaaf3621728f977a6347993265d2fe5bd5978a93f7303b61f58ea32207344f",
        "Sources/VSKVPrefix.swift": "29a8aab244b07b6e666b3f7f9ff71dae176589380d436d082ffbf9f85b2dfd90",
        "Sources/VSModelImport.swift": "c7ee5c81d1a79d8bf509fbfefd9fb057465c99a20d4e3ada710655f9829e0c03",
        "Sources/VSNPY.swift": "dcad058f564dcf6fd79b9d8c2bf9072af007dd2522265ea3057d6e1111a807d8",
        "Sources/VSProsody.swift": "37a5f3f4106668f23c4fa6bf46b903714a5eb013488ca22602396730e8b7b18f",
        "Sources/VSQwenANEEngine.swift": "a990c05da005cfa65ccf7e2a30ebcafa6cddca1275db3213e2e1f45dcafd9790",
        "Sources/VSQwenBreak.swift": "fa2599bbf972da200d0ef34b82f109dd3e6e68e460d75cfab2eaadb64a0a7507",
        "Sources/VSQwenMel.swift": "7860a67a53cb28db68f42c637174425ba8207f49f15e522e6455fe00acae3950",
        "Sources/VSQwenSilence.swift": "f13e26aef08e02e76dfd0f79b373dc413f0354e245863b3209bdb7a0172b3816",
        "Sources/VSQwenStreamTrim.swift": "77dec3c9902456c21beb22a87f7bbfa56751c668f68393a66d330c6375467794",
        "Sources/VSQwenVoiceFiles.swift": "aeb1e52cabc34cec299692d8ddbc810cab2ee5631b7145e96c9e0cbc5ad565ba",
        "Sources/VSReference.swift": "6b886f9caba0647da178520f1cdf4b08a984c55e52b7fd643b8c971cf92fa966",
        "Sources/VSSampler.swift": "5357e1745eab69fc3f0132026fe52c40f5ad342af76e95d488e8603188ca9108",
        "Sources/VSSpeaker.swift": "49fdf14d882d2a423b53f619f79c7df71f6d8285a39e4314b6f4e8d9c0df742b",
        "Sources/VSSynthesis.swift": "b6eb437b0054c3a5b98350a2a1684b9097a1250cf81859add8ebae20f62e7df0",
        "Sources/VSTokenizer.swift": "f9b6fd27dfa2505dbb52ede9d8e3cae0ee4a3d46ae9806acd12f64dba3b6416b",
        "Sources/VSTrial.swift": "ef6d3ee8083d18381a78d52777c080cd63182a384359778765595b3790d01de7",
        "Sources/VSVocoderHead.swift": "ef1e3c5737014165be95f1e6d3cef2eb94c69186e703f70ace892dddb5d9eada",
        "Sources/VSVoiceCache.swift": "851df80c6e8a13cd4604c16af6055b16047cd49868dcc94cdc635d85b3082d55",
        "Sources/VSWeights.swift": "1153eb961ea4bd9b135feeda5a7355e56494dd5947cebc74050c570cb7eecdf6",
        "Sources/Visual.swift": "edd872490fc5b4c234a5fff2eb8c0cebe5d35ad72cccad1bfc1c275cd5d6e7ad",
        "Sources/VolumeMeterBounds.swift": "0f252875995cf6d00c75b12d1c753c8a08f8f08acfdecc39dc470ad6c21ba1cc",
        "Tests/FairiesUITests.swift": "6300b5151163c78e237cec4d50db529746b2451eff8f1a95e04d91fc99ba3299"
}
    need(set(found)==set(pins)|{"run_photos.py"} and all(found.get(k)==v for k,v in pins.items()),
         "unaudited source or resource")
    bridge=(root/"Sources/SimulatorChecks.swift").read_text("utf8")
    need(all(bridge.count("try await SyntheticRenderCheck."+name+"(in:paths)")==1
             for name in ("precisionProof","orientationProof","grdProof")) and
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
         'XCTAssertEqual(report,"p3-ok axis-ok grd-ok"' in ui and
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
    args=[argument for argument in args if not argument.startswith("-only-testing:")]
    args[args.index("-resultBundlePath")+1]=str(scratch/"Photo-build.xcresult")
    output=subprocess.run(args,cwd=ROOT,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,
                          text=True,errors="replace",timeout=1500)
    if output.returncode:
        excerpts(output.stdout)
        output.check_returncode()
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


def execute_tests(family,device,tag,device_type,runtime,scratch,read,sim):
    for attempt in (1,2):
        command=invocation(device,scratch,attempt)
        command[1]="test-without-building"
        bundle=command[command.index("-resultBundlePath")+1]
        need(not Path(bundle).exists(),"result bundle already exists")
        try:
            outcome=subprocess.run(command,cwd=ROOT,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,
                                   text=True,errors="replace",timeout=1500)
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
