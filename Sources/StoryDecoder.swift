import Foundation

/// Use independent Foundation decoders only for the compact UTF-8 layout
/// emitted by the compiler. Other documents take the original path unchanged.
enum StoryDecoder {
    static func decode(_ data: Data) throws -> Story {
        let device = ProcessInfo.processInfo
        #if os(iOS)
        if device.isLowPowerModeEnabled || device.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue {
            return try JSONDecoder().decode(Story.self, from: data)
        }
        #endif
        let workers = device.activeProcessorCount >= 6 && device.physicalMemory >= 5 << 30 ? 3 : 2
        guard data.count >= 2 << 20, data.count <= 32 << 20, device.activeProcessorCount >= 4,
              device.physicalMemory >= 3 << 30, data.startIndex == 0, let plan = Plan(data) else {
            return try JSONDecoder().decode(Story.self, from: data)
        }
        return try plan.decode(data, workers: workers)
    }

    private enum Section { case scenes, code }
    private struct Chunk {
        let section: Section
        let bounds: Range<Int>
        let firstElement: Int
    }

    /// Find object boundaries, not values. No nested value ever bypasses
    /// JSONDecoder. A key we cannot identify unambiguously cancels splitting.
    private struct Plan {
        var chunks: [Chunk] = []
        var omitted: [Range<Int>] = []

        init?(_ data: Data) {
            guard data.withUnsafeBytes({ bytes in
                var cursor = 0
                return object(bytes, &cursor, root: true) && cursor == bytes.count && omitted.count == 2
            }) else { return nil }
            // Rebuilding a metadata-heavy header costs another large Data.
            // Keep the original decoder if the two arrays cover less than half.
            let bodyBytes = omitted[0].count + omitted[1].count
            guard bodyBytes >= data.count - bodyBytes else { return nil }
        }

        private mutating func object(_ b: UnsafeRawBufferPointer, _ i: inout Int, root: Bool) -> Bool {
            guard i < b.count, b[i] == 123 else { return false } // {
            i += 1
            var keys = Set<String>()
            while i < b.count, b[i] == 34 {
                i += 1
                let start = i
                while i < b.count, (65...90).contains(b[i]) || (97...122).contains(b[i]) { i += 1 }
                guard i > start, i - start <= 32, keys.count < 32, i + 1 < b.count,
                      b[i] == 34, b[i + 1] == 58 else { return false } // ":
                let key = String(decoding: b[start..<i], as: UTF8.self)
                guard keys.insert(key).inserted else { return false }
                i += 2
                if root && key == "flow" {
                    guard object(b, &i, root: false) else { return false }
                } else if key == (root ? "scenes" : "code") {
                    guard array(b, &i, root ? .scenes : .code) else { return false }
                } else if !value(b, &i) { return false }
                guard i < b.count else { return false }
                let delimiter = b[i]
                i += 1
                if delimiter == 125 { return true } // }
                if delimiter != 44 { return false } // ,
            }
            return false
        }

        private mutating func array(_ b: UnsafeRawBufferPointer, _ i: inout Int, _ section: Section) -> Bool {
            guard i < b.count, b[i] == 91 else { return false } // [
            i += 1
            let first = i
            var begin = i
            var position = 0, base = 0
            while i < b.count, b[i] == 123 {
                let start = i
                guard value(b, &i), i < b.count, b[i - 1] == 125,
                      i - start <= 1 << 20, b[i] == 44 || b[i] == 93 else { return false }
                position += 1
                if i - begin >= 512 << 10 || b[i] == 93 {
                    chunks.append(Chunk(section: section, bounds: begin..<i, firstElement: base))
                    base = position
                    begin = i + 1
                }
                if b[i] == 93 { // ]
                    omitted.append(first..<i)
                    i += 1
                    return true
                }
                i += 1
            }
            return false
        }

        private func value(_ b: UnsafeRawBufferPointer, _ i: inout Int) -> Bool {
            let first = i
            var depth = 0
            var quoted = false
            while i < b.count {
                let byte = b[i]
                if quoted {
                    if byte == 92 { i += 1 } // escaped byte
                    else if byte == 34 { quoted = false }
                } else {
                    switch byte {
                    case 34: quoted = true
                    case 91, 123:
                        depth += 1
                        if depth > 64 { return false }
                    case 93, 125:
                        if depth == 0 { return i > first }
                        depth -= 1
                    case 44 where depth == 0: return i > first
                    default: break
                    }
                }
                i += 1
            }
            return false
        }

        func decode(_ data: Data, workers: Int) throws -> Story {
            let results = Results(count: chunks.count)
            DispatchQueue.concurrentPerform(iterations: workers) { _ in
                while let index = results.takeJob() {
                    do {
                        let decoder = JSONDecoder()
                        if index == chunks.count {
                            var header = Data(capacity: data.count - omitted[0].count - omitted[1].count)
                            var start = 0
                            for span in omitted {
                                header.append(data[start..<span.lowerBound])
                                start = span.upperBound
                            }
                            header.append(data[start...])
                            results.store(.header(try decoder.decode(Story.self, from: header)), at: index)
                        } else {
                            let chunk = chunks[index]
                            var part = Data(capacity: chunk.bounds.count + 2)
                            part.append(91) // [
                            part.append(data[chunk.bounds])
                            part.append(93) // ]
                            switch chunk.section {
                            case .scenes:
                                results.store(.scenes(try decoder.decode([SceneBook].self, from: part)), at: index)
                            case .code:
                                decoder.userInfo[Instruction.basePC] = chunk.firstElement
                                results.store(.code(try decoder.decode([Instruction].self, from: part)), at: index)
                            }
                        }
                    } catch {
                        results.fail(error)
                        return
                    }
                }
            }
            return try results.assemble()
        }
    }

    /// Each worker has its own decoder. Writes are locked and the caller
    /// drains the results in source order only after concurrentPerform joins.
    private final class Results: @unchecked Sendable {
        enum Piece {
            case header(Story)
            case scenes([SceneBook])
            case code([Instruction])
        }
        private let lock = NSLock()
        private var next: Int
        private var parts: [Piece?]
        private var error: Error?
        private var instructionCount = 0

        init(count: Int) {
            next = count
            parts = Array(repeating: nil, count: count + 1)
        }

        func takeJob() -> Int? {
            lock.withLock {
                guard next >= 0, error == nil else { return nil }
                defer { next -= 1 }
                return next
            }
        }

        func store(_ piece: Piece, at index: Int) {
            lock.withLock {
                parts[index] = piece
                if case .code(let values) = piece { instructionCount += values.count }
            }
        }

        func fail(_ reason: Error) {
            lock.withLock { error = reason }
        }

        func assemble() throws -> Story {
            if let error { throw error }
            guard case .header(var story) = parts.removeLast(), story.flow != nil else {
                throw MediaPaths.ContentError.invalid
            }
            story.flow?.code.reserveCapacity(instructionCount)
            for i in parts.indices {
                switch parts[i] {
                case .scenes(let scenes): story.scenes.append(contentsOf: scenes)
                case .code(let code): story.flow?.code.append(contentsOf: code)
                default: throw MediaPaths.ContentError.invalid
                }
                parts[i] = nil
            }
            return story
        }
    }
}
