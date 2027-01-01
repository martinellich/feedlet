import CloudKit
import Foundation

/// Synchronizes the library with the Reader's other devices through their private iCloud database (UC-008).
///
/// `FeedStore` owns the library and its `SyncLedger`; this class only carries states between the ledger and CloudKit.
/// Without an iCloud account the sync engine stays dormant and the library works as before.
@MainActor
public final class CloudSync: LibrarySynchronizer {
    /// What CloudKit needs between two launches. Kept beside the library and rebuilt when it is lost.
    private struct EngineFile: Codable {
        var engine: CKSyncEngine.State.Serialization?
        /// CloudKit's own fields of each record by record name: with them a change updates the known version.
        var systemFields: [String: Data] = [:]
    }

    private enum RecordType {
        static let subscription = "Subscription"
        static let article = "ArticleState"
    }

    private static let zoneID = CKRecordZone.ID(zoneName: "Library")
    /// The most records CloudKit takes in one request.
    private static let batchSize = 250

    private let store: FeedStore
    private let fileURL: URL
    private var file: EngineFile
    private var engine: CKSyncEngine?

    public static var defaultFileURL: URL {
        FeedStore.defaultFileURL.deletingLastPathComponent().appending(path: "sync.plist")
    }

    /// Starts synchronizing. Uses the app's iCloud container, so the app must carry the iCloud entitlement.
    public init(store: FeedStore, fileURL: URL = CloudSync.defaultFileURL) {
        self.store = store
        self.fileURL = fileURL
        file = (try? Data(contentsOf: fileURL))
            .flatMap { try? PropertyListDecoder().decode(EngineFile.self, from: $0) } ?? EngineFile()
        engine = CKSyncEngine(CKSyncEngine.Configuration(
            database: CKContainer.default().privateCloudDatabase,
            stateSerialization: file.engine,
            delegate: self
        ))
        store.synchronizer = self
        ledgerChanged()
    }

    // MARK: - LibrarySynchronizer

    /// Tells the engine what the ledger has to send; the engine schedules the request itself.
    // UC-008 BR-001: subscriptions, read states, and stars are sent; articles and feed details stay on the device.
    func ledgerChanged() {
        guard let engine else { return }
        let known = Set(engine.state.pendingRecordZoneChanges)
        let changes = store.ledger.unsent.map { CKSyncEngine.PendingRecordZoneChange.saveRecord(Self.recordID($0)) }
            + store.ledger.undeleted.map { .deleteRecord(Self.recordID($0)) }
        let new = changes.filter { !known.contains($0) }
        if !new.isEmpty { engine.state.add(pendingRecordZoneChanges: new) }
    }

    // UC-008 BR-006: a refresh, which also follows a start of the app, asks for changes at once.
    func refreshRequested() {
        guard let engine else { return }
        // Without a network or an account there is nothing to fetch; the engine tries again by itself.
        Task { try? await engine.fetchChanges() }
    }

    // MARK: - Events

