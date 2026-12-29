from collections import Counter
import argparse,hashlib,json,os,platform,re,subprocess,sys,time,uuid
from pathlib import Path
from tempfile import TemporaryDirectory
ROOT=Path(__file__).resolve().parent
TARGET='FairiesUITests'
MODELS={"iPhone": ("iPhone 17 Pro",),
        "iPad": ("iPad Pro 11-inch (M5)","iPad Pro 11-inch (M4)",
                 "iPad Pro 13-inch (M5)","iPad Pro 13-inch (M4)")}

def need(value,message):
    if not value:
        raise ValueError(message)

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


TESTS=['testArtwork137Title1', 'testArtwork137Title2', 'testArtwork137Title3', 'testArtwork137Title4', 'testArtwork137Launch0', 'testArtwork137Launch1', 'testArtwork137Launch2', 'testArtwork137Launch3', 'testArtwork137MusicRefresh', 'testArtwork137StaffRefresh']
ORDER={'1': [[1, 0, 0], [1, 0, 1], [1, 0, 2], [2, 0, 0], [2, 0, 1], [2, 0, 2], [3, 12, 0], [3, 12, 1], [3, 12, 2], [4, 0, 0], [4, 0, 1], [4, 0, 2], [5, 0, 0], [5, 0, 1], [5, 0, 2], [6, 11, 0], [6, 11, 1], [6, 11, 2], [7, 397, 0], [7, 397, 1], [7, 397, 2], [8, 0, 0], [8, 0, 1], [8, 0, 2], [9, 12, 0], [9, 12, 1], [9, 12, 2], [10, 397, 0], [10, 397, 1], [10, 397, 2], [11, 397, 0], [11, 397, 1], [11, 397, 2], [12, 12, 0], [12, 12, 1], [12, 12, 2], [13, 12, 0], [13, 12, 1], [13, 12, 2], [0, 0, 3]], '2': [[1, 0, 0], [1, 0, 1], [1, 0, 2], [2, 0, 0], [2, 0, 1], [2, 0, 2], [3, 12, 0], [3, 12, 1], [3, 12, 2], [4, 0, 0], [4, 0, 1], [4, 0, 2], [5, 0, 0], [5, 0, 1], [5, 0, 2], [6, 11, 0], [6, 11, 1], [6, 11, 2], [7, 397, 0], [7, 397, 1], [7, 397, 2], [8, 0, 0], [8, 0, 1], [8, 0, 2], [9, 12, 0], [9, 12, 1], [9, 12, 2], [10, 397, 0], [10, 397, 1], [10, 397, 2], [11, 397, 0], [11, 397, 1], [11, 397, 2], [12, 12, 0], [12, 12, 1], [12, 12, 2], [13, 12, 0], [13, 12, 1], [13, 12, 2], [0, 0, 3]], '3': [[1, 0, 0], [1, 0, 1], [1, 0, 2], [2, 0, 0], [2, 0, 1], [2, 0, 2], [3, 12, 0], [3, 12, 1], [3, 12, 2], [4, 0, 0], [4, 0, 1], [4, 0, 2], [5, 0, 0], [5, 0, 1], [5, 0, 2], [6, 11, 0], [6, 11, 1], [6, 11, 2], [7, 397, 0], [7, 397, 1], [7, 397, 2], [8, 0, 0], [8, 0, 1], [8, 0, 2], [9, 12, 0], [9, 12, 1], [9, 12, 2], [10, 397, 0], [10, 397, 1], [10, 397, 2], [11, 397, 0], [11, 397, 1], [11, 397, 2], [12, 12, 0], [12, 12, 1], [12, 12, 2], [13, 12, 0], [13, 12, 1], [13, 12, 2], [0, 0, 3]], '4': [[1, 0, 0], [1, 0, 1], [1, 0, 2], [2, 0, 0], [2, 0, 1], [2, 0, 2], [3, 12, 0], [3, 12, 1], [3, 12, 2], [4, 0, 0], [4, 0, 1], [4, 0, 2], [5, 0, 0], [5, 0, 1], [5, 0, 2], [6, 11, 0], [6, 11, 1], [6, 11, 2], [7, 397, 0], [7, 397, 1], [7, 397, 2], [8, 0, 0], [8, 0, 1], [8, 0, 2], [9, 12, 0], [9, 12, 1], [9, 12, 2], [10, 397, 0], [10, 397, 1], [10, 397, 2], [11, 397, 0], [11, 397, 1], [11, 397, 2], [12, 12, 0], [12, 12, 1], [12, 12, 2], [13, 12, 0], [13, 12, 1], [13, 12, 2], [0, 0, 3]], '5': [[1, 2, 0], [1, 2, 1], [1, 2, 2], [2, 20, 0], [2, 20, 1], [2, 20, 2], [3, 19, 0], [3, 19, 1], [3, 19, 2], [4, 0, 0], [4, 0, 1], [4, 0, 2], [5, 0, 0], [5, 0, 1], [5, 0, 2], [6, 25, 0], [6, 25, 1], [6, 25, 2], [7, 0, 0], [7, 0, 1], [7, 0, 2], [8, 0, 0], [8, 0, 1], [8, 0, 2], [9, 24, 0], [9, 24, 1], [9, 24, 2], [10, 398, 0], [10, 398, 1], [10, 398, 2], [11, 0, 0], [11, 0, 1], [11, 0, 2], [12, 25, 0], [12, 25, 1], [12, 25, 2], [13, 398, 0], [13, 398, 1], [13, 398, 2], [14, 398, 0], [14, 398, 1], [14, 398, 2], [15, 0, 0], [15, 0, 1], [15, 0, 2], [16, 17, 0], [16, 17, 1], [16, 17, 2], [17, 2, 0], [17, 2, 1], [17, 2, 2], [18, 20, 0], [18, 20, 1], [18, 20, 2], [19, 19, 0], [19, 19, 1], [19, 19, 2], [20, 18, 0], [20, 18, 1], [20, 18, 2], [0, 0, 3]], '6': [[1, 2, 0], [1, 2, 1], [1, 2, 2], [2, 20, 0], [2, 20, 1], [2, 20, 2], [3, 0, 0], [3, 0, 1], [3, 0, 2], [4, 0, 0], [4, 0, 1], [4, 0, 2], [5, 25, 0], [5, 25, 1], [5, 25, 2], [6, 0, 0], [6, 0, 1], [6, 0, 2], [7, 0, 0], [7, 0, 1], [7, 0, 2], [8, 24, 0], [8, 24, 1], [8, 24, 2], [9, 398, 0], [9, 398, 1], [9, 398, 2], [10, 0, 0], [10, 0, 1], [10, 0, 2], [11, 25, 0], [11, 25, 1], [11, 25, 2], [12, 398, 0], [12, 398, 1], [12, 398, 2], [13, 398, 0], [13, 398, 1], [13, 398, 2], [14, 0, 0], [14, 0, 1], [14, 0, 2], [15, 17, 0], [15, 17, 1], [15, 17, 2], [16, 2, 0], [16, 2, 1], [16, 2, 2], [17, 20, 0], [17, 20, 1], [17, 20, 2], [18, 18, 0], [18, 18, 1], [18, 18, 2], [0, 0, 3]], '7': [[1, 2, 0], [1, 2, 1], [1, 2, 2], [2, 21, 0], [2, 21, 1], [2, 21, 2], [3, 0, 0], [3, 0, 1], [3, 0, 2], [4, 0, 0], [4, 0, 1], [4, 0, 2], [5, 25, 0], [5, 25, 1], [5, 25, 2], [6, 0, 0], [6, 0, 1], [6, 0, 2], [7, 0, 0], [7, 0, 1], [7, 0, 2], [8, 24, 0], [8, 24, 1], [8, 24, 2], [9, 398, 0], [9, 398, 1], [9, 398, 2], [10, 0, 0], [10, 0, 1], [10, 0, 2], [11, 25, 0], [11, 25, 1], [11, 25, 2], [12, 398, 0], [12, 398, 1], [12, 398, 2], [13, 398, 0], [13, 398, 1], [13, 398, 2], [14, 0, 0], [14, 0, 1], [14, 0, 2], [15, 17, 0], [15, 17, 1], [15, 17, 2], [16, 2, 0], [16, 2, 1], [16, 2, 2], [17, 21, 0], [17, 21, 1], [17, 21, 2], [18, 18, 0], [18, 18, 1], [18, 18, 2], [0, 0, 3]], '8': [[1, 2, 0], [1, 2, 1], [1, 2, 2], [2, 22, 0], [2, 22, 1], [2, 22, 2], [3, 0, 0], [3, 0, 1], [3, 0, 2], [4, 0, 0], [4, 0, 1], [4, 0, 2], [5, 25, 0], [5, 25, 1], [5, 25, 2], [6, 0, 0], [6, 0, 1], [6, 0, 2], [7, 0, 0], [7, 0, 1], [7, 0, 2], [8, 24, 0], [8, 24, 1], [8, 24, 2], [9, 398, 0], [9, 398, 1], [9, 398, 2], [10, 0, 0], [10, 0, 1], [10, 0, 2], [11, 25, 0], [11, 25, 1], [11, 25, 2], [12, 398, 0], [12, 398, 1], [12, 398, 2], [13, 398, 0], [13, 398, 1], [13, 398, 2], [14, 0, 0], [14, 0, 1], [14, 0, 2], [15, 17, 0], [15, 17, 1], [15, 17, 2], [16, 2, 0], [16, 2, 1], [16, 2, 2], [17, 22, 0], [17, 22, 1], [17, 22, 2], [18, 18, 0], [18, 18, 1], [18, 18, 2], [0, 0, 3]], '9': [[1, 0, 0], [1, 0, 1], [1, 0, 2], [2, 181, 0], [2, 181, 1], [2, 181, 2], [3, 0, 0], [3, 0, 1], [3, 0, 2], [4, 0, 0], [4, 0, 1], [4, 0, 2], [5, 0, 0], [5, 0, 1], [5, 0, 2], [6, 0, 0], [6, 0, 1], [6, 0, 2], [7, 0, 0], [7, 0, 1], [7, 0, 2], [0, 0, 3]], '10': [[1, 0, 0], [1, 0, 1], [1, 0, 2], [2, 187, 0], [2, 187, 1], [2, 187, 2], [3, 0, 0], [3, 0, 1], [3, 0, 2], [4, 0, 0], [4, 0, 1], [4, 0, 2], [5, 0, 0], [5, 0, 1], [5, 0, 2], [6, 199, 0], [6, 199, 1], [6, 199, 2], [0, 0, 3]]}
PLAN_SHA='cd7d9f62f61effd37fb66ad93f5c81bc1ee0a1e91514a82b86d7cde146b1ac53'
EXPECTED={'Assets.xcassets/AppIcon.appiconset/Contents.json': 'd93f046527ef836abb9875ec1ef3465b1230a7e414c00e54e07ed03b2d085159', 'Assets.xcassets/AppIcon.appiconset/Icon.png': '9087966712ca2febc19ed98adc3d20848e9d95d0f40b88497fdace4a08f8fc92', 'Assets.xcassets/Contents.json': 'a3393322cd7b4c1e0aa93bebe09abaa91ad891290d1225b0b5d10b5c6f216025', 'Content/README.txt': '3c40a334e05f222ece551e4c5fe3b49b13e9bd67e5fc00d5d5b3a914b80deaea', 'Fairies.xcodeproj/project.pbxproj': '1bdeacf575d65869cd2f6dfac0902fe29c4524a96169ac4c8c3b9b157b14c0de', 'Fairies.xcodeproj/xcshareddata/xcschemes/Fairies.xcscheme': '327d032bfb0d52c3aac6bebf0a229c077666d6200e034af868f96249dbd64264', 'Fairies.xcodeproj/xcshareddata/xcschemes/FairiesChecks.xcscheme': '5506067408b959486064e8b1abed5b1f63f9e74dd4789653c41d52818993ad5b', 'Info.plist': '98594b46f1259379f17321c6649793f076ab7417b73ec0d9b73d9446c932201a', 'Settings.bundle/Root.plist': 'd23d7e9a3b7b24f76889ff6c24d844382933116d6d9e0817a5293198f170167d', 'Settings.bundle/ja.lproj/Root.strings': 'b0b90035be2e906122ebee98cd3c9b240b7224b42244e31e9a5e660b791296df', 'Settings.bundle/zh-Hans.lproj/Root.strings': '4da26aa623a6e5ac91b2700264d69b1a01e059d2fc14e63b323cb993cef0a53f', 'Sources/AdaptiveFrame.swift': '3e4cf4e580156230936c84f44bebb65c3d029faba7475eb6327f38bcf5a1ea17', 'Sources/AdaptiveLayout.swift': '128cd8566c5e765c74903919f15a2cb2cccc4a45e3785fbf8fe1b326326f7fe4', 'Sources/ArtCollection.swift': 'efbeb157a65830a892b9e519b23e4af1e0bc7ac97ef1f298869963b7ad81159e', 'Sources/ArtworkMenu.swift': '72be6eec01876f53df5a71b07856f38e3a16c83211079c0664a7b90b0aba892d', 'Sources/AudioRack.swift': 'e70e8821ac0cb6f16d241de8c53c12cb2bce901e17a2c43c29c88696641d1c71', 'Sources/AutomaticMeter.swift': '81276e9f86a94cb469d7f44670a4919ec9a522d1d9183c8a3e5640bb8fa0f99d', 'Sources/CanvasGPU.metal': 'f846fd3835732995b9713e566fc11e2571ec0191ceeae54ad785c99871a9c38c', 'Sources/ClassicCover.swift': 'c4e94ea40399c3e49f1842b68ead743f8f6f3e6f1b96dcd7f892b1d820bf14cd', 'Sources/ClassicFiles.swift': 'e5a903631ce043fbd5ee209720b6b65380650707476b8ad38aed68c1210c2248', 'Sources/ClassicReader.swift': '4174bb60916bcb903910de6a940784a33ccc8864636907d0ec7c202b5b6e5b23', 'Sources/ClassicSkin.swift': '91dd50b06e39a1b1b90780d62334387f0ea48557982eb0b785671dd769cfacd5', 'Sources/CloudSaveLedger.swift': '2b43f446b3efd61245dc042f61b1a8836e55f73ffa678af25e4836fcda122eb8', 'Sources/CloudSaves.swift': '0af6334b2db0bf4bd23647c8e9547bc24ea2f19c5afac1f8a8dd28be82f61119', 'Sources/Demo.swift': 'e54a7a8de5d46da86f1df6f972e2edbed21efc611dfd6e3967bf44e555a841b5', 'Sources/ExportGrid.swift': '03933d536501a95761343e35d4dc6d6b943977dc961875a2dbad83f2a7e7fc83', 'Sources/FairiesApp.swift': '599f18fda6c78e5d0aaefcdeed02ca8b59fbca5e7c1692e24d95e30906b151d0', 'Sources/FilmPlayer.swift': '28e8bb9152e836c2e800b07c0cde091c9d62817e1cd2e000603e621d6b5cc33f', 'Sources/HalfRows.h': '707d712b80f3fcd7539aa5c6ebc5db9717c42d9faabc6316902590579e6311e2', 'Sources/IllustratedPage.swift': '3c803877c1ac2ef9d04e3b7cc2ab3a136e614a151db13b41b121170aacfc6d7e', 'Sources/InterfaceText.swift': '903b111a956cf1eb03f46dc71b14e9aac3d4452ddd64881d292cc76bfff43afd', 'Sources/Library.swift': '4a7c81d88ab03698023a47a9b608a3bf9a32bbc89f8e7ac84757bf4e9be6bb37', 'Sources/LiveVoiceOutput.swift': 'e7eb49b695fe826abfab5a48ab50177d5525d5ab7f6d53dbbd279d96439b7752', 'Sources/MediaPaths.swift': 'facd2245b628c4d4743c00fe822b282639d49e713388a39abd486e68f5d57ab0', 'Sources/MediaStage.swift': '049e8d92111fd29b272e56f24ae1eaffe959b83efc54156696f300042d4c5021', 'Sources/MediaVolumeFeedback.swift': '8b8e666fe746c32d4192cd43e9a9bc21b5f89e59d926acb21e9d72b3f721426e', 'Sources/MenuWorkarea.swift': '589bca1f02c4b7b966c05605a7b21a78568875a01f732fd88583575d9fb9c84f', 'Sources/MetalStage.swift': '3a3708fbf281eee9701fb7d1a7d18cdd594e83d4009d588ac27e2ce7a773c880', 'Sources/Narration.swift': '1e8b139c378bc1e5b034fcbd1574df264882584813e06849a31bf4bd5c034bde', 'Sources/OriginalControls.swift': 'c747be8887e2062b2cffee537c6eff5744b3f9b8f180b80306803c9e7d2e9469', 'Sources/OriginalExtras.swift': '5d1854964dd1ce22d7367d4a4c44c32253d9d613eaf06b62bdc71763f8b204a6', 'Sources/OriginalPanels.swift': '1b6d32cfd047b89eb5cb30e76357de99c390c2c2003e24b30318536410acc664', 'Sources/OriginalSettings.swift': 'd512941741b482a5f3fe3f4d1f57bd33bd794e90b72eb12894a5438fb7ed9c11', 'Sources/OutsideControls.swift': '1c36d94d15ace558fab2091d52b7ca86e5b9a8c0758b1eeb133af9d343f885cd', 'Sources/PacGraphic.swift': 'fe691e03e704dad8b674d4b8eedfd413e5ca94798f8cef119e0e501d4c178e0a', 'Sources/PackInstaller.swift': 'ad7cbf6f56393123da4394ae6c13b378bdf5ccd68af5d24e274f7acd45cdb47b', 'Sources/PortraitRoom.swift': '5babb2271e54f25e94d681da90bc55621cb3f6c15109ee7694d6d764a80bb87c', 'Sources/Preferences.swift': '31a8496bb25e88128ca3118d8ddbfa4c371c723b91a2a1af5b3ebceef850561a', 'Sources/ProfileDocuments.swift': '709b5986cd3bc246ee9935b7fa6460b8602059453ca0147346d665bf80019c3b', 'Sources/ProfileStore.swift': '43a2633840d5b1ad418405ff93932d151071558b034063a74d0e965fa4e8bb75', 'Sources/ProgressJournal.swift': 'cad7e45b98007647d02c298047fff83b03055db6ebc01584b0ec29750408b1cf', 'Sources/ReaderCore.swift': '62ad77611dbe7e251375d9e34a61a6314aeb9501eacfef8f0e3f3c7642d8595c', 'Sources/ReaderInput.swift': 'f9e44294cf39cee0c30af5d034543b55c31b5f9d4e44f1c3de2c51f785903ecc', 'Sources/Reading.swift': '6c397d31bf5e5d76c070410dac1ce8ac91b8b7b326a6aa81e2ebbbcdaed212d2', 'Sources/RenderBudget.swift': '1b4d01a4532c0f4f0003f2a4330a6a959eed25e7b8faac251eb3df14e4bf37ab', 'Sources/RenderCore.swift': '00732aa115c9ed6555fa7ef1282bcac2620baae5cbfe555ac481ab7831f1d76e', 'Sources/SaveBank.swift': '70e04435880abefa8fe0e58a65b1be075f75785acc128f661f04ca4f7e8b1ccc', 'Sources/SaveTransfer.swift': 'd69c97231056d58db3da4ad6af8e04e74ca90e9fdf944d82798ddf66bf046660', 'Sources/SceneExport.swift': 'e4b3c5c9c359dc94fef695dd0cf6e3add4f400f8c9baba4b357b343cba41c2db', 'Sources/Settings.swift': '698781abc80dd9acfc181af944183a34f6f9ec1a04351ad4bbbaff7ee866a68a', 'Sources/SharedModelStore.swift': 'd0244b5dfcc2d9aae34a1f2c4b12b232ac9683bc79044ff63d4c058def74dc75', 'Sources/Shelf.swift': '61265bd4fa291133405d32c91ea224c564ba4b62618b08de303c6fb3d97870f0', 'Sources/ShelfInteraction.swift': 'ae439da68998aabf3256972d51c236154d21e76c5c7b04e81dc09d2063f8ae06', 'Sources/ShelfPaging.swift': 'd3a013dd223315a63de4e7d7768005219b6131c1420c8f5d2c5ec6c2ca2cdedf', 'Sources/SimulatorChecks.swift': '5a3b1118a9e310633e11ca77c2aa4e38eb24ce799b2b39bd5f8a5a71098a9264', 'Sources/SpeechQueue.swift': 'd7f31e8d4797e225af0f216d36b327b8e5d787c21263ce0ebf70a82b64786d23', 'Sources/SpeechWorkshop.swift': '6b89642482d031f48bf67aeb4f60a4407632ab3feeb5176ca089aefc2d10a73e', 'Sources/Stage.swift': '7eb7578677eab82bb9bd4319de1d8622098fcd82aeb99e99f4627a5267cea192', 'Sources/StorageActions.swift': 'd493ac3039ba8c68323b8e64c05f68f54b0b129b2ceb4fd287caa933ef62d821', 'Sources/StorageRequests.swift': 'c9473f6d1cae030199f1e52a549661d5d91686fb4e19ca2a06d713a76926c78d', 'Sources/StorageShortcuts.swift': '1b4ae3087623ddee959bb81b9b7dba094daee16e10d003d474e7a19cc2993692', 'Sources/Story.swift': 'a10abaef5b94a88072599f410860b2eace52e02117eaf2f19b8fdd25c27f4b92', 'Sources/StoryArt.swift': 'a7f13b36a2c54f8a27b7aa16cfeab542c7e331c10002511179429476abaf9a01', 'Sources/StoryCollection.swift': '1b7f54c9ff55e235ad93f6d033983d61e777416df0685a4e1849943221115cbc', 'Sources/StoryDecoder.swift': 'b55d45b189e484d675cad7467347a841a5fd440cf96bd03ae6914863bad4b5cf', 'Sources/StoryIndex.swift': 'b7dd94bdedfe4e2c950e7290b1c9cadbf15434eb5454af2183d623ee62969475', 'Sources/StoryProgram.swift': '6cc8480bbe96471d704cc0049337357727c25bdae85c41f790e2d06783e162c1', 'Sources/StoryStage.swift': '36ce72d2665fe661951a4a1a2c81619f6787668bdad9ae2c05b82233290f5bb9', 'Sources/StoryTheme.swift': '7a0f1a74af75025965057fa2e2d4be84539478af08c0aab5da77d111d8e77224', 'Sources/SubtitlePages.swift': '70a56263a5b6fa244387d6a3280c38383140d249b632947641e045744be9ffbc', 'Sources/SystemSound.swift': '7e4249a44e4c65ef1d1e1cc40c14a025c2c4310a25bb991893207c45898cff53', 'Sources/VSANETalker.swift': 'e1850fcc2953a8a4909c5222480b1937c39ab56a36a0914e113297a59a453cb2', 'Sources/VSAudio.swift': '14cd887abfc09571e15340115435adbe34c071c10e7bb73bf8cd8e98c5a2c8b1', 'Sources/VSContour.swift': 'f73bb36f5c591b3ad807544fedd7fc0e52dc2757dc567e7d029c6853ff8bd08d', 'Sources/VSCoreMLVocoder.swift': '40bf690451127ab4b523279ca3e5056e952dfdbb938a850925529c53799ca51e', 'Sources/VSHostTables.swift': 'fe7e11ca59c2b0059e675392b7c08a899b493970911b0c481a66188d9348eeee', 'Sources/VSInstaller.swift': 'b32572dac66c23a0400c61b4cca09452db4e89dc6d9d7171c37ee035aafac377', 'Sources/VSKVPrefix.swift': '29a8aab244b07b6e666b3f7f9ff71dae176589380d436d082ffbf9f85b2dfd90', 'Sources/VSModelImport.swift': 'b0c3f7c11e00d71494b4c52d94f64dff9c4a810dfc7a4d35b4c42c84b6b87455', 'Sources/VSNPY.swift': 'dcad058f564dcf6fd79b9d8c2bf9072af007dd2522265ea3057d6e1111a807d8', 'Sources/VSProsody.swift': '37a5f3f4106668f23c4fa6bf46b903714a5eb013488ca22602396730e8b7b18f', 'Sources/VSQwenANEEngine.swift': '2fa1cc5e71c94fa5a18fec50bfe505f80f3e71e37184d0273d220595ec4ec604', 'Sources/VSQwenBreak.swift': 'fa2599bbf972da200d0ef34b82f109dd3e6e68e460d75cfab2eaadb64a0a7507', 'Sources/VSQwenMel.swift': '9c241806cb3803c1537bce628de252793009b7ec9aed941032e4415ec64f6616', 'Sources/VSQwenSilence.swift': 'f13e26aef08e02e76dfd0f79b373dc413f0354e245863b3209bdb7a0172b3816', 'Sources/VSQwenStreamTrim.swift': 'f43c0582961ba8c64908a4e0d296da25a392a737f051560f3e6c5c59c22ca09f', 'Sources/VSQwenVoiceFiles.swift': 'aeb1e52cabc34cec299692d8ddbc810cab2ee5631b7145e96c9e0cbc5ad565ba', 'Sources/VSReference.swift': '6b886f9caba0647da178520f1cdf4b08a984c55e52b7fd643b8c971cf92fa966', 'Sources/VSSampler.swift': 'e79eb85dfd4d82c5536092d5628bb8b0632607f34289ba1b28f90c4d3a6cd97e', 'Sources/VSSpeaker.swift': '0b758b7b3b6f86c6b9c5bd6e567301d6086fd7d70a0a032a70775005c814acfb', 'Sources/VSSynthesis.swift': '80378edc6d7dcad90f0d589f95b848e36b72cee4950c37084a112c6373fa2dc2', 'Sources/VSTokenizer.swift': '5e6107f37ba04b4f61e91898e650e60ba7ad2e0f778733dcd50772129d89f5b9', 'Sources/VSTrial.swift': 'dcb70dd07ca1117a1b419def468d80780614b13dd5fc5b9a3cf41665b749b6a0', 'Sources/VSVocoderHead.swift': 'ef1e3c5737014165be95f1e6d3cef2eb94c69186e703f70ace892dddb5d9eada', 'Sources/VSVoiceCache.swift': '8b015c14a6f7ca79f83cbf35fbad957d1dce1a046a9e0bbca697adf4018ab8aa', 'Sources/VSWeights.swift': '1153eb961ea4bd9b135feeda5a7355e56494dd5947cebc74050c570cb7eecdf6', 'Sources/Visual.swift': '3e01815b95d9aaf06166ab176b8d906d5847eb5b6b00828d4f4b3341b6c90c2e', 'Sources/VolumeMeterBounds.swift': 'a1b938c64e45face2c196c4340130116eb0cdfe077ef7b98e35d53229d4bb563', 'ja.lproj/AppShortcuts.strings': 'bfaa408c61a7bf2bb0232ce9a6e94758990b786f6233c096027fbd24b098de60', 'ja.lproj/InfoPlist.strings': '2943cbd0c1975727fb62a507a7092fb676244b721f7d84ad11407e1fd8b44410', 'ja.lproj/Localizable.strings': '6aca0c295f76565a91a2af014e7211d4b57d76512b8f1e639077fc5ebb1841e6', 'zh-Hans.lproj/AppShortcuts.strings': '2c1fd67c528f57b426e23757d127c822b41104803c38246c34d3a99d1de33a3c', 'zh-Hans.lproj/InfoPlist.strings': 'c94881c2584ce570a39a6059dd4c39a9ddee388b68bf8a45d35a7136f544dbe2', 'zh-Hans.lproj/Localizable.strings': '4c10988f19fb8802e203b50e5a57c3546c16fbe2858b7b87f011e4ddc1b3c19d', 'Tests/FairiesUITests.swift': 'dac6e595593bd7443958a567600880d619f1d49b6f5d1744504c485d3121a0b0', '.github/workflows/artwork.yml': '43ecab7fd7a79e5b361726a6ebb9b4f8a423848a699f5a128cd6acab35f91a7b'}
LOGICAL='98a513cf81537724cc06c296ebef98d49d9e7ceb4e16a79248c22662f03be65f'
MANIFEST='artwork-files.json'
SCRIPT='run_artwork.py'
UI='Tests/FairiesUITests.swift'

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

