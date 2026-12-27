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
BRANCH="refs/heads/ci/engine-navigation"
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


def verify(root):
    found=inventory(root)
    listed=json.loads((root/MANIFEST).read_bytes())
    need(found==listed["files"] and listed["tests"]==list(TESTS),"stale simulator inventory")
    names=[p for p in found if p.startswith(".github/")]
    need(names==[WORKFLOW],"unexpected second workflow")
    need([p for p in found if p.startswith("Tests/")]==[UI_FILE],"unexpected test target")
    need([p for p in found if p.startswith("Content/")]==["Content/README.txt"],"unexpected content")
    need(found.get("Sources/HalfRows.h")=="707d712b80f3fcd7539aa5c6ebc5db9717c42d9faabc6316902590579e6311e2","native header changed")
    need(all(name in {"Sources/HalfRows.h","run_navigation.py","Info.plist",WORKFLOW,UI_FILE,"Content/README.txt",
                      "Assets.xcassets/Contents.json","Assets.xcassets/AppIcon.appiconset/Contents.json",
                      "Assets.xcassets/AppIcon.appiconset/Icon.png","Settings.bundle/Root.plist",
                      "Fairies.xcodeproj/project.pbxproj","Fairies.xcodeproj/xcshareddata/xcschemes/Fairies.xcscheme",
                      "Fairies.xcodeproj/xcshareddata/xcschemes/FairiesChecks.xcscheme"}
             or re.fullmatch(r"Sources/[A-Za-z0-9_]+\.(?:swift|metal)",name) for name in found),"unexpected file")
    pins={
        ".github/workflows/navigation.yml": "7bfae9d76671579a57451c6b9f73ec0bfe8d0e8b383acf706d327c7b47fc3912",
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
        "Sources/ArtworkMenu.swift": "0c5cb575bea34738dd9dcec29acfef7d112bdd3ef78c2740d64d884970482fcf",
        "Sources/AudioRack.swift": "f2d439e9574a57dcaaa32a5a70ebac80c8cac9cc8265bf7cd2a669450055fd22",
        "Sources/AutomaticMeter.swift": "8438d50e0b28792deb43d56f2d0f31e22226d27468ee0fd081ad3f50df487d90",
        "Sources/CanvasGPU.metal": "f846fd3835732995b9713e566fc11e2571ec0191ceeae54ad785c99871a9c38c",
        "Sources/ClassicCover.swift": "dc4044f81b39c0fea8d16ec3e09b1a8182df937e438bc36c74a670e4502d6521",
        "Sources/ClassicFiles.swift": "dc4bf115e9acc29f6362e965f78a164b1c5d9096474c4c19163083563c0b6ad8",
        "Sources/ClassicReader.swift": "905b35588dfeeac2595cb4c04f2cd9ec30956519f2935b70d8311c2200c0efdd",
        "Sources/ClassicSkin.swift": "28b749008290ecc555ca44ebeb41aa7b4751b747a7a0a5f180c847b935a46e42",
        "Sources/CloudSaveLedger.swift": "5a21bfa1605143795d3712e9d29bbf92169ac01db3a28a59ff0800a6e65b24f7",
        "Sources/CloudSaves.swift": "96c28dc6891ff4abd2487ec15fc577a84e3ded6f56ca1fcdacd24e1eacb7acd1",
        "Sources/Demo.swift": "464bd9d81c4d0fd1cbf58ddfaac45e0bc2b976d3732f0752a38ea667d4e247b4",
        "Sources/ExportGrid.swift": "03933d536501a95761343e35d4dc6d6b943977dc961875a2dbad83f2a7e7fc83",
        "Sources/FairiesApp.swift": "0f31f97f47c48e91b4cae55d6cd74816fd27fa6c12f92ae228b01565fc8dd966",
        "Sources/FilmPlayer.swift": "4bbc52b22190e3db2643d6bc13d191b3b07a5aff4c3aa1e60f7d3a79f0eba604",
        "Sources/HalfRows.h": "707d712b80f3fcd7539aa5c6ebc5db9717c42d9faabc6316902590579e6311e2",
        "Sources/IllustratedPage.swift": "b06cb362f380a0f6aee188e79b32285571ad646cef805e4224d30326c203d410",
        "Sources/Library.swift": "c2c82845e2a51b256a411a2b46d05f790375a9a9fce27592d67b0e4c5e05d819",
        "Sources/MediaPaths.swift": "9466af12431d9503622822292242fedd5d1edd01b232115606a0262fe7a03e07",
        "Sources/MediaStage.swift": "c5da08373dffc659673438f2333b9945115538287e3de9e17c60c79d15b747c1",
        "Sources/MediaVolumeFeedback.swift": "a07dc839c49f7830dec4c3d95f7f64d36d25f7249fc638d145f8fa6bd4801aa8",
        "Sources/MenuWorkarea.swift": "589bca1f02c4b7b966c05605a7b21a78568875a01f732fd88583575d9fb9c84f",
        "Sources/MetalStage.swift": "89a0fb7d40f9c0f5ae20e2b3329e73b1f80b82c99b0f48e92d5cfb84e3a155df",
        "Sources/Narration.swift": "1e8b139c378bc1e5b034fcbd1574df264882584813e06849a31bf4bd5c034bde",
        "Sources/OriginalControls.swift": "ecac54ee87afbd41e637e033949a75979b1d25f74e265b5612535a653437ad75",
        "Sources/OriginalExtras.swift": "66d72653f1ed18e15a7255842b801b4acccea6b65dc21e42d067012636e05500",
        "Sources/OriginalPanels.swift": "a5d4ba70fca47e94c41d0831659b1f4c77833c578d88641cf34504deb9bfd811",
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
        "Sources/Reading.swift": "df9f004237c7d68ec68dccdad31d1a87661ab1134a9db83de6f0ffe8dd3c2c8c",
        "Sources/RenderBudget.swift": "1b4d01a4532c0f4f0003f2a4330a6a959eed25e7b8faac251eb3df14e4bf37ab",
        "Sources/RenderCore.swift": "64b798327e73aac32bc285b6322a228628a436b9fbf514a6cb2eb49ef3cc9df6",
        "Sources/SaveBank.swift": "70e04435880abefa8fe0e58a65b1be075f75785acc128f661f04ca4f7e8b1ccc",
        "Sources/SaveTransfer.swift": "bf09a728ce9b8a65cfe978b0246294aea0676de70642fcc9a3051b543676b2af",
        "Sources/SceneExport.swift": "fb7f5c1aaab517329a84d103debaa2492d55918640e2f46d34425b174deb0368",
        "Sources/Settings.swift": "e621f653733e9a4f142581b00a376d6851abb21078d010d24fc55f7df1e0df8a",
        "Sources/SharedModelStore.swift": "d0244b5dfcc2d9aae34a1f2c4b12b232ac9683bc79044ff63d4c058def74dc75",
        "Sources/Shelf.swift": "3b0a4f6cd8798a05f4f9c8b00f1e28c19dbe948ca7630c622b9afc8d70a8c1a0",
        "Sources/ShelfInteraction.swift": "ae439da68998aabf3256972d51c236154d21e76c5c7b04e81dc09d2063f8ae06",
        "Sources/ShelfPaging.swift": "d3a013dd223315a63de4e7d7768005219b6131c1420c8f5d2c5ec6c2ca2cdedf",
        "Sources/SimulatorChecks.swift": "84814feb6ad00e92268bdc91d65ef6bd333313eb1833439d266442728923d9d0",
        "Sources/SpeechQueue.swift": "94d66a7fdcc4e8ad99ca091a7ef90b1cd8a80a4f7edc60fbaeaf9e874cce29f1",
        "Sources/SpeechWorkshop.swift": "fbc5a80e42c914c828282b6a5d3084ba9bd1537797c12ddf1bcb11059ad311f1",
        "Sources/Stage.swift": "dc074c856ad42914dee092ec3a8ebcc1c07dd747cd7438cb8175ba2a1172a74a",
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
        "Sources/SubtitlePages.swift": "4d1b7a2dccfe61c96a4f7e6c989e96af2fbce25fe5fab36f1dafd9e42b4fb030",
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
        "Tests/FairiesUITests.swift": "824f7d610025c863666609cdee832de7fa47bdcda66fcb6be6b118b183573672"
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
                    event=current_case+" "+match[2]
            elif "error:" in line or "XCTAssert" in line or "XCTFail" in line:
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


def batch_cases(group):
    need(type(group) is int and group in (1,2) and len(TESTS)==20 and len(set(TESTS))==20,
         "unreviewed navigation partition")
    return TESTS[group-1::2]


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
    for group in (1,2):
        check_created(sim,device,tag,device_type,runtime,booted=True)
        print("Running navigation group",group,"of 2",flush=True)
        executed=run_batch(family,device,tag,device_type,runtime,scratch,read,sim,group)
        if executed is None:
            failed.append(group)
            continue
        need(Counter(executed)==Counter(batch_cases(group)),"unexpected group membership")
        print("Navigation batch",json.dumps(dict(group=group,tests=executed),sort_keys=True),flush=True)
        observed.extend(executed)
    need(not failed and Counter(observed)==Counter(TESTS),"navigation failed or incomplete: "+str(failed))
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
