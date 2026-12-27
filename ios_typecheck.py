"""Standalone source-only Apple SDK preflight. Does not build an application or run a game."""
from __future__ import annotations

import argparse
from collections import Counter
import hashlib
import json
from pathlib import Path, PurePosixPath
import platform
import plistlib
import re
import struct
import subprocess
import sys
from tempfile import TemporaryDirectory
from xml.etree import ElementTree
from zlib import crc32


PROJECT = "Fairies.xcodeproj"
APP = "Fairies"
UITEST = APP + "UITests"
APP_SCHEME = APP + ".xcscheme"
TEST_SCHEME = APP + "Checks.xcscheme"
IOS = "16.0"
SDK_NAMES = ("iphoneos", "iphonesimulator")
SCHEMES = PROJECT + "/xcshareddata/xcschemes/"
GRAPHICS = "Assets.xcassets"
ICON = GRAPHICS + "/AppIcon.appiconset/"
L10N_LANGS = ("zh-Hans", "ja")
L10N_TABLES = ("AppShortcuts.strings", "InfoPlist.strings", "Localizable.strings")
L10N_FILES = tuple(lang+".lproj/"+table for lang in L10N_LANGS for table in L10N_TABLES)
L10N_HASHES = {
    "zh-Hans.lproj/InfoPlist.strings": "c94881c2584ce570a39a6059dd4c39a9ddee388b68bf8a45d35a7136f544dbe2",
    "zh-Hans.lproj/Localizable.strings": "4c10988f19fb8802e203b50e5a57c3546c16fbe2858b7b87f011e4ddc1b3c19d",
    "zh-Hans.lproj/AppShortcuts.strings": "2c1fd67c528f57b426e23757d127c822b41104803c38246c34d3a99d1de33a3c",
    "Settings.bundle/zh-Hans.lproj/Root.strings": "fcfc19c6b78caa577dacd600f80c1c989e9a822a0967130c925d48a57a9d39da",
    "ja.lproj/InfoPlist.strings": "2943cbd0c1975727fb62a507a7092fb676244b721f7d84ad11407e1fd8b44410",
    "ja.lproj/Localizable.strings": "6aca0c295f76565a91a2af014e7211d4b57d76512b8f1e639077fc5ebb1841e6",
    "ja.lproj/AppShortcuts.strings": "bfaa408c61a7bf2bb0232ce9a6e94758990b786f6233c096027fbd24b098de60",
    "Settings.bundle/ja.lproj/Root.strings": "79163cfc99aca97820c1c8d702b4e87e89388558406fdfc72d1fd60bb86b0b80"
}
RESOURCES = tuple(L10N_HASHES) + ("Info.plist", "Content/README.txt", "Settings.bundle/Root.plist", GRAPHICS + "/Contents.json",
             ICON + "Contents.json", ICON + "Icon.png", SCHEMES + APP_SCHEME, SCHEMES + TEST_SCHEME)
HEADER = "Sources/HalfRows.h"
HEADER_SHA256 = "707d712b80f3fcd7539aa5c6ebc5db9717c42d9faabc6316902590579e6311e2"
NATIVE_FLAG = "VOICE_NATIVE_ROWS"
TYPES = {".swift":"sourcecode.swift", ".metal":"sourcecode.metal"}
SETTINGS_PATH = "Settings.bundle/Root.plist"
SETTINGS_SHA256 = "98c36c00b2dec72adf89a67f6d8a2ab00074c24f58ac87fcbb06c37ccc2abce2"
SETTINGS = {
    "RendererResolution":("screen",["screen","source","p720","p1080","p1440"]),
    "RendererMetalFX":(True,None),
    "RendererColorMode":("perceptual",["perceptual","linear","hdr"]),
    "RendererHDRDisplay":(False,None),
    "RendererCadence":("high",["high","hz90","adaptive","standard","demand"]),
    "RendererPreload":(True,None),
    "RendererFreshCapture":(False,None),
    "RendererNativeThumbnails":(False,None),
    "RendererReducedFilter":("auto",["auto","linear","nearest"]),
    "RendererFullFilter":("auto",["auto","linear","nearest"]),
    "ReaderCloudSavesEnabled":(False,None),
    "ReaderRequestClearCaches":(False,None), "ReaderRequestClearModels":(False,None),
    "ReaderRequestClearPackages":(False,None), "ReaderRequestExportSaves":(False,None),
    "ReaderKeyboardEnabled":(True,None),"ReaderMouseEnabled":(True,None),"ReaderGamepadEnabled":(True,None),
    "RendererSoftware":(False,None),
    "MetalHUDForceEnabled":(False,None),
    "RendererFrameCounter":(False,None),
    "SpeechLocalMandarin":(False,None),
    "SpeechPreloadDepth":("10",[str(n) for n in range(1,11)]),
}