def compact_proof(rows):
    """The runner copies precisely this function. AM137 owns method and job binding."""
    if type(rows) not in (list, tuple) or len(rows) != 8:
        return False
    for phase, row in enumerate(rows, 1):
        if type(row) not in (list, tuple) or len(row) != 10:
            return False
        if any((type(v) is not int or not 0 <= v <= 4096 for v in row)):
            return False
        suite, seq, w, h, x, y, sw, sh, ew, eh = row
        if (suite, seq) != (1, phase) or not (w > h and sw > sh):
            return False
        if x + sw > w + 1 or y + sh > h + 1 or ew > sw or (eh > sh):
            return False
        if list(row[2:8]) != list(rows[0][2:8]):
            return False
        if phase <= 4:
            if (ew, eh) != (196, 130):
                return False
        elif phase <= 7:
            if ew <= 196 or eh <= 130 or list(row[8:]) != list(rows[4][8:]):
                return False
        elif ew <= 196 or eh <= 130:
            return False
    return True
def check_compact(data,lower,upper,proof):
    if type(data) is not list or len(data)!=8:
        return False
    cursor=lower
    for i,trace in enumerate(data,1):
        if type(trace)is not list or len(trace)!=11 or any(type(x)is not int for x in trace):
            return False
        line,suite,phase,w,h,x,y,sw,sh,vw,vh=trace
        if not (cursor<line<upper and suite==1 and phase==i and
                all(0<=p<=4096 for p in trace[3:]) and 0<vw<=sw<=w and 0<vh<=sh<=h):
            return False
        if x+sw>w+1 or y+sh>h+1:
            return False
        cursor=line
    try:return proof([t[1:] for t in data]) is True
    except (ValueError,TypeError,ArithmeticError,AssertionError):return False

