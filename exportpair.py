"""Serial neutral two-sample simulator controls. No device build, export, uploads or credentials."""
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
import contextlib,io,time,plistlib,signal,tempfile
BRANCH='ci/engine-exportpair-1323-portrait'
FLOW='.github/workflows/exportpair-1323-portrait.yml'
VERSION='1.3.23'
ENGINE='cf1368f7ff8063330c941f8fc5f01cbf0a2693cb'
NEUTRAL='415f4a19ba63b7876d78db3ac400ca198b364a6e6d148a0b41144aeeec5744c8'
CONFIG='9070237e2ff90edd64c5c380e173c94719093806bf0bfe5b10520d0ae48852b9'
TESTS=('testExport01Indexed', 'testExport02Cropped')
FAMILIES=('iPhone', 'iPad')
ORDINALS=(1, 2)
FLOW_TITLE='Portrait and native PNG readback ARM 1.3.23'
GLOBAL_BUDGET=4110
PNG='b2ff108862bed3673476d6bd401276bfbd21bd9750e14e34ed6e82320387a09c'
PIXELS=['03721d83a51847688239a438a39269f318f1657b7d71f05050133fe6cad1ccce', 'bee67f10884f9e89f319e030e2eb0b58799023bcf90f7c8b4ddbd638eb69dc5c']
LIMIT=50331648
INPUTS='3709dacc7afd8898e5868e0616d9e4ac2ea90b69ab5a0ad4c17e403844f40762'
READER='#if targetEnvironment(simulator)\nimport UIKit\nimport Foundation\nimport ImageIO\nimport CoreGraphics\nimport CryptoKit\nimport Photos\nimport UniformTypeIdentifiers\n\nenum IndexedAlphaPNG {\n    private static let crcTable:[UInt32] = (0..<256).map { index in\n        var n=UInt32(index)\n        for _ in 0..<8 { n = (n >> 1) ^ (n & 1 == 0 ? 0 : 0xedb88320) }\n        return n\n    }\n\n    private static func crc(_ data:Data,_ range:Range<Int>) -> UInt32 {\n        data.withUnsafeBytes { (bytes:UnsafeRawBufferPointer) in\n            var n=UInt32.max\n            for i in range { n = (n >> 8) ^ crcTable[Int(UInt8(truncatingIfNeeded:n) ^ bytes[i])] }\n            return ~n\n        }\n    }\n\n    private static func word(_ data:Data,_ p:Int) -> UInt32 {\n        UInt32(data[p])<<24 | UInt32(data[p+1])<<16 | UInt32(data[p+2])<<8 | UInt32(data[p+3])\n    }\n\n    static func isIndexed(_ data:Data) -> Bool {\n        data.startIndex == 0 && data.count>=33 && data[25]==3 &&\n        data.starts(with:[137,80,78,71,13,10,26,10,0,0,0,13,73,72,68,82])\n    }\n\n    struct Plane {\n        let width:Int, height:Int, depth:Int\n        let palette:[UInt32]\n        let gray:Data\n\n        /// ImageIO can unpack a 1/2/4-bit source to an 8-bit gray plane.\n        /// Accept only exact multiples, never quantize a transformed sample.\n        func expand(_ pixels:Data, bits:Int, row:Int) -> Data? {\n            guard bits==depth || bits==8, row>0, row>=((width*bits+7)/8),\n                  row<=pixels.count/height else { return nil }\n            let mask=(1<<bits)-1, multiplier=mask/((1<<depth)-1)\n            var result=Data(count:width*height*4)\n            let ok=result.withUnsafeMutableBytes { (dst:UnsafeMutableRawBufferPointer) in\n                pixels.withUnsafeBytes { (src:UnsafeRawBufferPointer) in\n                    for y in 0..<height {\n                        guard !Task.isCancelled else { return false }\n                        for x in 0..<width {\n                            let bit=x*bits\n                            let sample=Int(src[y*row+bit/8] >> (8-bits-(bit&7))) & mask\n                            let index=sample/multiplier\n                            guard index<palette.count, index*multiplier==sample else { return false }\n                            dst.storeBytes(of:palette[index],toByteOffset:(y*width+x)*4,as:UInt32.self)\n                        }\n                    }\n                    return true\n                }\n            }\n            return ok ? result:nil\n        }\n    }\n\n    enum Source { case standard, indexed(Plane) }\n    static func inspect(_ data:Data,width:Int,height:Int,limit:Int) -> Source? {\n        guard isIndexed(data) else { return .standard }\n        let depth=Int(data[24])\n        guard (1...16_384).contains(width),(1...16_384).contains(height),\n              width*height<=67_108_864, Int(word(data,16))==width, Int(word(data,20))==height,\n              [1,2,4,8].contains(depth), data[26]==0, data[27]==0, data[28]<=1,\n              crc(data,12..<29)==word(data,29) else { return nil }\n        var p=33, colors=0..<0, alpha=0..<0, gray=Data()\n        var started=false, ended=false\n        while data.count-p>=12 {\n            guard !Task.isCancelled else { return nil }\n            let length=Int(word(data,p)), name=word(data,p+4)\n            guard length<=data.count-p-12 else { return nil }\n            let start=p+8, end=start+length\n            guard crc(data,p+4..<end)==word(data,end) else { return nil }\n            let chunk=p..<(end+4)\n            p=end+4\n            switch name {\n            case 0x504c5445: // PLTE\n                guard !started, colors.isEmpty, length>0,length%3==0,length/3<=1<<depth else { return nil }\n                colors=start..<end\n            case 0x74524e53: // tRNS\n                guard !started,alpha.isEmpty,length>0,length<=colors.count/3 else { return nil }\n                alpha=start..<end\n            case 0x49444154: // IDAT\n                guard !ended,!colors.isEmpty else { return nil }\n                if !started {\n                    guard alpha.contains(where:{ data[$0]>0 && data[$0]<255 }) else { return .standard }\n                    // Original + gray compressed buffers, gray decode and\n                    // provider, straight RGBA and its immutable bridge.\n                    let pitch=((width*4+255)/256)*256\n                    guard data.count<=(limit-3*pitch*height)/2 else { return nil }\n                    gray.reserveCapacity(data.count)\n                    gray.append(data.prefix(33))\n                    gray[25]=0\n                    var value=crc(gray,12..<29).bigEndian\n                    withUnsafeBytes(of:&value) { gray.replaceSubrange(29..<33,with:$0) }\n                    started=true\n                }\n                gray.append(data[chunk])\n            case 0x49454e44: // IEND\n                guard length==0,started,p==data.count else { return nil }\n                gray.append(data[chunk])\n                var palette=[UInt32]()\n                for i in 0..<(colors.count/3) {\n                    let offset=colors.lowerBound+3*i\n                    let a=i<alpha.count ? data[alpha.lowerBound+i]:255\n                    let rgb=word(data,offset) & 0xffffff00\n                    palette.append((rgb | UInt32(a)).bigEndian)\n                }\n                return .indexed(Plane(width:width,height:height,depth:depth,palette:palette,gray:gray))\n            default:\n                guard name & 0x20000000 != 0 else { return nil } // unknown critical chunk\n                if started { ended=true }\n            }\n        }\n        return nil\n    }\n\n    static func corrected(_ image:CGImage,data:Data,limit:Int) -> CGImage? {\n        guard let source=inspect(data,width:image.width,height:image.height,limit:limit) else { return nil }\n        guard case let .indexed(plane)=source else { return image }\n        guard !Task.isCancelled,let original=image.colorSpace,\n              let space=(original.model == .indexed ? original.baseColorSpace:original),space.model == .rgb,\n              let stream=CGImageSourceCreateWithData(plane.gray as CFData,nil),\n              let gray=CGImageSourceCreateImageAtIndex(stream,0,[kCGImageSourceShouldCacheImmediately:true] as CFDictionary),\n              CGImageSourceGetStatusAtIndex(stream,0) == .statusComplete,\n              gray.width==plane.width,gray.height==plane.height,gray.colorSpace?.model == .monochrome,\n              gray.bitsPerComponent==gray.bitsPerPixel,let raw=gray.dataProvider?.data,\n              let pixels=plane.expand(raw as Data,bits:gray.bitsPerPixel,row:gray.bytesPerRow),\n              let provider=CGDataProvider(data:pixels as CFData),!Task.isCancelled else { return nil }\n        let flags=CGBitmapInfo.byteOrder32Big.union(CGBitmapInfo(rawValue:CGImageAlphaInfo.last.rawValue))\n        return CGImage(width:plane.width,height:plane.height,bitsPerComponent:8,bitsPerPixel:32,\n                       bytesPerRow:plane.width*4,space:space,bitmapInfo:flags,provider:provider,\n                       decode:nil,shouldInterpolate:image.shouldInterpolate,intent:image.renderingIntent)\n    }\n}\n\nstruct X13Witness:Codable,Sendable {\n    let kind:Int\n    let ticket:String\n    let asset:String\n    let filename:String\n    let png:String\n    let pixels:String\n}\nenum X13 {\n    struct Failure:Error {let code:Int}\n    static func must(_ condition:Bool,_ code:Int)throws {if !condition {throw Failure(code:code)}}\n    static func hash(_ bytes:Data)->String {\n        SHA256.hash(data:bytes).map{String(format:"%02x",$0)}.joined()\n    }\n    static let source=Data([137,80,78,71,13,10,26,10,0,0,0,13,73,72,68,82,0,0,0,37,0,0,0,23,4,3,0,0,0,126,2,155,150,0,0,0,1,115,82,71,66,0,174,206,28,233,0,0,0,24,80,76,84,69,255,0,255,255,0,0,255,0,0,0,255,0,0,0,255,255,255,0,255,0,0,0,255,255,11,149,9,131,0,0,0,8,116,82,78,83,0,64,128,255,192,255,255,0,124,201,211,21,0,0,1,215,73,68,65,84,120,1,1,204,1,51,254,0,5,39,64,114,20,5,99,64,54,20,5,39,64,114,20,5,99,64,48,0,48,83,101,6,99,65,38,3,97,48,83,4,54,80,86,52,19,96,48,0,98,20,33,113,39,3,97,54,99,22,48,114,23,18,65,38,3,96,64,0,7,32,70,53,98,71,20,22,49,101,6,80,86,5,113,70,19,23,64,0,80,86,5,112,53,2,32,99,23,80,100,2,113,37,114,71,99,23,64,0,86,2,112,36,113,65,117,49,117,6,113,36,98,70,3,32,83,22,80,0,5,112,36,96,66,6,67,20,32,87,19,71,19,87,99,23,82,6,80,0,112,36,96,83,23,82,6,66,53,113,52,96,36,23,83,22,66,6,112,0,53,113,66,7,82,6,66,2,70,3,86,2,49,117,67,23,83,37,112,0,2,49,6,66,6,69,2,87,18,53,112,83,16,101,32,100,96,37,112,0,32,101,51,22,66,2,87,97,52,103,101,49,7,66,49,71,16,36,96,0,83,33,100,82,50,71,17,36,87,117,67,17,116,35,53,70,18,52,96,0,7,69,48,37,118,18,52,87,118,67,32,103,66,3,36,119,18,52,16,0,32,22,71,97,51,69,103,117,67,32,22,69,16,50,86,112,18,67,16,0,116,97,3,36,86,112,101,67,32,22,116,97,3,36,86,112,101,67,32,0,50,84,119,0,18,67,33,17,103,69,17,3,36,86,103,118,84,50,48,0,97,2,35,68,33,0,119,116,82,16,51,36,85,103,7,101,85,34,48,0,85,102,119,119,101,85,82,35,51,34,84,86,103,7,118,84,85,34,0,0,18,35,67,51,35,0,17,37,84,70,102,119,119,102,100,69,82,17,0,0,103,0,119,118,119,116,119,118,103,0,0,102,101,84,69,85,17,17,0,0,67,51,50,34,51,0,0,2,34,34,85,68,69,85,82,17,17,16,16,0,119,118,102,102,85,85,84,68,68,51,51,50,34,34,17,17,16,0,0,0,35,51,51,1,17,16,0,119,0,0,0,0,0,51,0,1,17,16,112,10,147,98,32,1,224,156,225,0,0,0,0,73,69,78,68,174,66,96,130])\n    static let pixels=["03721d83a51847688239a438a39269f318f1657b7d71f05050133fe6cad1ccce","bee67f10884f9e89f319e030e2eb0b58799023bcf90f7c8b4ddbd638eb69dc5c"]\n    static func shape(_ n:Int)->(Int,Int){n==1 ? (37,23):(23,13)}\n    static func ticket(_ bundle:String)throws->(URL,String) {\n        let env=ProcessInfo.processInfo.environment\n        guard let d=env["SIMULATOR_UDID"],UUID(uuidString:d) != nil,\n              let tag=env["SIMULATOR_DEVICE_NAME"],let token=UUID(uuidString:String(tag.dropFirst(11))),\n              tag=="PhotoProbe-"+token.uuidString.lowercased(), Bundle.main.bundleIdentifier==bundle,\n              let root=FileManager.default.urls(for:.libraryDirectory,in:.userDomainMask).first\n        else{throw Failure(code:1)}\n        let ticket=try String(contentsOf:root.appendingPathComponent("X13.ticket"),encoding:.utf8)\n        let prefix=tag+"|"+d.uppercased()+"|"\n        try must(ticket.hasPrefix(prefix) && UUID(uuidString:String(ticket.dropFirst(prefix.count))) != nil,2)\n        return(root,ticket)\n    }\n    // IHDR and full PNG bytes are checked separately. RGB under zero alpha is\n    // intentionally preserved only for the source, never reconstructed from a premultiplied surface.\n    // The independent runner measures this raster separately from the original PNG.\n    static func verify(_ data:Data,_ kind:Int)throws->Data {\n        try must(kind==1 || kind==2,10)\n        let(w,h)=shape(kind)\n        try must(data.count>32 && data.count<131072 && data.starts(with:[137,80,78,71,13,10,26,10,0,0,0,13,73,72,68,82]),11)\n        try must(data[24]==(kind==1 ? 4:8) && data[25]==(kind==1 ? 3:6),12)\n        if kind==1 {try must(data==source,13)}\n        guard let src=CGImageSourceCreateWithData(data as CFData,nil),\n              CGImageSourceGetCount(src)==1,\n              let image=CGImageSourceCreateImageAtIndex(src,0,[kCGImageSourceShouldCacheImmediately:true] as CFDictionary),\n              CGImageSourceGetStatusAtIndex(src,0) == .statusComplete,\n              let prop=CGImageSourceCopyPropertiesAtIndex(src,0,nil) as? [CFString:Any],\n              (prop[kCGImagePropertyOrientation] as? Int ?? 1)==1,\n              image.width==w,image.height==h else {throw Failure(code:14)}\n        guard let profile=image.colorSpace,let rgb=CGColorSpace(name:CGColorSpace.sRGB),\n              let space=(profile.model == .indexed ? profile.baseColorSpace:profile),\n              space.model == .rgb,CFEqual(space,rgb) || space.name.map({CFEqual($0,CGColorSpace.sRGB)})==true\n        else{throw Failure(code:15)}\n        let direct=try draw(image,rgb,w,h)\n        guard kind==1 else {return direct}\n        guard let restored=IndexedAlphaPNG.corrected(image,data:data,limit:4*1024*1024),\n              restored.width==w,restored.height==h else {throw Failure(code:17)}\n        var result=try draw(restored,rgb,w,h)\n        result.append(direct)\n        return result\n    }\n    private static func draw(_ image:CGImage,_ rgb:CGColorSpace,_ w:Int,_ h:Int)throws->Data {\n        // Keep the destination alive and read only the completed, visible rows.\n        let row = (w*4 + 63) & ~63\n        let bytes = UnsafeMutableRawPointer.allocate(byteCount: row*h, alignment: 64)\n        defer { bytes.deallocate() }\n        bytes.initializeMemory(as: UInt8.self, repeating: 0, count: row*h)\n        let flags = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue\n        guard let c=CGContext(data:bytes,width:w,height:h,bitsPerComponent:8,bytesPerRow:row,space:rgb,bitmapInfo:flags),\n              c.bytesPerRow==row else {throw Failure(code:16)}\n        let rect = CGRect(x:0,y:0,width:w,height:h)\n        c.clear(rect)\n        c.setBlendMode(.normal)\n        c.interpolationQuality = .none\n        c.draw(image,in:rect)\n        c.flush()\n        var actual=Data(capacity:w*h*4)\n        try withExtendedLifetime(c) {\n            guard let address=c.data,address==bytes else {throw Failure(code:16)}\n            for y in 0..<h {\n                actual.append(address.advanced(by:y*row).assumingMemoryBound(to:UInt8.self),count:w*4)\n            }\n        }\n        return actual\n    }\n}\n\nprivate final class Payload:@unchecked Sendable {\n    private let mutex=NSLock()\n    private var data=Data()\n    private var valid=true\n    func append(_ chunk:Data) {\n        mutex.lock();defer{mutex.unlock()}\n        guard valid,data.count+chunk.count<131072 else{valid=false;return}\n        data.append(chunk)\n    }\n    func finish()->Data? {\n        mutex.lock();defer{mutex.unlock()}\n        return valid && !data.isEmpty ? data:nil\n    }\n}\n@main @MainActor final class OnlyNewItems:UIResponder,UIApplicationDelegate {\n    var window:UIWindow?\n    func application(_ app:UIApplication,didFinishLaunchingWithOptions opts:[UIApplication.LaunchOptionsKey:Any]?=nil)->Bool{\n        let w=UIWindow(frame:UIScreen.main.bounds);w.rootViewController=UIViewController()\n        w.makeKeyAndVisible();window=w\n        Task { @MainActor in try? await self.verify() }\n        return true\n    }\n    private struct Reply:Codable {\n        let binding:String\n        let codes:[Int]\n        let drawings:[String]\n    }\n    // A single fresh simulator, a single observer, and the same scoped ticket\n    // for the permission-only launch and the later asset checks. Do not prompt.\n    private func observedAccess() -> Int {\n        guard UIApplication.shared.applicationState == .active else {return 38}\n        switch PHPhotoLibrary.authorizationStatus(for:.readWrite) {\n        case .authorized: return 0\n        case .notDetermined: return 30\n        case .restricted: return 35\n        case .denied: return 36\n        case .limited: return 37\n        @unknown default: return 43\n        }\n    }\n    private func access(afterGrant:Bool) async -> Int {\n        let until=ProcessInfo.processInfo.systemUptime+5\n        while true {\n            let status=observedAccess()\n            let pending=status==38 || (afterGrant && status==30)\n            if !pending || ProcessInfo.processInfo.systemUptime>=until {return status}\n            do { try await Task.sleep(nanoseconds:100_000_000) }\n            catch { return 39 }\n        }\n    }\n    private func probe(_ root:URL,_ ticket:String) async throws {\n        // No identifiers or asset requests are available in this pass.\n        try X13.must(!FileManager.default.fileExists(atPath:root.appendingPathComponent("pair.json").path),41)\n        let status=await access(afterGrant:false)\n        let mark=X13.hash(Data(ticket.utf8))+"|"+String(status)\n        try Data(mark.utf8).write(to:root.appendingPathComponent("X23.ready"),options:.atomic)\n    }\n\n    private func original(_ row:X13Witness)async throws->Data {\n        let assets=PHAsset.fetchAssets(withLocalIdentifiers:[row.asset],options:nil)\n        let(w,h)=X13.shape(row.kind)\n        guard assets.count==1,let asset=assets.firstObject,asset.mediaType == .image,\n              asset.localIdentifier==row.asset,asset.pixelWidth==w,asset.pixelHeight==h\n        else{throw X13.Failure(code:31)}\n        let items=PHAssetResource.assetResources(for:asset).filter{$0.type == .photo}\n        guard items.count==1,let r=items.first,r.uniformTypeIdentifier==UTType.png.identifier,\n              r.originalFilename==row.filename else {throw X13.Failure(code:32)}\n        let opts=PHAssetResourceRequestOptions()\n        opts.isNetworkAccessAllowed=false\n        let body=Payload()\n        return try await withCheckedThrowingContinuation { (c:CheckedContinuation<Data,Error>) in\n            PHAssetResourceManager.default().requestData(for:r,options:opts,dataReceivedHandler:{body.append($0)},\n                completionHandler:{ err in\n                    guard err==nil,let bytes=body.finish() else{c.resume(throwing:X13.Failure(code:33));return}\n                    c.resume(returning:bytes)\n                })\n        }\n    }\n    private func verify()async throws{\n        let(root,ticket)=try X13.ticket("local.fairies.exportreadback")\n        if ProcessInfo.processInfo.arguments.contains("-X23Probe") {\n            try await probe(root,ticket)\n            return\n        }\n        let data=try Data(contentsOf:root.appendingPathComponent("pair.json"))\n        try X13.must(data.count<4096,40)\n        let rows=try JSONDecoder().decode([X13Witness].self,from:data)\n        try X13.must((1...2).contains(rows.count) && Set(rows.map(\\.kind)).count==rows.count &&\n                     Set(rows.map(\\.asset)).count==rows.count && rows.allSatisfy{row in\n                         (1...2).contains(row.kind) && row.ticket==ticket && !row.asset.isEmpty &&\n                         row.filename.hasPrefix("Scene-") && row.filename.hasSuffix(".png") &&\n                         row.pixels.utf8.count==64 && row.png.utf8.count==64\n                     },41)\n        let granted=await access(afterGrant:true)\n        var statuses=[-1,-1]\n        var drawings=["",""]\n        for row in rows {\n            do {\n                let status=granted==0 ? observedAccess():granted\n                try X13.must(status==0,status)\n                let raw=try await original(row)\n                try raw.write(to:root.appendingPathComponent("R19-\\(row.kind).png"),options:.withoutOverwriting)\n                try X13.must(X13.hash(raw)==row.png,34)\n                let raster=try X13.verify(raw,row.kind)\n                try raster.write(to:root.appendingPathComponent("R19-\\(row.kind).cg"),options:.withoutOverwriting)\n                drawings[row.kind-1]=X13.hash(raster)\n                statuses[row.kind-1]=0\n            } catch let e as X13.Failure {statuses[row.kind-1]=e.code}\n              catch {statuses[row.kind-1]=39}\n        }\n        let ack=Reply(binding:X13.hash(data),codes:statuses,drawings:drawings)\n        try JSONEncoder().encode(ack).write(to:root.appendingPathComponent("verified.json"),options:.atomic)\n    }\n}\n#endif\n'
ACTIONS='79a273ad9be07a250bd80c82e31c6e702748c7ee5fd29e6e1db070ec23b5c7ac'
MODELS={"iPhone": ("iPhone 17 Pro",),
        "iPad": ("iPad Pro 11-inch (M5)","iPad Pro 11-inch (M4)",
                 "iPad Pro 13-inch (M5)","iPad Pro 13-inch (M4)")}