def require(condition, reason):
    if not condition:
        raise ValueError(reason)


def regular(root, rel):
    value = PurePosixPath(rel)
    require(not value.is_absolute() and ".." not in value.parts and ":" not in rel and "\\" not in rel,
            "unsafe path in project")
    source = root / value
    require(source.is_file() and source.absolute() == source.resolve() and source.resolve().is_relative_to(root),
            "missing or redirected fixture " + rel)
    return source


def once(values, message):
    require(len(values) == 1, message)
    return values[0]


def unique(items, message):
    items = list(items)
    require(len(items) == len(set(items)), message)
    return items


# Only the OpenStep property list subset used by the two native targets.
# Parse object IDs and arrays rather than searching for a filename anywhere in the project.
LEXER = re.compile(r'\s+|//[^\n]*|/\*.*?\*/|"(?:[^"\\]|\\.)*"|[{}()=;,]|[A-Za-z0-9_./+$-]+', re.S)


def project_object(text):
    at, tokens = 0, []
    while at < len(text):
        token = LEXER.match(text, at)
        require(token is not None, "invalid project token at offset " + str(at))
        at = token.end()
        word = token.group()
        if not word.isspace() and not word.startswith(("//", "/*")):
            tokens.append(word)
    tokens.reverse()

    def take():
        require(tokens, "premature end of project")
        return tokens.pop()

    def read(depth):
        require(depth <= 36, "deep project nesting")
        token = take()
        if token == "{":
            result = {}
            while tokens and tokens[-1] != "}":
                key = read(depth+1)
                require(isinstance(key, str) and key not in result, "duplicate property or object ID")
                require(take() == "=", "missing property operator")
                result[key] = read(depth+1)
                require(take() == ";", "missing property terminator")
            require(take() == "}", "unterminated property map")
            return result
        if token == "(":
            result = []
            while tokens and tokens[-1] != ")":
                result.append(read(depth+1))
                if tokens and tokens[-1] != ")":
                    require(take() == ",", "missing array separator")
            require(take() == ")", "unterminated array")
            return result
        require(token not in ("}",")",",",";","="), "unexpected separator")
        return json.loads(token) if token.startswith('"') else token

    result = read(0)
    require(not tokens and isinstance(result,dict), "invalid project")
    return result


