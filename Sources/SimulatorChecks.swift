#if targetEnvironment(simulator)
import Foundation
import CryptoKit

/// Only simulator UI automation opts into this isolated, generated document.
/// No application data, file picker history or production saves are used by the checks.
extension InterfaceDemo {
    static var simulatorPaths: MediaPaths? {
        guard let key = ProcessInfo.processInfo.environment["FAIRIES_SIMULATOR_PROFILE"],
              let token = UUID(uuidString: key) else { return nil }
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(token.uuidString)
        return MediaPaths(documents: base.appendingPathComponent("Documents"),
                          packaged: base.appendingPathComponent("Empty"),
                          storage: base.appendingPathComponent("State"))
    }

    static func simulatorPack(in location: MediaPaths) throws -> URL {
        let fresh = location.installed.isEmpty
        let revision = #"{"lines":{"a.1":{"text":"钟声响了。风从海上吹来。"}}}"#
        let body = fresh ? data : Data(revision.utf8)
        let sha = SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined()
        let item: [String: Any] = ["path": fresh ? "story.json" : "Locales/zh.json",
                                   "size": body.count, "sha256": sha]
        let manifest: [String: Any] = ["files": [item], "project": "local.fairies.sample",
                                       "mode": fresh ? "full" : "patch"]
        let bytes = try JSONSerialization.data(withJSONObject: manifest)
        var archive = Data("FFPACK01".utf8)
        var length = UInt64(bytes.count).littleEndian
        withUnsafeBytes(of: &length) { archive.append(contentsOf: $0) }
        archive.append(bytes)
        archive.append(body)
        try location.files.createDirectory(at: location.documents, withIntermediateDirectories: true)
        let url = location.documents.appendingPathComponent("Fixture.ffpack")
        try archive.write(to: url, options: .atomic)
        return url
    }
}
#endif