TARGET="FairiesUITests"
UI_FILE="Tests/FairiesUITests.swift"


def need(value,message):
    if not value:
        raise ValueError(message)


def digest(data):
    return hashlib.sha256(data).hexdigest()


METHODS=TESTS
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


def _test_plan(scratch):
    folder=scratch/"DerivedData"/"Build"/"Products"
    plans=list(folder.glob("*.xctestrun"))
    need(len(plans)==1,"missing or ambiguous test plan")
    plan=plans[0]
    need(plan.resolve()==scratch.resolve()/"DerivedData"/"Build"/"Products"/plan.name and plan.is_file() and not plan.is_symlink() and 0<plan.stat().st_size<4_194_304,
         "test plan outside scratch")
    payload=plan.read_bytes()
    obj=plistlib.loads(payload)
    # Non-plan schemes produce v1 with one top-level target. A v2 plan
    # must contain a single enabled configuration and the very same target.
    need(type(obj) is dict, "invalid plan")
    metadata=obj.get("__xctestrun_metadata__",{})
    need(type(metadata) is dict, "invalid test metadata")
    version=metadata.get("FormatVersion")
    need(type(version) in (int,str) and str(version) in ("1","2"), "unexpected plan schema")
    if str(version)=="1":
        keys=set(obj)-{"__xctestrun_metadata__","CodeCoverageBuildableInfos","ContainerInfo"}
        need(keys=={TARGET}, "unexpected flat targets")
        target=obj[TARGET]
        need(type(target) is dict and target.get("BlueprintName",TARGET)==TARGET, "unexpected flat bundle")
    else:
        config,=obj["TestConfigurations"]
        target,=config["TestTargets"]
        need(TARGET not in obj and config.get("IsEnabled",True) is True
             and target.get("BlueprintName")==TARGET,"unexpected configured target")
    need(target.get("IsUITestBundle") is True and target.get("IsEnabled",True) is True
         and not target.get("OnlyTestIdentifiers") and not target.get("SkipTestIdentifiers"),
         "unexpected test selection")
    return plan,digest(payload)