def project_graph(root, *, legacy_template=False):
    data = project_object(regular(root, PROJECT + "/project.pbxproj").read_text("utf-8-sig"))
    objects = data["objects"]
    refs = {}
    reached = set()
    localized = set()
    allowed = {"PBXVariantGroup","PBXFileReference","PBXBuildFile","PBXGroup","PBXProject","PBXNativeTarget",
               "XCConfigurationList","XCBuildConfiguration","PBXContainerItemProxy","PBXTargetDependency",
               "PBXSourcesBuildPhase","PBXResourcesBuildPhase","PBXFrameworksBuildPhase"}
    for key,obj in objects.items():
        require(re.fullmatch("[A-F0-9]{24}",key) and obj["isa"] in allowed, "unknown project object")
        require(not ({"shellScript","packageReferences","baseConfigurationReference"} & obj.keys()),
                "unexpected external configuration")

    def get(identifier, *classes):
        obj = objects.get(identifier)
        require(obj is not None and obj["isa"] in classes, "broken reference " + identifier)
        reached.add(identifier)
        return obj

    def group(identifier, prefix):
        require(identifier not in reached, "duplicate or cyclic file group")
        item = get(identifier,"PBXGroup","PBXFileReference","PBXVariantGroup")
        path = item.get("path","")
        require(not path.startswith("/") and not set(path.split("/")) & {"..","."} and
                "\\" not in path and ":" not in path, "unresolved group path")
        if item["isa"] == "PBXVariantGroup":
            table = item.get("name")
            require(identifier in objects[root_node["mainGroup"]]["children"] and not prefix.parts and
                    set(item)=={"isa","name","children","sourceTree"} and item["sourceTree"]=="<group>" and
                    table in L10N_TABLES and len(item["children"])==2, "unexpected variant group")
            for lang, child in zip(L10N_LANGS,item["children"]):
                require(child not in reached and get(child,"PBXFileReference") == {
                    "isa":"PBXFileReference","sourceTree":"<group>","lastKnownFileType":"text.plist.strings",
                    "name":lang,"path":lang+".lproj/"+table}, "unexpected localization child")
            refs[identifier] = table
            localized.add(table)
        elif item["isa"] == "PBXGroup":
            require(item["sourceTree"]=="<group>", "unknown group base")
            for child in item["children"]:
                group(child,prefix / path)
        else:
            require(path and item["sourceTree"] in ("<group>","BUILT_PRODUCTS_DIR"), "unknown file base")
            refs[identifier] = (prefix/path).as_posix()

    def configs(node):
        group = get(node["buildConfigurationList"],"XCConfigurationList")
        require(group["defaultConfigurationName"] == "Release", "invalid default configuration")
        rows = [get(identifier,"XCBuildConfiguration") for identifier in group["buildConfigurations"]]
        result = {x["name"]:x["buildSettings"] for x in rows}
        require(len(rows)==2 and set(result)=={"Debug","Release"}, "invalid configurations")
        dangerous = {"SWIFT_EXEC","SWIFT_DRIVER_SWIFT_FRONTEND_EXEC","LD","CC","CXX","OTHER_SWIFT_FLAGS",
                     "OTHER_LDFLAGS","EXCLUDED_SOURCE_FILE_NAMES","INCLUDED_SOURCE_FILE_NAMES","EXCLUDED_ARCHS"}
        require(all(not any(k.split("[")[0] in dangerous for k in row) for row in result.values()),
                "custom toolchain or file override")
        return result

    root_node=get(data["rootObject"],"PBXProject")
    group(root_node["mainGroup"],PurePosixPath())
    expected_tables = () if legacy_template else L10N_TABLES
    require(localized == set(expected_tables) and (legacy_template or all(
            root_node["knownRegions"].count(lang)==1 for lang in L10N_LANGS)), "incomplete app localization")
    unique(refs.values(),"two file references have the same path")
    headers=sorted("Sources/"+p.name for p in (root/"Sources").iterdir() if p.suffix.lower()==".h")
    require(headers in ([],[HEADER]) and headers==sorted(p for p in refs.values() if p.endswith(".h")),
            "unknown or unresolved native header")
    if headers:
        identifier=once([key for key,path in refs.items() if path==HEADER],"duplicate bridging header")
        require(objects[identifier].get("lastKnownFileType")=="sourcecode.c.h" and
                hashlib.sha256(regular(root,HEADER).read_bytes().replace(b"\r\n",b"\n")).hexdigest()==HEADER_SHA256,
                "unreviewed native code")
    project_configs = configs(root_node)
    for key,setting in project_configs.items():
        require(not any(k.startswith("SWIFT_OBJC_BRIDGING_HEADER") for k in setting),
                "project-wide bridge not allowed")
        require(setting["SDKROOT"]=="iphoneos" and setting["IPHONEOS_DEPLOYMENT_TARGET"]==IOS and
                setting["SWIFT_VERSION"]=="5.0" and setting["SWIFT_STRICT_CONCURRENCY"]=="minimal",
                "SDK, Swift or OS baseline changed")
        require(("DEBUG" in setting.get("SWIFT_ACTIVE_COMPILATION_CONDITIONS",[]))==(key=="Debug"),
                "unverified build condition")
    require(refs and "Info.plist" in refs.values(), "missing Info.plist reference")
    targets = {get(i,"PBXNativeTarget")["name"]:i for i in root_node["targets"]}
    require(set(targets)=={APP,UITEST} and len(root_node["targets"])==2, "unexpected target")
    disk_sources = sorted("Sources/"+p.name for p in (root/"Sources").iterdir() if p.suffix in TYPES)
    require(disk_sources and all(re.fullmatch(r"Sources/[A-Za-z][A-Za-z0-9_]*\.(swift|metal)",n)
                                 for n in disk_sources), "unsafe source names")
    unique([x.casefold() for x in disk_sources],"case-insensitive filename collision")
    for n in disk_sources+["Tests/FairiesUITests.swift"]:
        regular(root,n)
    info = {}
    all_build_ids = set()
    for name,i in targets.items():
        test = name==UITEST
        node = get(i,"PBXNativeTarget")
        product = refs.get(node["productReference"])
        require(product==name+(".xctest" if test else ".app") and not node["buildRules"], "wrong native product")
        require(node["productType"]=="com.apple.product-type."+("bundle.ui-testing" if test else "application"),
                "invalid product type")
        if test:
            dependency=get(once(node["dependencies"],"UI target dependency"),"PBXTargetDependency")
            proxy=get(dependency["targetProxy"],"PBXContainerItemProxy")
            require(dependency["target"]==proxy["remoteGlobalIDString"]==targets[APP] and
                    proxy["containerPortal"]==data["rootObject"],"UI dependency mismatch")
        else:
            require(not node["dependencies"],"unexpected app dependency")
        phases={}
        for phase_id in node["buildPhases"]:
            phase = get(phase_id,"PBXSourcesBuildPhase","PBXResourcesBuildPhase","PBXFrameworksBuildPhase")
            require(phase["isa"] not in phases and phase["runOnlyForDeploymentPostprocessing"]=="0"
                    and phase["buildActionMask"]=="2147483647", "duplicate or conditional phase")
            items=[]
            for identifier in phase["files"]:
                require(identifier not in all_build_ids,"repeated build entry")
                all_build_ids.add(identifier)
                obj = get(identifier,"PBXBuildFile")
                require(set(obj) == {"isa","fileRef"} and obj["fileRef"] in refs,"filtered or missing source")
                path = refs[obj["fileRef"]]
                suffix = PurePosixPath(path).suffix
                if suffix in TYPES:
                    require(objects[obj["fileRef"]]["lastKnownFileType"]==TYPES[suffix],"source language mismatch")
                items.append(path)
            phases[phase["isa"]] = sorted(unique(items,"repeated file in target"))
        expected=["Tests/FairiesUITests.swift"] if test else disk_sources
        require(phases["PBXSourcesBuildPhase"] == expected,"source list differs from disk for "+name)
        require(phases["PBXResourcesBuildPhase"] == ([] if test else sorted([GRAPHICS,"Content","Settings.bundle",*expected_tables])),
                "resource membership changed")
        require(not phases["PBXFrameworksBuildPhase"],"additional framework to inspect")
        config = configs(node)
        for key,cfg in config.items():
            bridge=HEADER if headers and not test else None
            require(cfg.get("SWIFT_OBJC_BRIDGING_HEADER")==bridge and
                    not any(k.startswith(("SWIFT_OBJC_BRIDGING_HEADER[","SWIFT_ACTIVE_COMPILATION_CONDITIONS["))
                            for k in cfg),"unexpected bridge or architecture override")
            if bridge:
                require(cfg.get("SWIFT_ACTIVE_COMPILATION_CONDITIONS")==["$(inherited)",NATIVE_FLAG],
                        "missing native reader flag")
            require(cfg["TARGETED_DEVICE_FAMILY"]=="1,2" and cfg["SUPPORTS_MACCATALYST"]=="NO" and
                    cfg["SUPPORTED_PLATFORMS"]==("iphonesimulator" if test else "iphoneos iphonesimulator"),
                    "platform mismatch")
            if test:
                require(cfg["TEST_TARGET_NAME"]==APP and cfg["GENERATE_INFOPLIST_FILE"]=="YES","test host")
            else:
                require(cfg["INFOPLIST_FILE"]=="Info.plist" and cfg["GENERATE_INFOPLIST_FILE"]=="NO" and
                        cfg["ASSETCATALOG_COMPILER_APPICON_NAME"]=="AppIcon","application manifest")
        info[name] = {"id":i,"product":product,"headers":[] if test else headers,"sources":expected,"resources":phases["PBXResourcesBuildPhase"],
                      "bundleIDs":{k:v["PRODUCT_BUNDLE_IDENTIFIER"] for k,v in config.items()}}
    require(reached==set(objects), "unreachable build object")
    for key in ("Debug","Release"):
        require(info[UITEST]["bundleIDs"][key] == info[APP]["bundleIDs"][key]+".uitests", "test identifier mismatch")
    return info


