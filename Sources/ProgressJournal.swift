import Foundation

/// One journal per loaded profile. The serial checkpoint queue owns the
/// pending writes even while a previous error is returning to the main actor.
final class ProgressJournal: @unchecked Sendable {
    let profile: MediaPaths
    private let queue: DispatchQueue
    private var pending = [SaveBank.ReadMark]()
    private var readFailed = false
    private var choices: Set<String>?

    // Writer queue only. An onError already enqueued on the main actor may lose
    // its reason before it gets a turn. Keep a combined callback until every
    // failed component has been resolved or replaced by a newer notification.
    private enum Failure: Hashable { case checkpoint(Int), selections, readMarks }
    private final class Warning {
        var remaining: Int
        let task: Task<Void, Never>
        init(count:Int, callback:@escaping @MainActor @Sendable ()->Void) {
            remaining=count
            task=Task { @MainActor in
                guard !Task.isCancelled else { return }
                callback()
            }
        }
    }
    private var scheduled = [Failure: Warning]()

    private func resolved(_ key: Failure) {
        guard !scheduled.isEmpty, let report=scheduled.removeValue(forKey:key) else { return }
        report.remaining -= 1
        if report.remaining == 0 { report.task.cancel() }
    }

    private func report(_ failures:[Failure], _ onError:@escaping @MainActor @Sendable ()->Void) {
        guard !failures.isEmpty else { return }
        for key in failures { resolved(key) }
        let warning=Warning(count:failures.count,callback:onError)
        for key in failures { scheduled[key]=warning }
    }

    /// Only ordinary, not-yet-started writes can be superseded. The final
    /// ticket stays at its original queue position, after its own read marks.
    /// Removing a payload releases its rollback trail before the queue drains.
    private final class Ticket: @unchecked Sendable {
        var value: Bookmark?
        init(_ value: Bookmark) { self.value = value }
    }
    private let ticketLock = NSLock()
    // The first ticket is reserved until consumed. Preserve at most one
    // following ordinary ticket for the same target. A continuously busy
    // reader can never keep cancelling the one about to start forever.
    private var leading: [Int:Ticket] = [:]
    private var waiting: [Int:Ticket] = [:]

    // Writer queue only. Keep just the newest failed snapshot per destination.
    private var failedWrites: [Int:Bookmark] = [:]
    // Only numbered replay writes can collide with the manual slot list.
    // Capture the surviving card once after an atomic write fails. Never
    // promote an intervening import to the baseline of a later retry.
    private enum RetryBase { case empty, existing(Bookmark), unreadable }
    private var retryBase: [Int:RetryBase] = [:]

    private func rememberBase(_ slot:Int, bank:SaveBank) {
        guard slot > 0, retryBase[slot] == nil else { return }
        if !bank.occupied(slot) { retryBase[slot] = .empty }
        else if let item=bank.read(slot) { retryBase[slot] = .existing(item.shortRecord) }
        else { retryBase[slot] = .unreadable }
    }

    private func checkRetry(_ slot:Int, bank:SaveBank) throws {
        guard slot > 0, failedWrites[slot] != nil else { return }
        switch retryBase[slot] {
        case .empty: try Self.checkCard(slot,bank:bank,expected:nil)
        case .existing(let card): try Self.checkCard(slot,bank:bank,expected:card)
        case .unreadable, nil: throw ReaderError.outdated
        }
    }

    private func finishWrite(_ slot:Int) {
        failedWrites[slot]=nil
        retryBase[slot]=nil
        resolved(.checkpoint(slot))
    }
    private var liveStamp: (id:UUID, time:Date)?

    private func commit(_ record: Bookmark, to id:Int) throws {
        let bank=SaveBank(profile:profile)
        if id==0, let stamp=liveStamp, record.checkpoint==stamp.id, record.timestamp==stamp.time,
           failedWrites[id]==nil, bank.occupied(id) { return }
        do {
            try checkRetry(id,bank:bank)
            try bank.store(record, at:id)
            finishWrite(id)
            if id==0 { liveStamp=record.checkpoint.map { ($0,record.timestamp) } }
        } catch {
            rememberBase(id,bank:bank)
            failedWrites[id]=record
            throw error
        }
    }