def pack(o):return json.dumps(o,sort_keys=True,separators=(',',':'),allow_nan=False).encode()


def inventory(repo):
    raw={}
    for item in repo.iterdir():
        if item.name=='.git':continue
        for path in (item,*item.rglob('*')):
            need(not path.is_symlink() and path.resolve()==path,'linked checkout')
            if path.is_dir():continue
            k=path.relative_to(repo).as_posix()
            need(path.is_file() and re.fullmatch('[a-zA-Z0-9_./-]+',k)
                 and 0<path.stat().st_size<2_000_000 and len(raw)<118,'unexpected checkout')
            raw[k]=path.read_bytes()
    need(len(raw)==118,'wrong checkout size')
    runner=raw.pop('exportpair.py');cfg=raw.pop(FLOW)
    token=digest(runner).encode()
    need(cfg.count(token)==1 and digest(cfg.replace(token,b'@@DRIVER@@'))==CONFIG,'configuration changed')
    need(digest(pack({k:digest(v) for k,v in raw.items()}))==INPUTS,'engine inputs')
    meta=json.loads(raw.pop('exportpair.json'))
    proj={k[8:]:v for k,v in raw.items() if k.startswith('neutral/')}
    need(meta['branch']==BRANCH and meta['files']=={k:digest(v) for k,v in proj.items()} and len(proj)==115 and
         meta['engine']==ENGINE and meta['neutral']==NEUTRAL and meta['version']==VERSION and
         meta['build']=='28' and meta['methods']==list(METHODS) and meta['ordinals']==list(ORDINALS) and
         meta['source']==PNG and meta['families']==list(FAMILIES) and meta['pixels']==PIXELS and
         len(meta['product'])==114 and meta['observer']==digest(READER.encode()) and digest(pack(meta))==ACTIONS,'identity')
    return proj,digest(cfg),digest(runner)
def integer(n,lo=0,hi=10**9):return type(n) is int and lo<=n<=hi
def check(v):need(v,'product identity')
def phase(doc,n):
    mark=[n,int((time.monotonic()-start)*1000)]
    doc['timeline'].append(mark)
    print('XSTEP',*mark,flush=True)
    report(doc)

def budget(seconds,reserve=0):
    left=min(seconds,end-time.monotonic()-reserve)
    if left<1:raise subprocess.TimeoutExpired('budget',1)
    return left