def schemes(root, targets):
    for file,expected in ((APP_SCHEME,[APP]),(TEST_SCHEME,[APP,UITEST])):
        scheme = ElementTree.fromstring(regular(root,SCHEMES+file).read_bytes())
        require(scheme.tag=="Scheme" and not list(scheme.iter("ExecutionAction")),"custom scheme action")
        build=[x.get("BlueprintName") for x in scheme.find("BuildAction").iter("BuildableReference")]
        require(build==expected,"shared scheme order")
        for ref in scheme.iter("BuildableReference"):
            target=targets[ref.get("BlueprintName")]
            require(ref.get("BlueprintIdentifier")==target["id"] and ref.get("BuildableName")==target["product"]
                    and ref.get("ReferencedContainer")=="container:"+PROJECT,"scheme reference")
        if file==TEST_SCHEME:
            tests = scheme.findall("./TestAction/Testables/TestableReference/BuildableReference")
            require(once(tests,"UI scheme tests").get("BlueprintName")==UITEST,"UI test bundle")


def neutral_resources(root):
    for item in RESOURCES:
        resource_file = regular(root,item)
        if item in L10N_HASHES:
            require(hashlib.sha256(resource_file.read_bytes().replace(b"\r\n",b"\n")).hexdigest()
                    == L10N_HASHES[item], "unreviewed language table "+item)
    for directory in ("Content","Settings.bundle",GRAPHICS,SCHEMES,*(lang+".lproj" for lang in L10N_LANGS)):
        names={p.relative_to(root).as_posix() for p in (root/directory).rglob("*") if p.is_file()}
        require(names=={p for p in RESOURCES if p.startswith(directory.rstrip("/")+"/")},
                "unexpected extra content in "+directory)
    info = plistlib.loads((root/"Info.plist").read_bytes())
    substitutions={"CFBundleIdentifier":"PRODUCT_BUNDLE_IDENTIFIER", "CFBundleShortVersionString":"MARKETING_VERSION",
                   "CFBundleExecutable":"EXECUTABLE_NAME","CFBundleVersion":"CURRENT_PROJECT_VERSION"}
    require(all(info[k]=="$("+v+")" for k,v in substitutions.items()),"Info.plist build variables")
    options = ("CADisableMinimumFrameDurationOnPhone","UIRequiresFullScreen","UIFileSharingEnabled",
               "LSSupportsOpeningDocumentsInPlace","GCSupportsGameMode","LSSupportsGameMode","LSRequiresIPhoneOS")
    require(all(info.get(k) is True for k in options),"required application option missing")
    require(info.get("CFBundlePackageType")=="APPL" and info.get("NSPhotoLibraryAddUsageDescription","").strip()
            and info.get("UIRequiresFullScreenIgnoredStartingWithVersion")=="26","Info.plist basics")
    orientation="UIInterfaceOrientation"
    phone = {orientation+"LandscapeLeft",orientation+"LandscapeRight"}
    ipad = phone|{orientation+"Portrait",orientation+"PortraitUpsideDown"}
    require(set(info["UISupportedInterfaceOrientations"])==phone and
            set(info["UISupportedInterfaceOrientations~ipad"])==ipad,"orientation declarations")
    adapter = (root/"Sources/FairiesApp.swift").read_text("utf-8-sig")
    for entry in ("prefersInterfaceOrientationLocked", "setNeedsUpdateOfPrefersInterfaceOrientationLocked",
                  "supportedInterfaceOrientations", "requestGeometryUpdate", "preferredScreenEdgesDeferringSystemGestures"):
        require(entry in adapter,"missing orientation or gesture policy "+entry)
    preferences = (root/"Sources/Preferences.swift").read_text("utf-8-sig")
    raw = regular(root,SETTINGS_PATH).read_bytes()
    plist = plistlib.loads(raw)
    specs = [s for s in plist["PreferenceSpecifiers"] if "Key" in s]
    require(len(specs)==len(SETTINGS) and {s["Key"] for s in specs}==set(SETTINGS),"system option keys")
    inputs = regular(root, "Sources/ReaderInput.swift").read_text("utf-8-sig")
    cloud = regular(root, "Sources/CloudSaves.swift").read_text("utf-8-sig")
    storage = regular(root, "Sources/StorageRequests.swift").read_text("utf-8-sig")
    for spec in specs:
        key=spec["Key"]
        consumer = (cloud if key == "ReaderCloudSavesEnabled" else storage if key.startswith("ReaderRequest")
                    else inputs if key.startswith("Reader") else preferences)
        default,choices=SETTINGS[key]
        require(spec["DefaultValue"]==default and type(spec["DefaultValue"])==type(default)
                and spec.get("Values")==choices and '"'+key+'"' in consumer, "default or values for "+key)
        if choices:
            require(spec["Type"]=="PSMultiValueSpecifier" and len(spec["Titles"])==len(choices),
                    "choice count "+key)
        else:
            require(spec["Type"]=="PSToggleSwitchSpecifier","toggle type "+key)
    # Pin the order, labels, help text and allowed groups in the public settings bundle.
    require(hashlib.sha256(raw.replace(b"\r\n",b"\n")).hexdigest()==SETTINGS_SHA256,
            "unreviewed settings resource")
    for relative in (GRAPHICS+"/Contents.json",ICON+"Contents.json"):
        art=json.loads((root/relative).read_bytes())
        require(art["info"]["version"]==1,"asset catalogue")
    icon = once(art["images"],"icon entry")
    require(icon["filename"]=="Icon.png" and icon["idiom"]=="universal" and
            icon["platform"]=="ios" and icon["size"]=="1024x1024","icon metadata")
    with (root/ICON/"Icon.png").open("rb") as stream:
        header=stream.read(33)
    require(header[:16]==b"\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR" and
            struct.unpack(">IIBBBBB",header[16:29])==(1024,1024,8,2,0,0,0) and
            crc32(header[12:29])==int.from_bytes(header[29:33],"big"),"opaque 1024² icon header")
    return {"icon":"public AppIcon fixture, 1024x1024 RGB8","settings":len(SETTINGS),
            "manifestKeys":list(options),"deviceFamilies":["iPhone","iPad"],
            "orientation":"iPhone landscape, iPad window adapter and lock request require device tests"}