    private func saveFile() {
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            try encoder.encode(file).write(to: fileURL, options: .atomic)
        } catch {
            print("Failed to save sync state: \(error)")
        }
    }

    private func accountChanged(_ change: CKSyncEngine.Event.AccountChange.ChangeType) {
        switch change {
        case .signIn:
            // UC-008 BR-004: the library of this device joins the one in iCloud.
            file.systemFields = [:]
            store.updateLedger { $0.markAllUnsent() }
            createZone()
        case .signOut:
            file.systemFields = [:]
            store.forgetAccount()
        case .switchAccounts:
            file.systemFields = [:]
            store.forgetAccount()
            createZone()
        @unknown default:
            break
        }
    }

    private func createZone() {
        engine?.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: Self.zoneID))])
        ledgerChanged()
    }

    /// The zone is missing in iCloud: create it and send the whole library.
    private func rebuildZone() {
        file.systemFields = [:]
        store.updateLedger { $0.markAllUnsent() }
        createZone()
    }

    private func fetched(_ changes: CKSyncEngine.Event.FetchedRecordZoneChanges) {
        var states: [String: SyncState] = [:]
        for modification in changes.modifications {
            let record = modification.record
            guard let state = Self.state(of: record) else { continue }
            let name = record.recordID.recordName
            states[name] = state
            file.systemFields[name] = Self.systemFields(of: record)
        }
        let deleted = changes.deletions.map(\.recordID.recordName)
        for name in deleted { file.systemFields[name] = nil }
        guard !states.isEmpty || !deleted.isEmpty else { return }
        store.apply(states, deleted: deleted)
        ledgerChanged()
    }

    private func sent(_ changes: CKSyncEngine.Event.SentRecordZoneChanges) {
        var conflicts: [String: SyncState] = [:]
        var zoneIsMissing = false

        for record in changes.savedRecords {
            file.systemFields[record.recordID.recordName] = Self.systemFields(of: record)
        }
        for failure in changes.failedRecordSaves {
            let name = failure.record.recordID.recordName
            switch failure.error.code {
            case .serverRecordChanged:
                // Another device was faster: join both states (UC-008 BR-002) and send again if needed.
                guard let server = failure.error.serverRecord, let state = Self.state(of: server) else { continue }
                file.systemFields[name] = Self.systemFields(of: server)
                conflicts[name] = state
            case .zoneNotFound, .userDeletedZone:
                zoneIsMissing = true
            case .unknownItem:
                // Deleted in iCloud in the meantime: send it as a new record.
                file.systemFields[name] = nil
            default:
                // The engine repeats what failed for a passing reason; the rest is sent at the next start.
                print("Failed to send \(name): \(failure.error)")
            }
        }

        store.updateLedger { ledger in
            for record in changes.savedRecords {
                guard let state = Self.state(of: record) else { continue }
                ledger.sent(state, named: record.recordID.recordName)
            }
            for id in changes.deletedRecordIDs { ledger.deleted(id.recordName) }
            for (id, error) in changes.failedRecordDeletes where [.unknownItem, .zoneNotFound].contains(error.code) {
                ledger.deleted(id.recordName)
            }
        }
        for id in changes.deletedRecordIDs { file.systemFields[id.recordName] = nil }
        if !conflicts.isEmpty { store.apply(conflicts) }

        if zoneIsMissing {
            rebuildZone()
            return
        }
        // Send again what changed while it was being sent, what won a conflict, and what is a new record now. Other
        // failures are left to the engine, so a lasting one (iCloud is full) is not repeated without end.
        let again = changes.savedRecords.map(\.recordID.recordName) + conflicts.keys
            + changes.failedRecordSaves.filter { $0.error.code == .unknownItem }.map(\.record.recordID.recordName)
        let pending = again.filter(store.ledger.unsent.contains)
            .map { CKSyncEngine.PendingRecordZoneChange.saveRecord(Self.recordID($0)) }
        if !pending.isEmpty { engine?.state.add(pendingRecordZoneChanges: pending) }
    }

    // MARK: - Records

    private static func recordID(_ name: String) -> CKRecord.ID {
        CKRecord.ID(recordName: name, zoneID: zoneID)
    }

    // The schema below is permanent once it is deployed to production: fields can be added, never changed.
    // Addresses and titles are encrypted, so that only the Reader's devices can read them.
    nonisolated private static func record(_ state: SyncState, id: CKRecord.ID, systemFields: Data?) -> CKRecord {
        let type = switch state {
        case .subscription: RecordType.subscription
        case .article: RecordType.article
        }
        let record = systemFields.flatMap(Self.record(fromSystemFields:)) ?? CKRecord(recordType: type, recordID: id)
        switch state {
        case .subscription(let state):
            record.encryptedValues["url"] = state.url.absoluteString
            record.encryptedValues["title"] = state.title
            record.encryptedValues["siteURL"] = state.siteURL?.absoluteString
            record["isSubscribed"] = state.isSubscribed ? Int64(1) : Int64(0)
            record["changed"] = state.changed
        case .article(let state):
            record.encryptedValues["feedURL"] = state.feedURL.absoluteString
            record["isRead"] = state.isRead ? Int64(1) : Int64(0)
            record["readChanged"] = state.readChanged
            record["isStarred"] = state.isStarred ? Int64(1) : Int64(0)
            record["starredChanged"] = state.starredChanged
        }
        return record
    }

    private static func state(of record: CKRecord) -> SyncState? {
        func url(_ key: String) -> URL? {
            (record.encryptedValues[key] as String?).flatMap { URL(string: $0) }
        }
        switch record.recordType {
        case RecordType.subscription:
            guard let address = url("url"), let changed = record["changed"] as Int64? else { return nil }
            return .subscription(SubscriptionState(
                url: address,
                title: record.encryptedValues["title"] as String? ?? address.host() ?? address.absoluteString,
                siteURL: url("siteURL"),
                isSubscribed: record["isSubscribed"] as Int64? != 0,
                changed: changed
            ))
        case RecordType.article:
            guard let feedURL = url("feedURL") else { return nil }
            return .article(ArticleState(
                feedURL: feedURL,
                isRead: record["isRead"] as Int64? == 1,
                readChanged: record["readChanged"] as Int64? ?? 0,
                isStarred: record["isStarred"] as Int64? == 1,
                starredChanged: record["starredChanged"] as Int64? ?? 0
            ))
        default:
            return nil
        }
    }

    private static func systemFields(of record: CKRecord) -> Data {
        let archiver = NSKeyedArchiver(requiringSecureCoding: true)
        record.encodeSystemFields(with: archiver)
        archiver.finishEncoding()
        return archiver.encodedData
    }

    nonisolated private static func record(fromSystemFields data: Data) -> CKRecord? {
        guard let unarchiver = try? NSKeyedUnarchiver(forReadingFrom: data) else { return nil }
        unarchiver.requiresSecureCoding = true
        defer { unarchiver.finishDecoding() }
        return CKRecord(coder: unarchiver)
    }
}