def read(*args,timeout=90):
    return subprocess.run(args,cwd=scratch,timeout=budget(timeout),stdin=subprocess.DEVNULL,stdout=subprocess.PIPE,
                          stderr=subprocess.PIPE,check=True,text=True,errors='replace').stdout.strip()
def sim(*args,timeout=120):return read('xcrun','simctl',*args,timeout=timeout)
def component(*args,timeout):
    try:return 0,read(*args,timeout=timeout)
    except subprocess.CalledProcessError as e:return e.returncode,e.stdout

def execute_test(args,project,limit):
    # The process group belongs to this selector only. A timeout cannot advance a dangling test.
    with subprocess.Popen(args,cwd=project,stdin=subprocess.DEVNULL,stdout=subprocess.PIPE,
                          stderr=subprocess.STDOUT,start_new_session=True) as proc:
        try:out,_=proc.communicate(timeout=limit)
        except subprocess.TimeoutExpired as exc:
            try:os.killpg(proc.pid,signal.SIGKILL)
            except ProcessLookupError:pass
            output,_=proc.communicate(timeout=5)
            raise subprocess.TimeoutExpired('selector',limit,output=output or exc.output)
        return proc.returncode,out


def guard(e):
    branch='refs/heads/'+BRANCH
    need(e['GITHUB_EVENT_NAME']=='push' and e['GITHUB_REF']==branch and
         e['GITHUB_REF_TYPE']=='branch' and e['GITHUB_ACTIONS']=='true' and e['GITHUB_RUN_ATTEMPT']=='1' and
         e['GITHUB_JOB']=='exportpair' and e['RUNNER_ARCH']=='ARM64' and e['RUNNER_OS']=='macOS' and
         e['GITHUB_WORKFLOW']==FLOW_TITLE and e['GITHUB_WORKFLOW_REF']==e['GITHUB_REPOSITORY']+'/'+FLOW+'@'+branch and
         e['GITHUB_WORKFLOW_SHA']==e['GITHUB_SHA'] and re.fullmatch('[0-9a-f]{40}',e['GITHUB_SHA']) and
         re.fullmatch('[1-9][0-9]{4,19}',e['GITHUB_RUN_ID']) and e['EXPORTPAIR_EVENT_CREATED']=='true' and
         e['EXPORTPAIR_GROUP']=='both' and Path(e['GITHUB_WORKSPACE']).resolve(strict=True)==ROOT,'scope')
    event=json.loads(Path(e['GITHUB_EVENT_PATH']).read_bytes())
    need(event['created'] is True and event['before']=='0'*40 and event['after']==e['GITHUB_SHA'] and
         event['ref']==branch and event['deleted'] is False and event['forced'] is False and
         event['repository']['full_name']==e['GITHUB_REPOSITORY'],'not a first creation')
    return e['EXPORTPAIR_GROUP']

def report(doc,final=False):
    data=pack(dict(receipt=doc,digest=digest(pack(doc))))+b'\n'
    need(len(data)<65536,'oversize')
    tmp=OUTPUT.with_name(OUTPUT.name+'.'+str(os.getpid()))
    with tmp.open('xb') as f:f.write(data)
    tmp.replace(OUTPUT)
    if final:print('ARMRECEIPT '+data.decode('ascii').strip(),flush=True)

def native_result(batch,summary,details,device,runtime):
    expected=batch['ordinals']
    counts=[summary[k] for k in ('passedTests','failedTests','skippedTests','totalTestCount')]
    p,f,s,n=counts
    need(all(integer(x,0,len(expected))for x in counts) and s==0 and p+f==n==len(expected) and
         batch['code']==(65 if f else 0) and summary['result']==('Failed' if f else 'Passed'),'batch summary')
    entry,=summary['devicesAndConfigurations']
    machine=entry['device']
    need(matches_device(machine,device,runtime),'foreign simulator')
    for target in (entry,summary):
        need(pack([target[k] for k in ('passedTests','failedTests','skippedTests','expectedFailures')])==pack([p,f,0,0]),'counts')
    if 'devices' in details:
        actual,=details['devices']
        need(matches_device(actual,device,runtime) and actual['osVersion']==machine['osVersion'],'second simulator')
    cases=[]
    for record in (summary,entry,details):
        need(not any(record.get(k)for k in ('errors','crashes','testErrors')),'other failure')
        if not f:need(not record.get('testFailures') and not record.get('failures'),'unexpected failure')
    def visit(node):
        if node.get('nodeType')=='Test Case':
            name=node['name'].rsplit('/',1)[-1].removesuffix('()')
            need(node['result'] in ('Passed','Failed'),'unexpected status')
            cases.append([ORDINALS[METHODS.index(name)],1 if node['result']=='Passed' else 2])
        if not f:need(node.get('nodeType')!='Failure Message' and node.get('result')!='Failed','failure')
        need(node.get('result') not in ('Skipped','Expected Failure'),'skip')
        for child in node.get('children',[]):visit(child)
    for node in details['testNodes']:visit(node)
    need(sorted(i for i,_ in cases)==sorted(expected) and sum(s==2 for _,s in cases)==f,'selector set')
    return counts,cases

def developer():
    choices=[]
    for p in Path('/Applications').iterdir():
        match=re.fullmatch(r'Xcode[_-](26(?:\.\d+){0,2})\.app',p.name)
        if not match or not (p/'Contents/Developer').is_dir():continue
        choices.append((tuple(map(int,match[1].split('.'))),p.name,str(p/'Contents/Developer')))
    need(choices,'stable Xcode 26 missing')
    return max(choices)[2]

def product(shared):
    """Only this job's controlled simulator products may be reused."""
    check(shared.is_dir() and shared.resolve()==shared)
    p=shared/'Build/Products'
    artifacts=sorted(p.glob('*.xctestrun'))
    check(len(artifacts)>0)
    folder=p/'Debug-iphonesimulator'
    app=folder/'Fairies.app'
    plugin=folder/'FairiesUITests-Runner.app'/'PlugIns'/'FairiesUITests.xctest'
    artifacts.extend([app/'Info.plist',app/'Fairies',plugin/'Info.plist',plugin/'FairiesUITests'])
    import plistlib
    digests={}
    for f in artifacts:
        check(f.is_file() and f.resolve()==f and f.is_relative_to(shared) and f.stat().st_size>0)
        h=hashlib.sha256()
        with f.open('rb') as stream:
            for chunk in iter(lambda:stream.read(1024*1024),b''):h.update(chunk)
        digests[f.relative_to(shared).as_posix()]=h.hexdigest()
    plist=plistlib.loads((app/'Info.plist').read_bytes())
    check(plist.get('CFBundleSupportedPlatforms')==['iPhoneSimulator'] and
         plist.get('CFBundleIdentifier')=='local.fairies.reader')
    return digest(pack(digests))





FINGER=r'[a-f0-9]{64}'
APP_ID='local.fairies.reader'
OBSERVER='local.fairies.exportreadback'
def identity(mode,commit,run,cfg,driver):
    return dict(schema=2,branch=BRANCH,version=VERSION,number=28,engine=ENGINE,neutral=NEUTRAL,
                inputs=INPUTS,origin='github',workflow=FLOW,mode=mode,selected=list(ORDINALS),
                commit=commit,run=run,attempt=1,config=cfg,driver=driver,admitted=0,actions=ACTIONS)
def blank(family):
    return dict(family=family,ordinals=list(ORDINALS),model='',runtime='',clean=False,reason=0,
                code=-1,counts=[],events=[],cases=[],markers=[],elapsed=0,log='',
                proof=[],product='',invalid=False,setup=0,readstep=0,reader='',probe=-1,samples=[])
def observer_product():
    dst=scratch/'Verify.app'
    obj={}
    for name in ('Info.plist','Verify'):
        path=dst/name
        need(path.is_file() and path.resolve()==path and path.stat().st_nlink==1 and 0<path.stat().st_size<100_000_000,'observer')
        obj[name]=digest(path.read_bytes())
    return digest(pack(obj))
def build_observer():
    # Only an independent test helper gets a temporary simulator grant. No user key or provisioning.
    dst=scratch/'Verify.app';dst.mkdir()
    src=scratch/'Verify.swift';src.write_bytes(READER.encode())
    pid=dict(CFBundleIdentifier=OBSERVER,CFBundleDisplayName='Verify',CFBundleName='Verify',CFBundleExecutable='Verify',
        CFBundlePackageType='APPL',CFBundleVersion='1',CFBundleShortVersionString='1.0',CFBundleInfoDictionaryVersion='6.0',
        CFBundleSupportedPlatforms=['iPhoneSimulator'],LSRequiresIPhoneOS=True,MinimumOSVersion='17.0',
        UIDeviceFamily=[1,2],UILaunchScreen={},NSPhotoLibraryUsageDescription='Check two identified synthetic simulator resources only.')
    (dst/'Info.plist').write_bytes(plistlib.dumps(pid))
    sdk=read('xcrun','--sdk','iphonesimulator','--show-sdk-path')
    read('xcrun','--sdk','iphonesimulator','swiftc','-sdk',sdk,'-target','arm64-apple-ios17.0-simulator',
         '-swift-version','5','-parse-as-library',str(src),'-o',str(dst/'Verify'),timeout=320)
    read('/usr/bin/codesign','--force','--sign','-','--timestamp=none',str(dst))
    read('/usr/bin/codesign','--verify',str(dst))
    return observer_product()