def inspect(root):
    graph=project_graph(root)
    require(graph[APP]["headers"]==[HEADER] and not graph[UITEST]["headers"],"missing native bridge")
    swift_code=regular(root,"Sources/VSReference.swift").read_text("utf8")
    require("#if arch(arm64) && "+NATIVE_FLAG in swift_code and swift_code.count("qwen_half_rows(")==1,
            "inactive native projection")
    schemes(root,graph)
    resources=neutral_resources(root)
    swift=[p for p in graph[APP]["sources"] if p.endswith(".swift")]
    metal=once([p for p in graph[APP]["sources"] if p.endswith(".metal")],"Metal source")
    require(metal=="Sources/CanvasGPU.metal" and "Sources/PacGraphic.swift" in swift
            and "Sources/OriginalControls.swift" in swift,"missing decoder or graphics adapter")
    shader=(root/metal).read_text("utf-8-sig")
    pipeline=(root/"Sources/MetalStage.swift").read_text("utf-8-sig")
    functions=re.findall(r"\b(?:vertex|kernel|fragment)\s+\w+\s+(\w+)\s*\(",shader)
    lookups=re.findall(r'makeFunction\(name:\s*"(\w+)"\)',pipeline)
    require(len(functions)==5 and Counter(lookups)==Counter(functions),"unresolved Metal entry point")
    return {"targets":graph,"projectResources":resources,"swift":len(swift),"metal":metal,
            "metalEntries":sorted(functions),"minimumOS":IOS,"swiftLanguage":"5","strictConcurrency":"minimal"}