# The only emitted values are platform metadata, digests, method names and integer positions.
# No Xcode output, PNGs, accessibility labels, file paths or user data are copied.
def compact(value):
    return json.dumps(value,ensure_ascii=False,sort_keys=True,separators=(',',':')).encode()
def sha(b):
    return hashlib.sha256(b).hexdigest()
def digest(value):
    return sha(compact(value))
def inventory(root):
    tracked={p.relative_to(root).as_posix():p for p in root.rglob('*')
             if p.relative_to(root).parts[0]!='.git' and p.is_file()}
    need(len(tracked)==118 and all(not p.is_symlink() and p.resolve().is_relative_to(root.resolve())
              for p in tracked.values()),'invalid checkout')
    return {k:sha(p.read_bytes()) for k,p in tracked.items()}
def verify(root):
    hashes=inventory(root)
    stamp=hashes.pop(MANIFEST)
    need(set(hashes)==set(EXPECTED)|{SCRIPT} and all(hashes[k]==v for k,v in EXPECTED.items()),'changed simulator input')
    expected=dict(files=hashes,selected={k:TESTS for k in ('iPhone','iPad')},tests=TESTS,plan=PLAN_SHA,
                  logical=LOGICAL,version='1.3.7')
    need(stamp==sha(compact(expected)+b'\n'),'manifest changed')
    return stamp