def root(device,bundle):
    need(bundle in (APP_ID,OBSERVER),'bundle')
    home=Path(sim('get_app_container',device,bundle,'data'))
    need(home.is_absolute() and home.resolve(strict=True)==home and home.is_dir() and device in home.parts and
         home.parent.name=='Application' and home.parent.parent.name=='Data','container')
    library=home/'Library'
    need(library.resolve(strict=True)==library and library.is_dir(),'container')
    return library
def fixed_file(path,limit):
    # Data in this directory may be arriving from an independent process.
    # Descriptor identity prevents checking one file and consuming another.
    import stat
    def identity(st):
        need(stat.S_ISREG(st.st_mode) and st.st_nlink==1 and st.st_ino>0 and
             0<st.st_size<=limit,'local file')
        return st.st_dev,st.st_ino,st.st_size,st.st_mtime_ns
    need(path.resolve(strict=True)==path,'local path')
    expected=identity(path.lstat())
    fd=os.open(path,os.O_RDONLY|os.O_NOFOLLOW)
    with os.fdopen(fd,'rb') as handle:
        need(identity(os.fstat(fd))==expected,'file changed before read')
        data=handle.read(limit+1)
        need(len(data)==expected[2] and identity(os.fstat(fd))==identity(path.lstat())==expected
             and path.resolve(strict=True)==path,'file changed during read')
    return data

def small(f):
    return fixed_file(f,4096)

def wait_reply(ack,mark):
    # The reader atomically commits this file. Never relaunch or resubmit the
    # save. A missing reply is a timeout, not a malformed JSON or pixel fail.
    until=time.monotonic()+budget(120,90)
    mark(51)
    while not os.path.lexists(ack):
        left=until-time.monotonic()
        if left<=0:raise subprocess.TimeoutExpired('reader acknowledgement',120)
        time.sleep(min(.25,left))
    mark(52)
    raw=small(ack)
    mark(53)
    return json.loads(raw,object_pairs_hook=unique)

def fresh(f,b):
    need(f.resolve()==f and not f.is_symlink() and not f.exists(),'stale')
    with f.open('xb')as handle:handle.write(b)
    need(small(f)==b,'different marker')
def unique(items):
    need(len(items)==len(dict(items)),'repeated key')
    return dict(items)
def isolate(row,device,tag,kind,runtime):
    app=scratch/'DerivedData/Build/Products/Debug-iphonesimulator/Fairies.app'
    need(app.is_dir() and app.resolve()==app and (app/'Info.plist').resolve().parent==app,'simulator product')
    info=plistlib.loads((app/'Info.plist').read_bytes())
    need(info['CFBundleIdentifier']==APP_ID and info['CFBundleSupportedPlatforms']==['iPhoneSimulator']
         and info.get('NSPhotoLibraryAddUsageDescription') and 'NSPhotoLibraryUsageDescription' not in info,'add only')
    need(str(uuid.UUID(device)).upper()==device and tag=='PhotoProbe-'+str(uuid.UUID(tag[11:])),'device')
    def checked():check_created(sim,device,tag,kind,runtime,booted=True)
    checked()
    row['setup']=1
    sim('install',device,str(app),timeout=240)
    checked()
    row['setup']=2
    sim('privacy',device,'grant','photos-add',APP_ID)
    checked()
    row['setup']=3
    ticket=tag+'|'+device+'|'+str(uuid.uuid4())
    library=root(device,APP_ID)
    fresh(library/'X13.ticket',ticket.encode())
    checked();row['setup']=4
    return library,ticket
# Only the two fixed, non-interlaced PNGs issued by this test. No system drawing, no rescaling.
import zlib,struct
RAMP=((255,0,255,0),(255,0,0,64),(255,0,0,128),(0,255,0,255),
      (0,0,255,192),(255,255,0,255),(255,0,0,255),(0,255,255,0))
SHAPE=((37,23,4,3),(23,13,8,6))
class RawFault(Exception):pass
def require(ok,code):
    if not ok:raise RawFault(code)
def inflate_exact(stream,limit,code):
    dec=zlib.decompressobj()
    try:result=dec.decompress(stream,limit+1)
    except zlib.error:raise RawFault(code)
    require(dec.eof and not dec.unused_data and not dec.unconsumed_tail and 0<len(result)<=limit,code)
    return result
def upright(exif):
    # PNG eXIf is TIFF. Any orientation other than upright fails, including duplicates.
    require(len(exif)>=8 and exif[:2] in (b'II',b'MM'),54)
    order='little' if exif[:2]==b'II' else 'big'
    number=lambda pos,size:int.from_bytes(exif[pos:pos+size],order)
    off=number(4,4)
    require(number(2,2)==42 and 8<=off<=len(exif)-2,54)
    size=number(off,2)
    require(off+2+12*size+4<=len(exif),54)
    found=0
    for pos in range(off+2,off+2+12*size,12):
        if number(pos,2)==274:
            require(not found and number(pos+2,2)==3 and number(pos+4,4)==1 and number(pos+8,2)==1,54)
            found=1
    return found