    static func checkCard(_ slot:Int, bank:SaveBank, expected:Bookmark?) throws {
        guard slot > 0 else { return }
        if bank.occupied(slot) {
            guard let expected, let actual=bank.read(slot),
                  SaveBank.sameCard(actual,expected) else { throw ReaderError.outdated }
        } else if expected != nil {
            throw ReaderError.outdated
        }
    }

    /// A pending card owns the row on screen, but the disk should still
    /// contain its predecessor. Check both before allowing any mutation.
    private func checkEdit(_ slot:Int, bank:SaveBank, expected:Bookmark?) throws {
        if let pending=failedWrites[slot] {
            guard let expected, SaveBank.sameCard(pending,expected) else { throw ReaderError.outdated }
            try checkRetry(slot,bank:bank)
        } else {
            try Self.checkCard(slot,bank:bank,expected:expected)
        }
    }

    /// A manual action must not race the last queued replay write. Failed
    /// checkpoints are abandoned only after the replacement succeeds.
    func replaceManual(_ record:Bookmark, at slot:Int, known:Bool, expected:Bookmark? = nil) throws {
        try queue.sync { try replaceOnWriter(record,at:slot,known:known,expected:expected) }
    }

    private func replaceOnWriter(_ record:Bookmark, at slot:Int, known:Bool, expected:Bookmark?) throws {
        let bank=SaveBank(profile:profile)
        if slot > 0 {
            guard known == (expected != nil) else { throw ReaderError.outdated }
            try checkEdit(slot,bank:bank,expected:expected)
        } else if bank.occupied(slot) && (!known || bank.read(slot)==nil) { throw ReaderError.outdated }
        try bank.store(record,at:slot)
        finishWrite(slot)
    }

    /// A replay card's summary becomes visible before its write completes.
    /// Never load a stale, older page behind that summary.
    func readSlot(_ slot:Int) -> Bookmark? {
        queue.sync { failedWrites[slot] ?? SaveBank(profile:profile).read(slot) }
    }

    /// Queue the read on this writer. A later forced write may not
    /// supersede either of the two ordinary checkpoints ahead of it.
    func requestSlot(_ slot: Int, deliver: @escaping @MainActor @Sendable (Bookmark?) -> Void) {
        ticketLock.lock()
        defer { ticketLock.unlock() }
        leading[slot] = nil
        waiting[slot] = nil
        queue.async { [self] in
            let value = failedWrites[slot] ?? SaveBank(profile: profile).read(slot)
            Task { @MainActor in deliver(value) }
        }
    }

    /// An on-screen directory route can end at the title with no ReaderCore.
    /// This replacement supersedes its earlier checkpoint even on failure.
    func restoreLive(_ record:Bookmark) throws {
        try queue.sync { try commit(record,to:0) }
    }

    func renameSlot(_ slot:Int, to label:String) throws -> Bookmark {
        try renameSlot(slot,matching:{ _ in true }) { try $0.rename(slot,label:label) }
    }

    func renameSlot(_ slot:Int, matching:(Bookmark) -> Bool,
                    change:(SaveBank) throws -> Bookmark) throws -> Bookmark {
        try queue.sync { try renameOnWriter(slot,matching:matching,change:change) }
    }

    private func renameOnWriter(_ slot:Int, matching:(Bookmark) -> Bool,
                                change:(SaveBank) throws -> Bookmark) throws -> Bookmark {
        if let pending=failedWrites[slot] {
            guard matching(pending) else { throw ReaderError.outdated }
            try commit(pending,to:slot)
        }
        return try change(SaveBank(profile:profile))
    }

    // The existing synchronous entry points and the UI share the same
    // writer-only compare-and-replace implementation. Never sync this queue
    // while executing an item already submitted to it.
    enum ManualChange: Sendable {
        case save(Bookmark)
        case rename(String)
    }
    struct ManualReceipt: Sendable {
        let record: Bookmark
        let markerSaved: Bool
    }

