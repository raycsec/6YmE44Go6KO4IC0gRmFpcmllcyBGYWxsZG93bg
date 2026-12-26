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
    need(all(name in {"run_navigation.py","Info.plist",WORKFLOW,UI_FILE,"Content/README.txt",
                      "Assets.xcassets/Contents.json","Assets.xcassets/AppIcon.appiconset/Contents.json",
                      "Assets.xcassets/AppIcon.appiconset/Icon.png","Settings.bundle/Root.plist",
                      "Fairies.xcodeproj/project.pbxproj","Fairies.xcodeproj/xcshareddata/xcschemes/Fairies.xcscheme",
                      "Fairies.xcodeproj/xcshareddata/xcschemes/FairiesChecks.xcscheme"}
             or re.fullmatch(r"Sources/[A-Za-z0-9_]+\.(?:swift|metal)",name) for name in found),"unexpected file")
    pins={
        ".github/workflows/navigation.yml": "3dbd513763e58af4b020baa3f14648d092cc1d3850c34012a1ca531201bef163",
        "Assets.xcassets/AppIcon.appiconset/Contents.json": "d93f046527ef836abb9875ec1ef3465b1230a7e414c00e54e07ed03b2d085159",
        "Assets.xcassets/AppIcon.appiconset/Icon.png": "9087966712ca2febc19ed98adc3d20848e9d95d0f40b88497fdace4a08f8fc92",
        "Assets.xcassets/Contents.json": "a3393322cd7b4c1e0aa93bebe09abaa91ad891290d1225b0b5d10b5c6f216025",
        "Content/README.txt": "3c40a334e05f222ece551e4c5fe3b49b13e9bd67e5fc00d5d5b3a914b80deaea",
        "Fairies.xcodeproj/project.pbxproj": "4de71c0ffb7df5c181e9614cecb3f752b4d3eddddea3b57eef527177eaad69f7",
        "Fairies.xcodeproj/xcshareddata/xcschemes/Fairies.xcscheme": "327d032bfb0d52c3aac6bebf0a229c077666d6200e034af868f96249dbd64264",
        "Fairies.xcodeproj/xcshareddata/xcschemes/FairiesChecks.xcscheme": "5506067408b959486064e8b1abed5b1f63f9e74dd4789653c41d52818993ad5b",
        "Info.plist": "98594b46f1259379f17321c6649793f076ab7417b73ec0d9b73d9446c932201a",
        "Settings.bundle/Root.plist": "3f327fb32355980e8d22744e3e262df1c6df548b96e297f783e5eca84f43199c",
        "Sources/AdaptiveFrame.swift": "b67adb1a65cc9602c54a2f091ee1e67aad20d5c34339cd7bf136706541cb6d21",
        "Sources/AdaptiveLayout.swift": "d9be0e91407418565a8a9bb23ba5d9bd40b84c8b5c27a425fbaf9bd762a11e98",
        "Sources/ArtworkMenu.swift": "a2631e78bb93b1ec191f57d4ee3c21ddb6388a28881dffa7dea04e9821d7d5b4",
        "Sources/AudioRack.swift": "61e9e6e375157d200a71790fff7c9f8e91ae63c8a0b764c8394197a5f501d3b3",
        "Sources/AutomaticMeter.swift": "9f6caf0ac0ad10b7de8991d95869b0c63455d3ba987ba863efc93fe3704c10fc",
        "Sources/CanvasGPU.metal": "f846fd3835732995b9713e566fc11e2571ec0191ceeae54ad785c99871a9c38c",
        "Sources/ClassicCover.swift": "dafdaf5cf3f547bb40b2e68f62a1b81f2fd9e56c2c3e4cdfa2a696b2e250b8c7",
        "Sources/ClassicFiles.swift": "17fea9ed46286c11ea03b17771d322f5361a29308331a1b2ff7d5a4a1eef626e",
        "Sources/ClassicReader.swift": "607c5a24da150da18268b9080e84030635343072b817adc20f3d85e5aae18bac",
        "Sources/ClassicSkin.swift": "1e95a0df963b9643d41f2c332efbdc18c5eb958df283ca19d77260967902dcdd",
        "Sources/CloudSaveLedger.swift": "5a21bfa1605143795d3712e9d29bbf92169ac01db3a28a59ff0800a6e65b24f7",
        "Sources/CloudSaves.swift": "96c28dc6891ff4abd2487ec15fc577a84e3ded6f56ca1fcdacd24e1eacb7acd1",
        "Sources/Demo.swift": "67b4c1fc6c7bb7d9fddc9414dde25106d5c1126a3f0ef0e58b68aa40462448a1",
        "Sources/ExportGrid.swift": "0d72582d4fcbb2f9bf369be203f97040a9950cdd77b5f1ba6eefd74ab08ed89e",
        "Sources/FairiesApp.swift": "a3751e27483f79f2bd21a648582a9d44cd58301f32e3b2f28fe9f23418063673",
        "Sources/FilmPlayer.swift": "581acca2a24e1e13825bdcb7f278321ce7a14dc30a84d5b8973178acc01a925c",
        "Sources/IllustratedPage.swift": "44f175fbb2277c80e2ddf79ab849d016fa0b203cd4d72f3f6c54160da73eab21",
        "Sources/Library.swift": "094e0e773c9151993cf97dcd76bb015e3a3d60ffb2b5f5ce6b536f67dafcf7a6",
        "Sources/MediaPaths.swift": "999d5af3164da38fb82fa2a3837b40c615286d72f66d687a06ee34233c2e5ec2",
        "Sources/MediaStage.swift": "1a9ee9b1c91acbf7f3d76d91bd360fe3940804b2c4bcc997de606bc08f19b4ff",
        "Sources/MediaVolumeFeedback.swift": "325ebd14156ed175bfdd6868a1fd13b51abcca755ece60a021eee1a513c797ca",
        "Sources/MenuWorkarea.swift": "589bca1f02c4b7b966c05605a7b21a78568875a01f732fd88583575d9fb9c84f",
        "Sources/MetalStage.swift": "89a0fb7d40f9c0f5ae20e2b3329e73b1f80b82c99b0f48e92d5cfb84e3a155df",
        "Sources/Narration.swift": "56019af46fe3c4bcb46971dc3850eb4f5cc43d94ca9a4d0a9ea180cf4ae686d1",
        "Sources/OriginalControls.swift": "2f9144f211d17981d9e5f3cff0f627b3848acd5a62ba5f0a5c7ce51c8a1d5ae4",
        "Sources/OriginalExtras.swift": "aa9608e2eab8012d7791618343d36fb541087181256e0557bbf376496f755b7f",
        "Sources/OriginalPanels.swift": "c8c463b044b5682aaa5ca20d96f6e78e0e9e72d4be7ae22e36ea13cfa5684ae3",
        "Sources/OriginalSettings.swift": "49af2c5d03af9576cdb11c1b87cacc7dd4c3b8c5f1ca54c0f7e18bddbc0aa8cd",
        "Sources/OutsideControls.swift": "e27e1f73604565c432c0340751dd2ec34fa42c80ce29c52dce67dc0933f9a690",
        "Sources/PacGraphic.swift": "fe691e03e704dad8b674d4b8eedfd413e5ca94798f8cef119e0e501d4c178e0a",
        "Sources/PackInstaller.swift": "ad7cbf6f56393123da4394ae6c13b378bdf5ccd68af5d24e274f7acd45cdb47b",
        "Sources/PortraitRoom.swift": "fc167285bc289e641ca1f65de6190c004b3ac055d6f7f0fd5ca080edfefa901f",
        "Sources/Preferences.swift": "3db5c5452d3c398d82d8dd2d0483304fbbd5933d71505543e36ddba82d91eb9a",
        "Sources/ProfileDocuments.swift": "00b25585ca98a7a3882038b4e5f3ae4661ae8a336a82541bcbc1d987fb834d70",
        "Sources/ProfileStore.swift": "43a2633840d5b1ad418405ff93932d151071558b034063a74d0e965fa4e8bb75",
        "Sources/ReaderCore.swift": "f20c0b4875de9d8046213bd3041529836a325e6511a9d13cda2bdd6cefa592db",
        "Sources/ReaderInput.swift": "1c41f7865fd03a0795723fd8db9a0ca4d769c09050ddab7aecd1f2d129dd464c",
        "Sources/Reading.swift": "e23ffd145cdb3872c12d49202446889528702990ec2173b9b753422f3852f9e6",
        "Sources/RenderBudget.swift": "16f42de9745c221d9fa3ae7657dc8e24324462d26b0d6237aecd957b9201140f",
        "Sources/RenderCore.swift": "882208f3f155dfdc2354e69575a582d1a658fb7a75580146d3292d749980365a",
        "Sources/SaveBank.swift": "c7451f9e23bf72bacf44df09b0461cdffe7c0cb5b951fa455710e87467f0e2f8",
        "Sources/SaveTransfer.swift": "7d31fcf5f2f398aa05109635bd17c3c1a45dfb0fd887f309f8f28fecba65a88b",
        "Sources/SceneExport.swift": "d20717573c1e68a1124c6ca939d05a31799985968c416aec822b94ebc8fbd4a7",
        "Sources/Settings.swift": "9a0478d32d03edf7f7f181cd5c2cc907816b992bcae5e050b6a3681a42962865",
        "Sources/SharedModelStore.swift": "d0244b5dfcc2d9aae34a1f2c4b12b232ac9683bc79044ff63d4c058def74dc75",
        "Sources/Shelf.swift": "f217a27e588017dbecffebb3ee67cb4c3545a3ff13bf38d3e339eb95283c329e",
        "Sources/ShelfInteraction.swift": "ae439da68998aabf3256972d51c236154d21e76c5c7b04e81dc09d2063f8ae06",
        "Sources/ShelfPaging.swift": "d3a013dd223315a63de4e7d7768005219b6131c1420c8f5d2c5ec6c2ca2cdedf",
        "Sources/SimulatorChecks.swift": "e2e9155fd0c90155188eec169c4a16f45a6828390e0d4001a4c0e9f8e45fa21e",
        "Sources/SpeechQueue.swift": "b89aed27a2649d0fa3163df1372ff817c7e0bc2e019e7652ea2d8d79dcc4a25d",
        "Sources/SpeechWorkshop.swift": "8f1ccf1d5da02d77f0b8a3c561931bb7c45c730c8cf84406ee5eb44e441d5c55",
        "Sources/Stage.swift": "9814b42be388f591aceec05f923173d898c86099aa65f70acef688c56e263c94",
        "Sources/StorageActions.swift": "a0e841ac99632be9c1b6f9ed01c8b696291d42de99151b938fcd5ee894b6a5f3",
        "Sources/StorageRequests.swift": "bc3ab39ccce56d6915b688e468524b87e755c2b29f9b22879db8d575252cac11",
        "Sources/StorageShortcuts.swift": "1b4ae3087623ddee959bb81b9b7dba094daee16e10d003d474e7a19cc2993692",
        "Sources/Story.swift": "a10abaef5b94a88072599f410860b2eace52e02117eaf2f19b8fdd25c27f4b92",
        "Sources/StoryArt.swift": "d75d1d543d07573f8a54362228da5ec197f1f0ae453dc07ea341eeb1110382b2",
        "Sources/StoryCollection.swift": "1b7f54c9ff55e235ad93f6d033983d61e777416df0685a4e1849943221115cbc",
        "Sources/StoryDecoder.swift": "b55d45b189e484d675cad7467347a841a5fd440cf96bd03ae6914863bad4b5cf",
        "Sources/StoryIndex.swift": "08cc4b5091e85a342b30d5d4d95c6dc8bcea1b906c06df6743aae7cd884a662b",
        "Sources/StoryProgram.swift": "73a83e98143d291e336f8f0b517a3100611d7b5a19d8ee12d5e8d363098e87b0",
        "Sources/StoryStage.swift": "36ce72d2665fe661951a4a1a2c81619f6787668bdad9ae2c05b82233290f5bb9",
        "Sources/StoryTheme.swift": "e71cfc36a7ad5fba1d16261f935faa68c101bd5b99a03e7f4c3a87d24cff43a4",
        "Sources/SubtitlePages.swift": "4d1b7a2dccfe61c96a4f7e6c989e96af2fbce25fe5fab36f1dafd9e42b4fb030",
        "Sources/SystemSound.swift": "c2d212cbc4f0957bdea20199fec6b2749a2002647ca517f614edce94fa64a0da",
        "Sources/VSANETalker.swift": "d5837c74e7b2738cabb2dd011619ac1514ecae50bca1b58adc34eee34e03fbee",
        "Sources/VSAudio.swift": "739317db8f4b19b1f716cb9382bcd67291ea368b257bcff70ee481161305a4b7",
        "Sources/VSContour.swift": "f73bb36f5c591b3ad807544fedd7fc0e52dc2757dc567e7d029c6853ff8bd08d",
        "Sources/VSCoreMLVocoder.swift": "c03554f5042c59f998a0292eebd44218bccaf3693d3932cc9359d3dfe03cc977",
        "Sources/VSHostTables.swift": "f61a63f92662a3ce4dc0439a5a9ba004a0e415b9755876da05b3b1079aaab4eb",
        "Sources/VSInstaller.swift": "ddcaaf3621728f977a6347993265d2fe5bd5978a93f7303b61f58ea32207344f",
        "Sources/VSKVPrefix.swift": "66aa651234564ab9023d6534ad497dfd559e3f2a02ca5f78e56de7f12e7a6acc",
        "Sources/VSModelImport.swift": "745a81a87927664d21c73b9c9da569bd3af563ca208406f33c75032fac04fcd7",
        "Sources/VSNPY.swift": "dcad058f564dcf6fd79b9d8c2bf9072af007dd2522265ea3057d6e1111a807d8",
        "Sources/VSProsody.swift": "37a5f3f4106668f23c4fa6bf46b903714a5eb013488ca22602396730e8b7b18f",
        "Sources/VSQwenANEEngine.swift": "c972c12fa6e50d56438a65c65b1abf50a77fc34fe115f20b77db204127b9740a",
        "Sources/VSQwenBreak.swift": "fa2599bbf972da200d0ef34b82f109dd3e6e68e460d75cfab2eaadb64a0a7507",
        "Sources/VSQwenMel.swift": "7860a67a53cb28db68f42c637174425ba8207f49f15e522e6455fe00acae3950",
        "Sources/VSQwenSilence.swift": "f13e26aef08e02e76dfd0f79b373dc413f0354e245863b3209bdb7a0172b3816",
        "Sources/VSQwenStreamTrim.swift": "77dec3c9902456c21beb22a87f7bbfa56751c668f68393a66d330c6375467794",
        "Sources/VSQwenVoiceFiles.swift": "aeb1e52cabc34cec299692d8ddbc810cab2ee5631b7145e96c9e0cbc5ad565ba",
        "Sources/VSReference.swift": "40a9ce4ee59b7a3044a4f3968d2ec924d38650ecbe4feaacf1cbd6802571bdef",
        "Sources/VSSampler.swift": "5357e1745eab69fc3f0132026fe52c40f5ad342af76e95d488e8603188ca9108",
        "Sources/VSSpeaker.swift": "49fdf14d882d2a423b53f619f79c7df71f6d8285a39e4314b6f4e8d9c0df742b",
        "Sources/VSSynthesis.swift": "c642d530839278b58c2c58c928ef2e6a33c272990082b7f7ec0301e2967a2f7c",
        "Sources/VSTokenizer.swift": "f9b6fd27dfa2505dbb52ede9d8e3cae0ee4a3d46ae9806acd12f64dba3b6416b",
        "Sources/VSTrial.swift": "6575f30701c4c5314fe0819d30a42e4e9295918e04f988b44316d6bc6a6fb529",
        "Sources/VSVocoderHead.swift": "ef1e3c5737014165be95f1e6d3cef2eb94c69186e703f70ace892dddb5d9eada",
        "Sources/VSVoiceCache.swift": "47deb8ed049a3977698cae00e07e0804d60d46d3e2eba85d32ec2804918e44b6",
        "Sources/VSWeights.swift": "d93d3b3311106c3dc76a2f8493a1133d11c72f37dc2da61c549ae5ee5e982dbc",
        "Sources/Visual.swift": "971ad8b265c2d1e7029ac33af7f46fa89e2405e53223e6787a4320ab7e2546a5",
        "Sources/VolumeMeterBounds.swift": "0f252875995cf6d00c75b12d1c753c8a08f8f08acfdecc39dc470ad6c21ba1cc",
        "Tests/FairiesUITests.swift": "e54d0d877dfdb7633143282636e748f595c0be05db3da71f4411b4891a1c00f3"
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
                      r"error:|Exception|Unable to|crashed|was not|runner exited|never finished")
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


def check_created(sim,device,tag,device_type,runtime,booted=False):
    rows=json.loads(sim("list","devices","-j"))["devices"]
    matches=[(version,row) for version,items in rows.items() for row in items
             if row["udid"].upper()==device]
    need(len(matches)==1 and matches[0][0]==runtime,"unexpected simulator identity")
    row=matches[0][1]
    need(row["name"]==tag and row["deviceTypeIdentifier"]==device_type and row.get("isAvailable") is True
         and (not booted or row.get("state")=="Booted"),"could not identify newly created simulator")


def execute_tests(family,device,tag,device_type,runtime,scratch,read,sim):
    for attempt in (1,2):
        command=invocation(device,scratch,attempt)
        bundle=command[command.index("-resultBundlePath")+1]
        need(not Path(bundle).exists(),"result bundle already exists")
        try:
            outcome=subprocess.run(command,cwd=ROOT,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,
                                   text=True,errors="replace",timeout=5400)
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