def gate(family,env):
    need(family in MODELS and env.get('GITHUB_ACTIONS')=='true' and env.get('GITHUB_EVENT_NAME')=='push'
          and env.get('GITHUB_REF')=='refs/heads/ci/engine-artwork-137' and env.get('GITHUB_JOB')=='artwork'
          and env.get('GITHUB_RUN_ATTEMPT')=='1' and env.get('ARTWORK_FAMILY')==family
          and re.fullmatch('[0-9a-f]{40}',env.get('GITHUB_SHA','')) and len(set(env['GITHUB_SHA']))>1
          and re.fullmatch('[1-9][0-9]{0,17}',env.get('GITHUB_RUN_ID','')),'not an isolated, first-attempt artwork run')
    return dict(family=family,attempt=1,run=int(env['GITHUB_RUN_ID']),sha=env['GITHUB_SHA'])

CASE=re.compile(r"Test Case '-\[(?:FairiesUITests\.)?Artwork137Tests (test[A-Za-z0-9]+)\]' (started|passed|failed|skipped)(?: \([0-9.]+ seconds?\))?\.")
POINT=re.compile(r'AM137 ([1-9]|10) (0|[1-9][0-9]?) (0|[1-9][0-9]{0,2}) ([0-3])')
GEOMETRY=re.compile(r'CP137(?: (?:0|[1-9][0-9]{0,3})){10}')
def native_rows(raw):
    found=[];live=None;ids=set()
    for line_no,line in enumerate(raw.splitlines(),1):
        t=line.strip()
        event=CASE.fullmatch(t)
        if event:
            need(event[1] in TESTS,'unexpected method')
            m=TESTS.index(event[1])+1
            if event[2]=='started':
                need(live is None and m not in ids,'repeated method')
                ids.add(m);live=m;begin=line_no;pos=[];windows=[]
            else:
                need(live==m and event[2]=='passed' and len(pos)==len(ORDER[str(m)]),'method failed or incomplete')
                if m==1:
                    need(check_compact(windows,pos[-2][0],pos[-1][0],compact_proof),'unverified compact marks')
                else:
                    need(not windows,'unexpected compact owner')
                found.append([m,begin,line_no,pos,windows]);live=None
        elif t.startswith('Test Case '):
            raise ValueError('unexpected method scope')
        elif 'CP137' in t:
            need(GEOMETRY.fullmatch(t) and live==1 and len(pos)==len(ORDER['1'])-1 and len(windows)<8,
                 'mixed display geometry')
            windows.append([line_no,*map(int,t.split()[1:])])
        elif 'AM137 ' in t or t=='AM137':
            g=POINT.fullmatch(t)
            need(g and live is not None and int(g[1])==live,'unexpected marker')
            sequence=ORDER[str(live)]
            value=list(map(int,g.groups()[1:]))
            need(len(pos)<len(sequence) and sequence[len(pos)]==value,'order, id or phase changed')
            pos.append([line_no]+value)
    need(live is None and len(found)==len(TESTS)==len(ids),'missing methods')
    return found