def expand_png(raw,n):
    require(type(n)is int and n in (1,2) and type(raw)is bytes and 32<len(raw)<131072 and
            raw[:8]==b'\x89PNG\r\n\x1a\n',50)
    width,height,depth,color=SHAPE[n-1]
    off=8;tags={};image=[];meta=bytearray();closed=False
    while off<len(raw):
        require(off+12<=len(raw) and b'IEND' not in tags,51)
        size=int.from_bytes(raw[off:off+4],'big')
        k=raw[off+4:off+8];start=off+8;end=start+size
        require(end+4<=len(raw) and re.fullmatch(b'[A-Za-z]{2}[A-Z][A-Za-z]',k) and
                zlib.crc32(raw[off+4:end])==int.from_bytes(raw[end:end+4],'big'),51)
        body=raw[start:end]
        require(tags or k==b'IHDR',51)
        if k==b'IDAT':
            require(not closed and (color==6 or b'PLTE'in tags),51)
            image.append(body)
        else:
            if image:closed=True
            require(k[0]>=97 or k in (b'IHDR',b'PLTE',b'IEND'),51)
            require(k not in (b'acTL',b'fcTL',b'fdAT') and
                    (k not in tags or k in (b'tEXt',b'iTXt',b'zTXt',b'sPLT')),51)
            if k in (b'PLTE',b'tRNS',b'iCCP',b'sRGB',b'gAMA',b'cHRM',b'sBIT'):require(not image,51)
            if k==b'IHDR':require(body==struct.pack('>IIBBBBB',width,height,depth,color,0,0,0),50)
            if k==b'IEND':require(not size and image,51)
            if k==b'PLTE':require(0<size<=768 and size%3==0 and b'tRNS' not in tags,57)
            if k==b'tRNS':require(color==3 and b'PLTE' in tags,57)
            tags[k]=body;meta.extend(raw[off:end+4])
        off=end+4
    require(b'IEND' in tags,51)
    srgb=tags.get(b'sRGB')
    require(srgb is None or len(srgb)==1 and srgb[0]<=3,52)
    if b'gAMA' in tags:require(len(tags[b'gAMA'])==4 and any(tags[b'gAMA']),52)
    if b'cHRM'in tags:require(len(tags[b'cHRM'])==32,52)
    icc=''
    if b'iCCP'in tags:
        name,sep,data=tags[b'iCCP'].partition(b'\0')
        require(1<=len(name)<=79 and sep and data[:1]==b'\0',53)
        profile=inflate_exact(data[1:],1048576,53)
        require(128<=len(profile)==int.from_bytes(profile[:4],'big') and profile[16:20]==b'RGB ' and profile[36:40]==b'acsp',53)
        icc=digest(profile)
    orient=upright(tags[b'eXIf']) if b'eXIf'in tags else 0
    if color==3:
        require(tags.get(b'PLTE')==bytes(b for p in RAMP for b in p[:3]) and
                tags.get(b'tRNS')==bytes(p[3] for p in RAMP) and srgb==b'\0',57)
    stride=(width+1)//2 if color==3 else width*4
    bpp=1 if color==3 else 4
    length=(stride+1)*height
    scan=inflate_exact(b''.join(image),length,55)
    require(len(scan)==length,55)
    above=bytearray(stride);out=bytearray()
    for y in range(height):
        pos=y*(stride+1);flag=scan[pos];require(flag<=4,56)
        line=bytearray(scan[pos+1:pos+1+stride])
        for i in range(stride):
            left=line[i-bpp] if i>=bpp else 0
            up=above[i];corner=above[i-bpp] if i>=bpp else 0
            if flag==4:
                estimated=left+up-corner
                a,b,c=abs(estimated-left),abs(estimated-up),abs(estimated-corner)
                add=left if a<=b and a<=c else (up if b<=c else corner)
            else:add=(0,left,up,(left+up)//2)[flag]
            line[i]=(line[i]+add)&255
        above=line
        if color==6:out.extend(line)
        else:
            for x in range(width):
                ix=(line[x//2]>>(4 if x%2==0 else 0))&15
                require(ix<len(RAMP),57)
                out.extend(RAMP[ix])
    return bytes(out),[digest(meta),-1 if srgb is None else srgb[0],icc,orient]
def canonical(data):
    return bytes(x if i%4==3 else (x*data[i|3]+127)//255 for i,x in enumerate(data))
def reference(n):
    w,h,_,_=SHAPE[n-1]
    rgba=bytearray()
    for y in range(h):
        for x in range(w):
            u,v=(x,y) if n==1 else (x+5,y+3)
            p=RAMP[((u*5+3*v+u*v//7)^((u+v*2)//5))%8]
            # Whole-file passthrough retains hidden RGB. The cropped raster starts on clear black.
            rgba.extend(p if n==1 or p[3] else (0,0,0,0))
    need(digest(canonical(rgba))==PIXELS[n-1],'independent palette model')
    return bytes(rgba)
def delta(actual,expected,n):
    w,h,_,_=SHAPE[n-1];counts=[0,0,0,0];first=[]
    need(len(actual)==len(expected)==w*h*4,'comparison size')
    for i,(observed,wanted) in enumerate(zip(actual,expected)):
        if observed==wanted:continue
        alpha=expected[i|3]
        group=3 if i%4==3 else 0 if not alpha else 2 if alpha==255 else 1
        counts[group]+=1
        if not first:first=[i//4%w,i//4//w,i%4,wanted,observed]
    return [delta_class(actual,expected,w,counts),counts,first]
def delta_class(actual,expected,w,counts):
    if not any(counts):return 0
    if not any(actual):return 18
    if actual==b''.join(expected[p:p+4*w]for p in range(len(expected)-4*w,-1,-4*w)):return 19
    return delta_tag(counts)
def delta_tag(counts):
    mask=sum(1<<i for i,x in enumerate(counts) if x)
    return {0:0,1:20,2:21,4:22,8:24}.get(mask,26 if mask&8 else 25)
def evaluate(raw,cg,n):
    target=reference(n)
    m=dict(png=digest(raw),rgba='',weighted='',meta=[],error=0,difference=[],
           cg=digest(cg) if cg else '',drawing=delta(cg,canonical(target),n) if cg else [])
    try:
        data,meta=expand_png(raw,n)
        m.update(rgba=digest(data),weighted=digest(canonical(data)),meta=meta,difference=delta(data,target,n))
    except RawFault as exc:m['error']=exc.args[0]
    return m
def exact_delta(info,target,n,stamp):
    code,counts,first=info
    w,h,_,_=SHAPE[n-1]
    need(type(info)is list and type(counts)is list and len(counts)==4 and
         all(integer(x,0,w*h*4) for x in counts) and type(code)is int and type(first)is list,'delta fields')
    capacity=[0,0,0,w*h]
    for alpha in target[3::4]:capacity[0 if not alpha else 2 if alpha==255 else 1]+=3
    need(all(x<=y for x,y in zip(counts,capacity)),'delta size')
    if not code:
        need(not any(counts) and not first and stamp==digest(target),'exact bytes')
        return True
    need(stamp!=digest(target),'hash conflict')
    if code in (18,19):
        sample=bytes(len(target)) if code==18 else b''.join(target[p:p+4*w]for p in range(len(target)-4*w,-1,-4*w))
        need(stamp==digest(sample) and info==delta(sample,target,n),'special delta')
    x,y,k,b,a=first
    need(all(type(i)is int for i in first) and 0<=x<w and 0<=y<h and 0<=k<4 and
         0<=a<=255 and a!=b and b==target[(y*w+x)*4+k] and
         (code in (18,19) or code==delta_tag(counts)),'first difference')
    alpha=target[(y*w+x)*4+3]
    need(counts[3 if k==3 else 0 if not alpha else 2 if alpha==255 else 1]>0,'channel')
    return False
ACCESS=(0,30,35,36,37,38,43)
NO_RESOURCE=(30,31,32,33,35,36,37,38,39,43)

def prime(device,folder,ticket,mark,checked):
    # Only the isolated reader is installed here. Launch it with a ticket
    # before granting read access, and without any asset identifiers. The
    # writer is never relaunched and never acquires this permission.
    mark(61)
    probe=folder/'X23.ready'
    need(not any(os.path.lexists(folder/n) for n in ('X23.ready','pair.json','verified.json','X13.ticket')),'stale probe')
    fresh(folder/'X13.ticket',ticket.encode())
    checked()
    sim('launch',device,OBSERVER,'-X23Probe',timeout=45)
    mark(62)
    until=time.monotonic()+budget(25,170)
    while not os.path.lexists(probe):
        left=until-time.monotonic()
        if left<=0:raise subprocess.TimeoutExpired('permission probe',25)
        time.sleep(min(.2,left))
    mark(63)
    text=small(probe)
    prefix=digest(ticket.encode())+'|'
    code,=[n for n in ACCESS if text==(prefix+str(n)).encode()]
    need(small(folder/'X13.ticket')==ticket.encode() and root(device,OBSERVER)==folder,'wrong probe')
    checked()
    sim('terminate',device,OBSERVER,timeout=30)
    checked()
    return code

def measured(raw,cg,n):
    # In sample 1 both labelled planes are bound by the existing signed-off
    # SHA of the local .cg. Sample 2 has a single, native RGBA plane.
    size=len(reference(n))
    need(cg is None or len(cg)==size*(2 if n==1 else 1),'drawing size')
    actual=cg[:size] if cg else None
    system=cg[size:] if cg and n==1 else actual
    m=evaluate(raw,actual,n)
    m.update(imageIO=digest(system) if system else '',
             imageIODelta=delta(system,canonical(reference(n)),n) if system else [])
    return m


def report_ok(m,n,require_cg):
    target=reference(n)
    need(set(m)=={'png','rgba','weighted','meta','error','difference','cg','drawing','imageIO','imageIODelta'} and
         re.fullmatch(FINGER,m['png']) and type(m['error'])is int,'pixel report')
    if require_cg:
        need(re.fullmatch(FINGER,m['cg']),'drawing witness')
        primary=exact_delta(m['drawing'],canonical(target),n,m['cg'])
        need(re.fullmatch(FINGER,m['imageIO']),'native drawing hash')
        exact_delta(m['imageIODelta'],canonical(target),n,m['imageIO'])
        if n==2:need(m['cg']==m['imageIO'] and m['drawing']==m['imageIODelta'],'single RGBA plane')
    else:
        primary=False
        need(m['cg']==m['imageIO']=='' and m['drawing']==m['imageIODelta']==[],'unexpected drawing')
    if m['error']:
        need(m['error'] in range(50,58) and m['meta']==m['difference']==[] and m['weighted']==m['rgba']=='','parse failure')
        return False
    meta,intent,icc,orient=m['meta']
    need(re.fullmatch(FINGER,meta) and integer(intent,-1,3) and
         (icc=='' or re.fullmatch(FINGER,icc)) and integer(orient,0,1),'metadata')
    need(re.fullmatch(FINGER,m['rgba']) and re.fullmatch(FINGER,m['weighted']),'raw digests')
    exact=exact_delta(m['difference'],target,n,m['rgba'])
    if exact:need(m['weighted']==PIXELS[n-1],'canonical premultiplication')
    if n==1 and m['png']==PNG:
        need(exact and m['meta']==INDEX_METADATA,'indexed resource identity')
    return exact and primary
def sample_ok(sample):
    n,pre,post,code=sample
    need(integer(n,1,2) and type(code)is int and code in CODES,'resource status')
    need((pre['png']==PNG)==(n==1),'source PNG identity')
    before=report_ok(pre,n,True)
    if code in NO_RESOURCE:
        need(post is None,'unexpected resource')
        return False
    after=report_ok(post,n,code==0)
    need((pre['png']!=post['png'])==(code==34),'resource digest')
    if code!=34:
        need({k:v for k,v in pre.items()if k not in ('cg','drawing','imageIO','imageIODelta')}==
             {k:v for k,v in post.items()if k not in ('cg','drawing','imageIO','imageIODelta')},'same PNG different raw data')
    return code==0 and before and after

INDEX_METADATA=['3b92ee129b937fe624ecbb97acc28969726e665d8234055ba32c47e43041aed8', 0, '', 0]
def material(folder,n,kind):
    # Only fixed synthetic inputs in this device's isolated Library, never an uploaded attachment.
    f=folder/('R19-%d.%s'%(n,kind))
    return fixed_file(f,131071)
def collect(items,app,observer,codes,drawings):
    need(type(drawings)is list and len(drawings)==2 and
         all(type(s)is str and (bool(re.fullmatch(FINGER,s)) if c==0 else s=='')
             for s,c in zip(drawings,codes)),'readback bindings')
    rows=[]
    for request in items:
        n=request['kind'];code=codes[n-1]
        png=material(app,n,'png');cg=material(app,n,'cg')
        need(digest(png)==request['png'] and digest(cg)==request['pixels'],'commit binding')
        pre=measured(png,cg,n);post=None
        if code not in NO_RESOURCE:
            original=material(observer,n,'png')
            observed=material(observer,n,'cg') if code==0 else None
            need((original!=png)==(code==34) and
                 (code or digest(observed)==drawings[n-1]),'original binding')
            post=measured(original,observed,n)
        rows.append([n,pre,post,code])
    return rows

def writer_identity(folder,ticket):
    stamp=folder/'X13.ticket'
    need(small(stamp)==ticket.encode(),'ticket')
    def key(path):
        st=path.stat()
        need(st.st_ino>0,'missing file ID')
        return st.st_dev,st.st_ino,getattr(st,'st_birthtime_ns',getattr(st,'st_birthtime',None))
    return key(folder),key(stamp),stamp.stat().st_mtime_ns
def writer_folder(device,old,ticket,identity,mark):
    mark(11)
    folder=root(device,APP_ID)
    if folder!=old:
        # Only a rename of this device's existing Library can pass. No enumeration or copied tickets.
        mark(12)
        need(old.parent.parent==folder.parent.parent,'different container')
        try:old.lstat()
        except FileNotFoundError:pass
        else:raise ValueError('ambiguous container')
        for base in (old.parent,folder.parent):
            need(str(uuid.UUID(base.name))==base.name.lower(),'container UUID')
    mark(13)
    current=writer_identity(folder,ticket)
    mark(17)
    need(current[0]==identity[0],'different Library')
    mark(18)
    need(current[1:]==identity[1:],'different ticket file')
    return folder
def requests_for(folder,ticket,numbers,mark=lambda _:None):
    need(small(folder/'X13.ticket')==ticket.encode(),'ticket')
    items=[]
    for n in numbers:
        path=folder/('X13-%d.json'%n)
        mark(20+10*n)
        body=small(path)
        mark(21+10*n)
        r=json.loads(body,object_pairs_hook=unique)
        mark(22+10*n)
        need(set(r)=={'kind','ticket','asset','filename','png','pixels'} and type(r['kind'])is int and r['kind']==n and
             r['ticket']==ticket and re.fullmatch(FINGER,r['pixels']) and re.fullmatch(FINGER,r['png']) and
             (r['png']==PNG)==(n==1) and re.fullmatch(r'Scene-[A-Fa-f0-9-]{36}\.png',r['filename']) and
             re.fullmatch(r'[A-Fa-f0-9-]{36}/L[0-9]+/[0-9]+',r['asset']),'local commit')
        mark(23+10*n)
        uuid.UUID(r['filename'][6:-4]);uuid.UUID(r['asset'].split('/')[0])
        items.append(r)
    mark(15)
    need(all(len({v[k]for v in items})==len(items) for k in ('asset','filename','png')),'repeated item')
    return items
def compare(row,device,tag,kind,runtime,folder,ticket,identity):
    numbers=sorted(n for n,s in row['cases']if s==1)
    if not numbers:return
    def checked():check_created(sim,device,tag,kind,runtime,booted=True)
    checked();row['readstep']=1
    def mark(n):row['readstep']=n
    folder=writer_folder(device,folder,ticket,identity,mark)
    mark(14)
    need(observer_product()==row['reader'],'binding')
    items=requests_for(folder,ticket,numbers,mark)
    mark(16)
    data=pack(items)
    need(root(device,APP_ID)==folder and writer_identity(folder,ticket)==identity,'changed before install')
    row['readstep']=2
    sim('install',device,str(scratch/'Verify.app'),timeout=180)
    checked();row['readstep']=3
    home=root(device,OBSERVER)
    need(home!=folder,'separate reader')
    row['probe']=prime(device,home,ticket,mark,checked)
    mark(64)
    need(observer_product()==row['reader'] and root(device,OBSERVER)==home,'changed probe')
    sim('privacy',device,'grant','photos',OBSERVER)
    try:
        checked();row['readstep']=4
        observer=root(device,OBSERVER)
        need(observer!=folder,'separate reader')
        need(observer==home and small(observer/'X13.ticket')==ticket.encode(),'changed probe ticket')
        fresh(observer/'pair.json',data)
        ack=observer/'verified.json'
        need(not ack.is_symlink() and not ack.exists(),'old ack')
        row['readstep']=5
        sim('launch',device,OBSERVER,timeout=45)
        reply=wait_reply(ack,mark)
        row['readstep']=6
        codes=reply['codes']
        need(set(reply)=={'binding','codes','drawings'} and reply['binding']==digest(data) and type(codes)is list and
             len(codes)==2 and all(type(c)is int and ((n in numbers and c in CODES) or (n not in numbers and c==-1))
               for n,c in enumerate(codes,1)),'reply')
        checked()
        mark(54)
        need(root(device,OBSERVER)==observer and observer_product()==row['reader'],'changed reader')
        need(small(observer/'X13.ticket')==ticket.encode() and small(observer/'pair.json')==data,'reader request')
        mark(55)
        need(root(device,APP_ID)==folder and writer_identity(folder,ticket)==identity and
             items==requests_for(folder,ticket,numbers),'changed before readback')
        mark(56)
        row['samples']=collect(items,folder,observer,codes,reply['drawings'])
        row['readstep']=7
    finally:
        checked()
        sim('privacy',device,'revoke','photos',OBSERVER)
CODES=(0,10,11,12,13,14,15,16,17,34,*NO_RESOURCE)
def decode_output(row,raw):
    need(type(raw)is bytes and 0<len(raw)<=LIMIT,'no stream')
    row['log']=digest(raw)
    for pos,s in enumerate(raw.decode('utf8','replace').splitlines(),1):
        s=s.strip()
        if s.startswith('Test Case '):
            m=re.fullmatch(r"Test Case '-\[(?:FairiesUITests\.)?FairiesUITests (testExport\w+)\]' (started|passed|failed)(?: \([0-9.]+ seconds?\))?\.",s)
            if m and m[1]in TESTS and len(row['events'])<4:
                row['events'].append([pos,1+TESTS.index(m[1]),('started','passed','failed').index(m[2])])
            else:row['invalid']=True
        elif re.search(r'\bX13\b',s):
            m=re.fullmatch(r'X13 ([12]) ([1-7]) ([0-9]{1,3})',s)
            if m and len(row['markers'])<14:row['markers'].append([pos,*map(int,m.groups())])
            else:row['invalid']=True
def verify_stream(row):
    entries=sorted((r[0],r[1:])for key in ('events','markers')for r in row[key])
    need(not row['invalid'] and len({p for p,v in entries})==len(entries),'invalid stream')
    current=0;methods=[];proof=[];used=set()
    for line,values in entries:
        n,x=values[:2]
        if len(values)==2:
            if x==0:
                need(not current and n not in used,'repeat')
                used.add(n);current=n;stage=0;checked=False
            else:
                need(n==current and (x==2 or (stage==7 and checked)),'terminal')
                methods.append([n,x]);current=0
        else:
            code=values[2]
            if x==5 and code:
                need(n==current and stage==4 and (code==11 or n==2 and 1<=code<=10),'UI boundary')
                stage=8  # A diagnostic here can terminate only in failure.
                continue
            need(n==current and x==stage+1 and (x==6 or code==0),'stage')
            if x==6:checked=code==99
            if x==7:need(checked,'save incomplete')
            stage=x;proof.append(line)
    p=sum(v==1 for n,v in methods)
    need(not current and used=={1,2} and pack(sorted(row['cases']))==pack(sorted(methods))
        and pack(row['counts'])==pack([p,2-p,0,2]) and row['code']==(0 if p==2 else 65),'counts')
    need(pack(row['proof'])==pack(proof if p==2 else []),'marker proof')
    return p==2
def prove(row):
    need(set(row)==set(blank(row['family'])) and row['family']in FAMILIES and
         pack(row['ordinals'])==pack(ORDINALS) and type(row['clean'])is bool and type(row['invalid'])is bool and
         integer(row['code'],-255,255) and integer(row['setup'],0,4) and integer(row['reason'],0,3) and
         integer(row['elapsed'],0,GLOBAL_BUDGET*1000) and
         (integer(row['readstep'],0,7) or
          (row['reason'] and row['setup']==4 and row['code'] in (0,65) and row['samples']==[] and
           type(row['readstep'])is int and row['readstep']in (11,12,13,14,15,16,17,18,30,31,32,33,40,41,42,43,51,52,53,54,55,56,61,62,63,64))),'row header')
    need(type(row['probe'])is int and row['probe'] in (-1,*ACCESS),'permission observation')
    need(row['model'] in ('',*MODELS[row['family']]) and (row['runtime']=='' or
         re.fullmatch(r'com\.apple\.CoreSimulator\.SimRuntime\.iOS-26(?:-\d+)+',row['runtime'])),'target')
    need(all(s==''or re.fullmatch(FINGER,s)for s in (row['log'],row['product'],row['reader'])),'hashes')
    for key,width,limit in [('events',3,4),('markers',4,14)]:
        rows=row[key]
        need(type(rows)is list and len(rows)<=limit,'trace')
        last=0
        for r in rows:
            need(type(r)is list and len(r)==width and integer(r[0],last+1) and integer(r[1],1,2)
                 and (integer(r[2],0,2)if width==3 else integer(r[2],1,7) and integer(r[3],0,136)),'field')
            last=r[0]
    need(type(row['samples'])is list and len(row['samples'])<=2,'sample count')
    numbers=[];results=[]
    for sample in row['samples']:
        need(type(sample)is list and len(sample)==4 and sample[0] not in numbers,'repeat item')
        results.append(sample_ok(sample))
        numbers.append(sample[0])
    if row['reason']:
        need(all(row[k]==[]for k in ('counts','proof','cases')),'partial')
        return False
    need(row['clean'] and row['setup']==4 and row['log'] and row['model'] and row['runtime'] and
         row['product'] and row['reader'] and row['elapsed']>0,'target proof')
    passed=verify_stream(row)
    need((row['probe']!=-1)==bool(numbers),'permission probe required')
    need(numbers==sorted(n for n,s in row['cases'] if s==1)and row['readstep']==(7 if numbers else 0),'readback required')
    return passed and all(results)
def parse_test(row,raw,summary,details,device,runtime):
    counts,cases=native_result(row,summary,details,device,runtime)
    proof=[]
    if not counts[1]:
        verify_result(summary,details,device,runtime)
        proof=[r[0]for r in row['markers']]
    update=dict(counts=counts,cases=cases,proof=proof)
    verify_stream(dict(row,**update))
    row.update(update)

def run_target(doc,project,family,index,registered):
    row=blank(family)
    doc['devices'].append(row)
    t=time.monotonic()
    step=10*index
    phase(doc,step)
    device=None
    try:
        before=available_devices(sim)
        model,kind,runtime=select_hardware(before,family)
        row.update(model=model,runtime=runtime)
        tag='PhotoProbe-'+str(uuid.uuid4())
        serial=str(uuid.UUID(sim('create',tag,kind,runtime))).upper()
        need(not any(x['udid'].upper()==serial for rows in before['devices'].values() for x in rows),'preexisting simulator')
        check_created(sim,serial,tag,kind,runtime)
        device=serial
        phase(doc,step+1)
        if index==1:
            need(registered is None and doc['buildCode']==-1,'second build')
            base=invocation(device,scratch)
            build=[x for x in base if not x.startswith('-only-testing:')]
            build[1]='build-for-testing'
            build[build.index('-resultBundlePath')+1]=str(scratch/'Prebuild.xcresult')
            build.append('COMPILER_INDEX_STORE_ENABLE=NO')
            phase(doc,step+2)
            reply=subprocess.run(build,cwd=project,timeout=budget(950,1800),stdin=subprocess.DEVNULL,
                                 stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
            doc['buildCode']=reply.returncode
            need(reply.returncode==0,'compile')
            registered=_test_plan(scratch)
            doc['plan']=registered[1]
            doc['product']=product(scratch/'DerivedData')
        need(registered is not None and _test_plan(scratch)==registered and
             product(scratch/'DerivedData')==doc['product'],'changed prebuilt')
        row['product']=doc['product']
        row['reader']=doc['reader']
        phase(doc,step+3)
        sim('bootstatus',device,'-b',timeout=550)
        check_created(sim,device,tag,kind,runtime,booted=True)
        folder,ticket=isolate(row,device,tag,kind,runtime)
        identity=writer_identity(folder,ticket)
        dest='platform=iOS Simulator,id='+device
        bundle=scratch/(family+'.xcresult')
        need(not bundle.exists(),'old bundle')
        cmd=['xcodebuild','test-without-building','-xctestrun',str(registered[0]),
             '-destination',dest,'-destination-timeout','180','-parallel-testing-enabled','NO',
             *['-only-testing:'+TARGET+'/FairiesUITests/'+name for name in TESTS],
             '-resultBundlePath',str(bundle)]
        phase(doc,step+4)
        limit=budget(1000,1500 if index==1 else 450)
        try:
            row['code'],raw=execute_test(cmd,project,limit)
            decode_output(row,raw)
        except subprocess.TimeoutExpired as exc:
            if exc.output:
                with contextlib.suppress(Exception):decode_output(row,exc.output)
            raise
        phase(doc,step+5)
        def result(k):return json.loads(read('xcrun','xcresulttool','get','test-results',k,'--path',str(bundle)))
        parse_test(row,raw,result('summary'),result('tests'),device,runtime)
        compare(row,device,tag,kind,runtime,folder,ticket,identity)
        need(_test_plan(scratch)==registered and product(scratch/'DerivedData')==row['product'],'changed after run')
    except subprocess.TimeoutExpired:row['reason']=1
    except Exception:row['reason']=2
    finally:
        if device:
            try:
                check_created(sim,device,tag,kind,runtime)
                with contextlib.suppress(subprocess.CalledProcessError):sim('shutdown',device,timeout=60)
                check_created(sim,device,tag,kind,runtime)
                sim('delete',device,timeout=60)
                row['clean']=True
            except Exception:row['reason']=3
        if row['reason']:row.update(counts=[],cases=[],proof=[])
        row['elapsed']=int((time.monotonic()-t)*1000)
        phase(doc,step+6)
    return registered

def newdoc(bound):
    return dict(bound,state=0,xcode='',sdk='',plan='',product='',reader='',timeline=[],devices=[],buildCode=-1)
def accept(doc,bound):
    need(set(doc)==set(newdoc(bound)) and pack({k:doc[k]for k in bound})==pack(bound) and
         integer(doc['state'],1,4) and integer(doc['buildCode'],-255,255),'document')
    for n in ('xcode','sdk'):
        need(doc[n]=='' or re.fullmatch(r'26(?:\.\d+){0,2}',doc[n]),'toolchain')
    for n in ('product','plan','reader'):need(doc[n]=='' or re.fullmatch(FINGER,doc[n]),'product')
    timeline=doc['timeline'];expected=[0,1,2,3,10,11,12,13,14,15,16,20,21,23,24,25,26,30]
    need(type(timeline)is list and 0<len(timeline)<=len(expected),'timeline')
    older=-1
    for step,ms in timeline:
        need(integer(step) and step in expected and integer(ms,older,GLOBAL_BUDGET*1000),'time')
        expected=expected[expected.index(step)+1:]
        older=ms
    devices=doc['devices']
    need(type(devices)is list and len(devices)<=2,'family count')
    checks=[]
    for i,r in enumerate(devices):
        need(r['family']==FAMILIES[i] and (not r['reader'] or r['reader']==doc['reader']) and (not r['product'] or r['product']==doc['product']),'families')
        checks.append(prove(r))
    if doc['state'] in (1,4):
        need(doc['reader'] and doc['product'] and doc['plan'] and doc['xcode'] and doc['sdk'] and doc['buildCode']==0 and
             len(devices)==2 and not any(r['reason']for r in devices) and
             [p[0]for p in timeline]==[0,1,2,3,10,11,12,13,14,15,16,20,21,23,24,25,26,30] and
             (doc['state']==1)==all(checks),'missing paired native result')
    return checks
def run_pair(doc,project):
    need(platform.system()=='Darwin' and platform.machine()=='arm64','host')
    phase(doc,1)
    os.environ['DEVELOPER_DIR']=developer()
    xcode=read('xcodebuild','-version').splitlines()[0]
    sdk=read('xcrun','--sdk','iphonesimulator','--show-sdk-version')
    need(re.fullmatch(r'Xcode 26(?:\.\d+){0,2}',xcode) and re.fullmatch(r'26(?:\.\d+){0,2}',sdk),'toolchain')
    doc.update(xcode=xcode[6:],sdk=sdk)
    phase(doc,2)
    require_metal(component)
    phase(doc,3)
    doc['reader']=build_observer()
    registered=run_target(doc,project,'iPhone',1,None)
    need(registered and doc['product'] and doc['buildCode']==0,'missing prebuild')
    again=run_target(doc,project,'iPad',2,registered)
    need(observer_product()==doc['reader'] and _test_plan(scratch)==registered==again and product(scratch/'DerivedData')==doc['product'],'prebuild changed')
    phase(doc,30)
def main():
    global OUTPUT,start,end,scratch
    start=time.monotonic();end=start+GLOBAL_BUDGET
    e=os.environ;mode=guard(e)
    OUTPUT=Path(e['RUNNER_TEMP']).resolve(strict=True)/'exportpair-arm.json'
    need(not OUTPUT.exists() and not OUTPUT.is_symlink(),'fresh output')
    proj,cfg,driver=inventory(ROOT)
    bound=identity(mode,e['GITHUB_SHA'],int(e['GITHUB_RUN_ID']),cfg,driver)
    doc=newdoc(bound)
    phase(doc,0)
    try:
        with tempfile.TemporaryDirectory(prefix='exportpair-') as tmp:
            scratch=Path(tmp).resolve()
            project=scratch/'Project'
            need(read('/usr/bin/git','-C',str(ROOT),'rev-parse','HEAD')==bound['commit'],'wrong checkout')
            for k,v in proj.items():
                p=project/k
                need(p.resolve()==p and p.is_relative_to(project),'project path')
                p.parent.mkdir(parents=True,exist_ok=True)
                with p.open('xb') as f:f.write(v)
            run_pair(doc,project)
            need(inventory(ROOT)==(proj,cfg,driver),'changed checkout')
            ok=[prove(row)for row in doc['devices']]
            doc['state']=2 if any(r['reason']for r in doc['devices']) else 1 if all(ok) else 4
            accept(doc,bound)
    except subprocess.TimeoutExpired:doc['state']=3
    except Exception:doc['state']=2
    report(doc,True)
    return 0 if doc['state']==1 else 1
if __name__=='__main__':
    try:rc=main()
    except Exception:
        print('XSTEP 99 0',flush=True)
        rc=2
    raise SystemExit(rc)