def compiler_steps(info,sdk,sysroot,devroot,temp,arch):
    require(sdk in SDK_NAMES and arch in ("arm64","x86_64"),"unsupported platform")
    simulator=sdk=="iphonesimulator"
    target = (arch if simulator else "arm64")+"-apple-ios"+IOS+("-simulator" if simulator else "")
    base = ["xcrun","--sdk",sdk]
    # Type-check the whole module in one frontend job. The default driver
    # otherwise reparses all other files once for every primary source.
    swift = base+["swiftc","-typecheck","-whole-module-optimization","-parse-as-library",
                  "-Xfrontend","-warn-long-expression-type-checking=500","-target",target,"-sdk",sysroot,
                  "-module-cache-path",str(temp/"swift-cache"),"-swift-version","5","-strict-concurrency=minimal"]
    module = ["-module-name",APP,"-D",NATIVE_FLAG,"-import-objc-header",HEADER]
    if simulator:
        module += ["-D","DEBUG"]
    paths = [n for n in info["targets"][APP]["sources"] if n.endswith(".swift")]
    yield "Swift "+target,swift+module+paths
    if simulator:
        developer = Path(devroot)/"Developer"
        yield "XCTest "+target,swift+["-D","DEBUG","-module-name",UITEST,
                                     "-F",str(developer/"Library/Frameworks"),
                                     "-I",str(developer/"usr/lib")] + info["targets"][UITEST]["sources"]
    yield "Metal "+sdk,base+["metal","-c",info["metal"],"-o",str(temp/"CanvasGPU.air")]
    yield "Metal library "+sdk,base+["metallib",str(temp/"CanvasGPU.air"),"-o",str(temp/"default.metallib")]
    yield "Assets "+sdk,base+["actool","--output-format","human-readable-text","--errors","--warnings",
                               "--platform",sdk,"--minimum-deployment-target",IOS,"--target-device","iphone",
                               "--target-device","ipad","--app-icon","AppIcon","--output-partial-info-plist",
                               str(temp/"assets.plist"),"--compile",str(temp/"assets"),GRAPHICS]