def proof(raw,summary,details,context,stamp,device,runtime):
    verify_result(summary,details,device,runtime)
    entries=native_rows(raw)
    head=dict(context,format=1,fixture=stamp,ui=EXPECTED[UI],plan=PLAN_SHA,logical=LOGICAL,
              runtime=runtime,lines=len(raw.splitlines()),n=len(entries),records=digest(entries),
              native=digest([summary,details]),stdout=sha(raw.encode()))
    return ['AM137 PROOF '+compact(head).decode()]+['AM137 METHOD '+compact(x).decode() for x in entries]

def measured(output,args,stamp,device,runtime,context,read):
    bundle=args[args.index('-resultBundlePath')+1]
    def report(kind):
        return json.loads(read('xcrun','xcresulttool','get','test-results',kind,'--path',bundle))
    active=None;count=0
    for line in output.stdout.splitlines():
        t=line.strip()
        hit=CASE.fullmatch(t)
        if hit and hit[1] in TESTS:
            if hit[2]=='started':
                active=TESTS.index(hit[1])+1;count=0
            elif hit[2]!='passed' and active and hit[1]==TESTS[active-1] and count:
                print('AM137 LAST',active,count,*ORDER[str(active)][count-1],flush=True)
            print('RECHECK method',hit[1],hit[2],flush=True)
            if hit[2]!='started':active=None
        elif active and (g:=POINT.fullmatch(t)):
            steps=ORDER[str(active)]
            if int(g[1])==active and count<len(steps) and list(map(int,g.groups()[1:]))==steps[count]:
                count+=1
    summary=report('summary')
    counts={k:summary.get(k) if type(summary.get(k)) is int else None
            for k in ('passedTests','failedTests','skippedTests','totalTestCount')}
    print('Result',output.returncode,compact(counts).decode(),flush=True)
    need(output.returncode==0,'unsuccessful test process')
    details=report('tests')
    lines=proof(output.stdout,summary,details,context,stamp,device,runtime)
    for line in lines:print(line,flush=True)
    print(json.dumps(dict(family=context['family'],fixtureSHA256=stamp,tests=TESTS),separators=(',',':')),flush=True)