// MARK: - CKSyncEngineDelegate

extension CloudSync: CKSyncEngineDelegate {
    public func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        switch event {
        case .stateUpdate(let update):
            // The engine's state says which changes were received, so it is kept only once they are saved with the
            // library. Otherwise they are fetched again at the next start.
            guard store.saveIfNeeded() else { return }
            file.engine = update.stateSerialization
            saveFile()
        case .accountChange(let change):
            accountChanged(change.changeType)
        case .fetchedDatabaseChanges(let changes):
            for deletion in changes.deletions where deletion.zoneID == Self.zoneID {
                file.systemFields = [:]
                // The Reader deleted the data in iCloud: the library here stays, and the next change sends it anew.
                // After a reset of the encrypted data the devices are expected to send it again at once.
                if deletion.reason == .encryptedDataReset { rebuildZone() }
            }
        case .fetchedRecordZoneChanges(let changes):
            fetched(changes)
        case .sentRecordZoneChanges(let changes):
            sent(changes)
        default:
            break
        }
    }

    public func nextRecordZoneChangeBatch(
        _ context: CKSyncEngine.SendChangesContext, syncEngine: CKSyncEngine
    ) async -> CKSyncEngine.RecordZoneChangeBatch? {
        let scope = context.options.scope
        var changes: [CKSyncEngine.PendingRecordZoneChange] = []
        var states: [CKRecord.ID: (state: SyncState, systemFields: Data?)] = [:]
        var outdated: [CKSyncEngine.PendingRecordZoneChange] = []
        for change in syncEngine.state.pendingRecordZoneChanges where scope.contains(change) {
            guard changes.count < Self.batchSize else { break }
            if case .saveRecord(let id) = change {
                guard let state = store.ledger[id.recordName] else {
                    // The article left the library before its state was sent.
                    outdated.append(change)
                    continue
                }
                states[id] = (state, file.systemFields[id.recordName])
            }
            changes.append(change)
        }
        if !outdated.isEmpty { syncEngine.state.remove(pendingRecordZoneChanges: outdated) }
        guard !changes.isEmpty else { return nil }
        return await CKSyncEngine.RecordZoneChangeBatch(pendingChanges: changes) { [states] id in
            states[id].map { Self.record($0.state, id: id, systemFields: $0.systemFields) }
        }
    }
}