def settings_command(sdk,temp):
    require(sdk in SDK_NAMES,"invalid SDK")
    simulator=sdk=="iphonesimulator"
    return ["xcodebuild","-project",PROJECT,"-scheme",APP,"-configuration","Debug" if simulator else "Release",
            "-sdk",sdk,"-destination","generic/platform=iOS Simulator" if simulator else "generic/platform=iOS",
            "-disableAutomaticPackageResolution","-skipPackageUpdates","-derivedDataPath",str(temp/"derived"),
            "-showBuildSettings","-json"]


def check_settings(info,sdk,raw):
    rows=json.loads(raw)
    item=once([r["buildSettings"] for r in rows if r.get("target")==APP],"Xcode application target")
    config="Debug" if sdk=="iphonesimulator" else "Release"
    expected={"CONFIGURATION":config,"IPHONEOS_DEPLOYMENT_TARGET":IOS,"SWIFT_VERSION":"5.0",
              "SWIFT_STRICT_CONCURRENCY":"minimal","TARGETED_DEVICE_FAMILY":"1,2",
              "ASSETCATALOG_COMPILER_APPICON_NAME":"AppIcon","PLATFORM_NAME":sdk,
              "INFOPLIST_FILE":"Info.plist","PRODUCT_BUNDLE_IDENTIFIER":info["targets"][APP]["bundleIDs"][config]}
    for key,value in expected.items():
        require(item.get(key)==value,"Xcode effective setting disagrees: "+key)
    header=item.get("SWIFT_OBJC_BRIDGING_HEADER")
    root=item.get("SRCROOT")
    require((header==HEADER or bool(root) and header==str(Path(root)/HEADER)) and
            NATIVE_FLAG in item.get("SWIFT_ACTIVE_COMPILATION_CONDITIONS","").split(),
            "inactive native bridge in Xcode")
    require(("DEBUG" in item.get("SWIFT_ACTIVE_COMPILATION_CONDITIONS","").split())==(config=="Debug"),
            "Xcode compilation conditions differ")


def apple(root,info):
    """No project build, archive, simulator launch, network service or upload."""
    require(sys.platform=="darwin","Apple SDK type checking requires a macOS runner")
    def query(cmd):
        return subprocess.check_output(cmd,cwd=root,text=True).strip()
    print(query(["xcodebuild","-version"]),flush=True)
    for sdk in SDK_NAMES:
        base = ["xcrun","--sdk",sdk]
        version = query(base+["--show-sdk-version"])
        require(int(version.split(".")[0])>=26,"the source uses the iOS 26 orientation APIs")
        sysroot = query(base+["--show-sdk-path"])
        devroot = query(base+["--show-sdk-platform-path"])
        with TemporaryDirectory(prefix="ios-preflight-") as directory:
            temp=Path(directory)
            (temp/"assets").mkdir()
            check_settings(info,sdk,query(settings_command(sdk,temp)))
            for label,cmd in compiler_steps(info,sdk,sysroot,devroot,temp,platform.machine()):
                print("Checking "+label,flush=True)
                subprocess.run(cmd,cwd=root,check=True)
    print("PASS Apple SDK type checking, Metal, icon and Settings checks")


def main():
    cli=argparse.ArgumentParser()
    cli.add_argument("--project-root",type=Path,default=Path.cwd())
    cli.add_argument("--inspect-only",action="store_true")
    args=cli.parse_args()
    root=args.project_root.resolve()
    metadata=inspect(root)
    print("PASS project graph,",metadata["swift"],"Swift units and 5 Metal entry points",flush=True)
    if not args.inspect_only:
        apple(root,metadata)


if __name__=="__main__":
    main()