def run(family):
    ctx=gate(family,os.environ)
    need(platform.system()=='Darwin','Apple hardware required')
    stamp=verify(ROOT)
    xcodes=[(tuple(map(int,re.findall(r"\d+",p.name))),p/"Contents/Developer")
            for p in Path("/Applications").glob("Xcode_26*.app")
            if "beta" not in p.name.lower() and (p/"Contents/Developer").is_dir()]
    need(xcodes,"preinstalled stable Xcode 26 unavailable")
    os.environ['DEVELOPER_DIR']=str(max(xcodes)[1])
    def read(*cmd,timeout=120):
        return subprocess.check_output(cmd,cwd=ROOT,text=True,timeout=timeout,stderr=subprocess.PIPE).strip()
    def sim(*args,timeout=120):return read('xcrun','simctl',*args,timeout=timeout)
    compiler=read('xcodebuild','-version')
    need(re.fullmatch(r'Xcode 26(?:\.\d+){1,2}',compiler.splitlines()[0]),'unexpected compiler')
    print('Fixture',stamp,compiler.splitlines()[0],flush=True)
    read('xcrun','--sdk','iphonesimulator','--find','metal')
    before=available_devices(sim)
    title,kind,runtime=select_hardware(before,family)
    tag='ArtworkProbe-'+str(uuid.uuid4())
    udid=str(uuid.UUID(sim('create',tag,kind,runtime))).upper()
    need(all(m['udid'].upper()!=udid for group in before['devices'].values() for m in group),'not new')
    check_created(sim,udid,tag,kind,runtime)
    try:
        sim('bootstatus',udid,'-b',timeout=600)
        with TemporaryDirectory(prefix='artwork137-') as temp:
            scratch=Path(temp)
            args=invocation(udid,scratch)
            pos=args.index('-only-testing:'+TARGET+'/'+TARGET)
            args[pos:pos+1]=['-only-testing:'+TARGET+'/Artwork137Tests/'+test for test in TESTS]
            check_created(sim,udid,tag,kind,runtime,booted=True)
            output=subprocess.run(args,cwd=ROOT,text=True,errors='replace',stdout=subprocess.PIPE,
                                  stderr=subprocess.STDOUT,timeout=4800)
            measured(output,args,stamp,udid,runtime,ctx,read)
    finally:
        check_created(sim,udid,tag,kind,runtime)
        sim('shutdown',udid)
        check_created(sim,udid,tag,kind,runtime)
        sim('delete',udid)
if __name__=="__main__":
    need(len(sys.argv)==2,'explicit family required')
    run(sys.argv[1])