    func enqueueManual(_ change:ManualChange, at slot:Int, expected:Bookmark?,
                       reply:@escaping @MainActor @Sendable (ManualReceipt?) -> Void) {
        queue.async { [self] in
            let receipt:ManualReceipt?
            do {
                switch change {
                case .save(let record):
                    try replaceOnWriter(record,at:slot,known:expected != nil,expected:expected)
                    let marked=(try? SaveBank(profile:profile).markManual(slot)) != nil
                    receipt=ManualReceipt(record:record,markerSaved:marked)
                case .rename(let label):
                    guard let expected else { throw ReaderError.outdated }
                    let item=try renameOnWriter(slot,matching:{ SaveBank.sameCard($0,expected) }) {
                        try $0.rename(slot,label:label,matching:expected)
                    }
                    receipt=ManualReceipt(record:item,markerSaved:true)
                }
            } catch { receipt=nil }
            // FIFO across replies, including two saves completed before the
            // first main-actor delivery.
            DispatchQueue.main.async { reply(receipt) }
        }
    }

    func eraseSlot(_ slot:Int, expected:Bookmark? = nil) throws {
        try queue.sync {
            let bank=SaveBank(profile:profile)
            if slot > 0 {
                guard let expected else { throw ReaderError.outdated }
                try checkEdit(slot,bank:bank,expected:expected)
            }
            if failedWrites[slot]==nil || bank.occupied(slot) { try bank.erase(slot) }
            finishWrite(slot)
            if slot==0 { liveStamp=nil }
        }
    }


    init(profile: MediaPaths, queue: DispatchQueue) {
        self.profile = profile
        self.queue = queue
    }

    /// Gallery changes can be made before opening a save. They share the
    /// checkpoint queue and never write or replace any game checkpoint.
    func storeSelections(_ values: Set<String>, onError: @escaping @MainActor @Sendable () -> Void) {
        queue.async { [self] in
            // Newer snapshots replace earlier errors, including an explicit
            // reset. Never union them with the append-only read history.
            self.choices = values
            do { try persistSelections() }
            catch { report([.selections],onError) }
        }
    }

    private func persistSelections() throws {
        guard let value=choices else { return }
        try profile.write(value,to:"selections")
        choices=nil
        resolved(.selections)
    }

    private func persistReads(compact:Bool=false) throws {
        guard compact || readFailed || !pending.isEmpty else { return }
        do {
            try SaveBank(profile:profile).storeReadMarks(&pending,compact:compact)
            readFailed=false
            resolved(.readMarks)
        } catch {
            readFailed=true
            throw error
        }
    }

    func displayed(_ mark:SaveBank.ReadMark, onError:@escaping @MainActor @Sendable () -> Void) {
        queue.async { [self] in
            pending.append(mark)
            let notified=readFailed
            do { try persistReads() }
            catch { if !notified { report([.readMarks],onError) } }
        }
    }

    /// Normal reading never blocks the main actor. At a profile boundary we
    /// must not abandon uncommitted marks or switch queues under a retry.
    func synchronizeReads() throws {
        try queue.sync {
            var failure:Error?
            for slot in failedWrites.keys.sorted() {
                guard let record=failedWrites[slot] else { continue }
                do { try commit(record,to:slot) } catch { failure=error }
            }
            do { try persistSelections() } catch { failure=error }
            do { try persistReads(compact:true) } catch { failure=error }
            if let failure { throw failure }
        }
    }

    func submit(_ record: Bookmark, destination:Int=0, choices: Set<String>?, force:Bool,
                onError: @escaping @MainActor @Sendable () -> Void) {
        let ticket=Ticket(record)
        ticketLock.lock()
        // Explicit writes and selection witnesses cannot be invalidated.
        // A newer write for the same target replaces a stale ordinary one.
        waiting.removeValue(forKey:destination)?.value=nil
        if force || choices != nil {
            leading.removeValue(forKey:destination)?.value=nil
        } else if leading[destination]==nil {
            leading[destination]=ticket
        } else {
            waiting[destination]=ticket
        }
        ticketLock.unlock()
        queue.async { [self] in
            ticketLock.lock()
            if leading[destination] === ticket {
                leading[destination]=waiting.removeValue(forKey:destination)
            }
            let value=ticket.value
            ticket.value=nil
            ticketLock.unlock()
            guard let value else { return }
            if let choices { self.choices = choices }
            var failures=[Failure]()
            do { try commit(value,to:destination) } catch { failures.append(.checkpoint(destination)) }
            do { try persistSelections() } catch { failures.append(.selections) }
            if !pending.isEmpty || (force && readFailed) {
                let notified=readFailed
                do { try persistReads() } catch { if !notified { failures.append(.readMarks) } }
            }
            report(failures,onError)
        }
    }
}
