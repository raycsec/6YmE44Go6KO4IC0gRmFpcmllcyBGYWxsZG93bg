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
TESTS=('testReaderExportsOnlySourcePixels', 'testChoiceExportsDoNotAnswer', 'testFocusedChoiceSurvivesHideAndExport')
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
    need(all(name in {"run_photos.py","Info.plist",WORKFLOW,UI_FILE,"Content/README.txt",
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
        "Fairies.xcodeproj/project.pbxproj": "679efc0fd13e278c99084a1c142acc57a56bf3f6867a2d1cf7657a3fa044ea17",
        "Fairies.xcodeproj/xcshareddata/xcschemes/Fairies.xcscheme": "327d032bfb0d52c3aac6bebf0a229c077666d6200e034af868f96249dbd64264",
        "Fairies.xcodeproj/xcshareddata/xcschemes/FairiesChecks.xcscheme": "5506067408b959486064e8b1abed5b1f63f9e74dd4789653c41d52818993ad5b",
        "Info.plist": "98594b46f1259379f17321c6649793f076ab7417b73ec0d9b73d9446c932201a",
        "Settings.bundle/Root.plist": "59706aa8ef2f92d214a21ba166313b6c698cfdfb9fc93a962d7030862d741e02",
        "Sources/AdaptiveFrame.swift": "4edb7c4ee20d85b0db9110bfac9c677017a5813ad40d16dcb601215574e72ec6",
        "Sources/AdaptiveLayout.swift": "6911253de6c528bce4cc75811a55c7b20c178cd9971544199004cb16af5e181e",
        "Sources/AudioRack.swift": "dc4c6a6c9c5ab7e0ab5722def2f524056854e575df2df8bd2cf96ae05392128f",
        "Sources/CanvasGPU.metal": "f846fd3835732995b9713e566fc11e2571ec0191ceeae54ad785c99871a9c38c",
        "Sources/ClassicCover.swift": "09af714a09ecd271dc4d480367c3de9b76ecadde62115538eb3dd8fc958d3e6b",
        "Sources/ClassicFiles.swift": "84360d0bb9f386dd98533e87344c7c38ad943c74cfa8cf582f43d66b0419f231",
        "Sources/ClassicReader.swift": "d99bbc69670358694f1d373955f1a41a5b7399c25e7da67084de2b1794b55447",
        "Sources/ClassicSkin.swift": "876d29c1537a788cb000f3b3f89b3c271c69a632246f5e3a90375d96a9053184",
        "Sources/CloudSaveLedger.swift": "43ac958781609f928a2e6d768ba815a02a583f763c328b719a2f29676cf3fa55",
        "Sources/CloudSaves.swift": "a9ead53e12330c34a47f9166045be787a28610db890fb31f53269567be6f9bc5",
        "Sources/Demo.swift": "63ecbdddc653c466f38c47dbd172238ca93752378835b8171c34b73783e532c2",
        "Sources/ExportGrid.swift": "0d72582d4fcbb2f9bf369be203f97040a9950cdd77b5f1ba6eefd74ab08ed89e",
        "Sources/FairiesApp.swift": "af0d4542a0d2f95e12e72b1006af4e800baf6c1bab146496729cb9910bb72bb9",
        "Sources/FilmPlayer.swift": "b30d3be9feffffb6a728c9e25a1bcc2ef4310a293b1648525583d0fd9f9125e0",
        "Sources/IllustratedPage.swift": "1de8ba41b6c4bb8d9c68b9044e91d88134bb7edd3785dec050073d40bd364fc4",
        "Sources/Library.swift": "b42c19356036755f59c5f6c7eada9c2d133cfc5e7e9dce829060ee2ee7e705e4",
        "Sources/MediaPaths.swift": "4a76727a654fdb48a63a50c6332af2522726b3b99130cbbc99dcf072736d907a",
        "Sources/MediaStage.swift": "0e42fe8eace7b00d5599d7c9701052eb589a011ef93911e8798619f284dbb4a9",
        "Sources/MetalStage.swift": "7ad6e6dacadc638d0c3d96a53c68c2367be1aebfe1b7b793d388f60729136b28",
        "Sources/Narration.swift": "9f3bd96b509495a5e60d48881deac0fb5319e5a4c5d1bf677ad2491129794ec4",
        "Sources/OriginalControls.swift": "fbbbfbf774fa6a129b4adb4c4c9bc26d894a8fdbf8c79389008f6a29f2d43d6c",
        "Sources/OriginalExtras.swift": "5370cef624632e97f56ba931f05badb93817f9e12bdccd8167a7ecb0f64339e3",
        "Sources/OriginalPanels.swift": "3bda4fc443170cd8f3cbfc8f01261bb2b2c8f9f109403e8be1206dd0e7ac5727",
        "Sources/OriginalSettings.swift": "03c4da07f00c769d5967fa41c68dcfda0d132c0ef7f0683de32400734a7aacd1",
        "Sources/OutsideControls.swift": "372868b518a6c9ec8ffe7ab596b373bb26ebdd2f0f838e997e3571eb295c9601",
        "Sources/PacGraphic.swift": "fe691e03e704dad8b674d4b8eedfd413e5ca94798f8cef119e0e501d4c178e0a",
        "Sources/PackInstaller.swift": "ad7cbf6f56393123da4394ae6c13b378bdf5ccd68af5d24e274f7acd45cdb47b",
        "Sources/PortraitRoom.swift": "034700c8c678273f6b7b73689db2b0f2afad0027122d6e737e8c66f0aa69e330",
        "Sources/Preferences.swift": "5d1dfe23b29681e3fa1ec2aad64572d278a9265a2162d4895977261cbddde840",
        "Sources/ProfileDocuments.swift": "3b90e382ff8bbcad043eae55675c453b30a7b702173e1204b5c91365cd4122d2",
        "Sources/ProfileStore.swift": "6f94351a1c7e393e69adf1606cfcc6c28dfea10524662b4eaf021363f9e02945",
        "Sources/ReaderCore.swift": "11ad9bbe679aa424ba6d0b01048f30f7a989471f0fcdba00d20407b2dcbf5ad6",
        "Sources/ReaderInput.swift": "1c41f7865fd03a0795723fd8db9a0ca4d769c09050ddab7aecd1f2d129dd464c",
        "Sources/Reading.swift": "9046acdfe7c4df3b0ae3ebe52bd6f98bec8e8484e33b2e77167a1a12ca3dfd6d",
        "Sources/RenderCore.swift": "2b3c017a1786ff8adf74422d7a55fd6c85a3266e9139fbcb34d8a566ba080ea6",
        "Sources/SaveBank.swift": "c06cbbc907d152a680a38e04d59c47f84014360b67e98fa5210748175320f66f",
        "Sources/SaveTransfer.swift": "363e7163efe0c3559a5492dd872a214906e740fdad0ff1b8105b706b15869404",
        "Sources/SceneExport.swift": "eefc1bc869202482ca2e4940bd3a4bca9342c1d1edd5928108ddc28e5f320ce0",
        "Sources/Settings.swift": "997840b0835a290cf5ab52c25e20446cd55f2eb15cdc1390b8dcaf6f6621504b",
        "Sources/SharedModelStore.swift": "b885d62b1bf98184a7c2a57f1e18401b791bd5989a892107b9ee904fba6e1b56",
        "Sources/Shelf.swift": "4ca0742218f7b0dd6a768b033f4782d6f0dea66dbb96716411cfeaa16f37aaef",
        "Sources/ShelfInteraction.swift": "ae439da68998aabf3256972d51c236154d21e76c5c7b04e81dc09d2063f8ae06",
        "Sources/ShelfPaging.swift": "d3a013dd223315a63de4e7d7768005219b6131c1420c8f5d2c5ec6c2ca2cdedf",
        "Sources/SimulatorChecks.swift": "77697ed29988f158be9e4ede1a53cfa9407db9c9342e1be51ca41cff8471e048",
        "Sources/SpeechQueue.swift": "e16eb772f9dfbed55ffa5dcd869d77a66aeb1859937a8de4f69b257fdb17045f",
        "Sources/SpeechWorkshop.swift": "bf7a6c1a385a2f66d7b8dcc326733135f6da29a7bd1fce31dbb31bbac2900495",
        "Sources/Stage.swift": "30d08bb931237f287244f398e9e3157ece8bb4970c19a966706709c018ba3646",
        "Sources/Story.swift": "6f9da62d967129fc6d52bf57093143330b7968c14492a0bec15cf222204e6100",
        "Sources/StoryArt.swift": "90680dc6569fbfe820281591d7dfe2ec075cc7c777510165d54d695d7d4461ca",
        "Sources/StoryCollection.swift": "1b7f54c9ff55e235ad93f6d033983d61e777416df0685a4e1849943221115cbc",
        "Sources/StoryDecoder.swift": "b55d45b189e484d675cad7467347a841a5fd440cf96bd03ae6914863bad4b5cf",
        "Sources/StoryIndex.swift": "9fb60a239719a5e2598e4574eb47c42b24d4f018bb958ce2639c40fddf7a2857",
        "Sources/StoryProgram.swift": "73a83e98143d291e336f8f0b517a3100611d7b5a19d8ee12d5e8d363098e87b0",
        "Sources/StoryStage.swift": "36ce72d2665fe661951a4a1a2c81619f6787668bdad9ae2c05b82233290f5bb9",
        "Sources/StoryTheme.swift": "c25c65741bf7228a5087131e29ceaac3a856cb1b2e5cd5277d6d60c057fe9a2f",
        "Sources/SubtitlePages.swift": "0cab0127e147694c6ff0cbf447d26cfdb556ed447eed821b6c6bc1c029210a3f",
        "Sources/VSANETalker.swift": "e3373123ec14dde74aa6fb42a81d32db9fe74927fc6040107fd92cd0ea4913c3",
        "Sources/VSAudio.swift": "ee648f871d90cffde2888d5dd70edcdf5419e458df563015711c8fbfc45690f2",
        "Sources/VSCoreMLVocoder.swift": "a033e081cf2e8833532d284a4cdd4c6cfa920e6d9f85fb6e8414a06cd09ac12f",
        "Sources/VSHostTables.swift": "978f35d7aa521f23e8b21656756e14b3b742cad4a89a5a55778de63d6e5f5fef",
        "Sources/VSInstaller.swift": "127937250e4340a94424ae8da10271f396deb4aa6d4983b901229f3f08523da3",
        "Sources/VSKVPrefix.swift": "66aa651234564ab9023d6534ad497dfd559e3f2a02ca5f78e56de7f12e7a6acc",
        "Sources/VSModelImport.swift": "9a2cd4ed49651c31a26750da65e42d9f0eb1777a3d88761f0864011aed99069c",
        "Sources/VSNPY.swift": "dcad058f564dcf6fd79b9d8c2bf9072af007dd2522265ea3057d6e1111a807d8",
        "Sources/VSProsody.swift": "37a5f3f4106668f23c4fa6bf46b903714a5eb013488ca22602396730e8b7b18f",
        "Sources/VSQwenANEEngine.swift": "52f0c095c029121ddd0ba3905820cf0e398fde69c00d38029e35a03d696ba8a4",
        "Sources/VSQwenBreak.swift": "fa2599bbf972da200d0ef34b82f109dd3e6e68e460d75cfab2eaadb64a0a7507",
        "Sources/VSQwenMel.swift": "7860a67a53cb28db68f42c637174425ba8207f49f15e522e6455fe00acae3950",
        "Sources/VSQwenSilence.swift": "f13e26aef08e02e76dfd0f79b373dc413f0354e245863b3209bdb7a0172b3816",
        "Sources/VSQwenStreamTrim.swift": "77dec3c9902456c21beb22a87f7bbfa56751c668f68393a66d330c6375467794",
        "Sources/VSQwenVoiceFiles.swift": "aeb1e52cabc34cec299692d8ddbc810cab2ee5631b7145e96c9e0cbc5ad565ba",
        "Sources/VSReference.swift": "00cf6de302bd2ef8409d98226adfedd995e6c325451b2549213efd7d0f6d793b",
        "Sources/VSSampler.swift": "5357e1745eab69fc3f0132026fe52c40f5ad342af76e95d488e8603188ca9108",
        "Sources/VSSpeaker.swift": "9285583b09ac50c5e8647fb7ce32f8cfc3f44f8d1dd21ae1bc53069517a0b84c",
        "Sources/VSSynthesis.swift": "a32e37825b1dc3e8128231de38aa17ac9e40bf445eb6021846a353b90dadcda9",
        "Sources/VSTokenizer.swift": "64b71a7f2838e048c4d66a12eed454ce810df378de00df318f3d7b0be2305874",
        "Sources/VSVocoderHead.swift": "ef1e3c5737014165be95f1e6d3cef2eb94c69186e703f70ace892dddb5d9eada",
        "Sources/VSWeights.swift": "6f9d39d41ac552dccb5ad9687c6953adefd5c8575bb9105200eb6d42a30b7077",
        "Sources/Visual.swift": "971ad8b265c2d1e7029ac33af7f46fa89e2405e53223e6787a4320ab7e2546a5",
        "Tests/FairiesUITests.swift": "d382490cdeff34c9fc6b5cce6664b4cd30c586ffa087bb5b75af6a742cc87b8f"
}
    need(set(found)==set(pins)|{"run_photos.py"} and all(found.get(k)==v for k,v in pins.items()),
         "unaudited source or resource")
    ui=(root/UI_FILE).read_text("utf8")
    need(tuple(re.findall(r"\bfunc\s+(test\w+)\s*\(",ui))==TESTS,"test inventory mismatch")
    need('"-SpeechLocalMandarin","NO"' in ui and '"FAIRIES_SIMULATOR_PROFILE"' in ui and
         '"-SessionCheck"' in ui and '"-RenderProof","-PhotoProof"' in ui and
         'ui.tap("choice-export",minSide:44)' in ui and 'ui.tap("choice-hide",minSide:44)' in ui and
         'proof(ui,"HUD-off clean-hidden")' in ui and 'proof(ui,"HUD-on clean-visible")' in ui and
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
