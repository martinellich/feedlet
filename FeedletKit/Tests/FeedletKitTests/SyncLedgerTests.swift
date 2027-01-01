import Foundation
import Testing
@testable import FeedletKit

/// UC-008 Synchronize Library: several devices, each a real FeedStore with its own library file, exchange their
/// states through an in-memory iCloud. The CloudKit transport itself (CloudSync) needs a signed-in device.
@MainActor
@Suite("UC-008 Synchronize Library") struct SyncLedgerTests {
    private let feedURL = URL(string: "https://alpha.example/feed.xml")!

    @Test("Main success scenario: feed, read state, and star reach the other device")
    func changesReachOtherDevice() throws {
        let cloud = Cloud(), mac = try Device(), phone = try Device()
        try mac.subscribe(feedURL, items: ["one", "two", "three"])
        mac.store.setRead(true, articleID: try mac.article("one").id)
        mac.store.toggleStar(try mac.article("two").id)

        cloud.sync(mac)
        cloud.sync(phone)

        #expect(phone.store.feeds.map(\.url) == [feedURL])
        // BR-001, BR-007: the articles come from the feed and take the states that are already there.
        #expect(phone.store.articles.isEmpty)
        try phone.load(feedURL, items: ["one", "two", "three"])
        #expect(try phone.article("one").isRead && !phone.article("one").isStarred)
        #expect(try phone.article("two").isStarred && !phone.article("two").isRead)
        #expect(try !phone.article("three").isRead)

        // Steps back: unread again on the phone, for an article the Mac already holds.
        phone.store.setRead(false, articleID: try phone.article("one").id)
        cloud.sync(phone)
        cloud.sync(mac)
        #expect(try !mac.article("one").isRead)
        #expect(mac.store.ledger.unsent.isEmpty && phone.store.ledger.unsent.isEmpty)
    }

    @Test("BR-002: the latest change wins, separately for read and starred")
    func latestChangeWins() throws {
        let (cloud, mac, phone) = try pair(items: ["one"])
        // Both devices are offline: the star is set on the Mac, the read state changes on both, last on the phone.
        mac.store.toggleStar(try mac.article("one").id)
        mac.store.setRead(true, articleID: try mac.article("one").id)
        Thread.sleep(forTimeInterval: 0.01)
        phone.store.setRead(true, articleID: try phone.article("one").id)
        phone.store.setRead(false, articleID: try phone.article("one").id)

        cloud.sync(phone)
        cloud.sync(mac)
        cloud.sync(phone)

        for device in [mac, phone] {
            #expect(try !device.article("one").isRead)
            #expect(try device.article("one").isStarred)
        }
    }

    @Test("BR-003: devices that subscribed on their own share one feed")
    func sameFeedOnBothDevices() throws {
        let cloud = Cloud(), mac = try Device(), phone = try Device()
        try mac.subscribe(feedURL, items: ["one"])
        try phone.subscribe(feedURL, items: ["one"])
        mac.store.setRead(true, articleID: try mac.article("one").id)

        cloud.sync(mac)
        cloud.sync(phone)

        #expect(phone.store.feeds.count == 1)
        #expect(try phone.article("one").isRead)
    }

    @Test("BR-004: libraries from before the synchronization are joined; read and starred win")
    func existingLibrariesAreJoined() throws {
        let other = URL(string: "https://beta.example/feed.xml")!
        let cloud = Cloud()
        var mac = try Device(), phone = try Device()
        try mac.subscribe(feedURL, items: ["one", "two"])
        try phone.subscribe(feedURL, items: ["one", "two"])
        try phone.subscribe(other, items: ["three"])
        mac.store.setRead(true, articleID: try mac.article("one").id)
        phone.store.toggleStar(try phone.article("one").id)
        phone.store.setRead(true, articleID: try phone.article("two").id)
        mac = try mac.reopenedFromVersion1()
        phone = try phone.reopenedFromVersion1()

        cloud.sync(mac)
        cloud.sync(phone)
        cloud.sync(mac)

        for device in [mac, phone] {
            #expect(Set(device.store.feeds.map(\.url)) == [feedURL, other])
            #expect(try device.article("one").isRead && device.article("one").isStarred)
            #expect(try device.article("two").isRead)
        }
    }

    @Test("BR-005: a feed unsubscribed on one device leaves the others, also one that was offline and changed it")
    func unsubscribeReachesOtherDevices() throws {
        let (cloud, mac, phone) = try pair(items: ["one"])
        phone.store.toggleStar(try phone.article("one").id)
        try mac.store.removeFeed(id: mac.store.feeds[0].id)

        cloud.sync(mac)
        cloud.sync(phone)
        cloud.sync(mac)

        #expect(mac.store.feeds.isEmpty && phone.store.feeds.isEmpty)
        #expect(phone.store.articles.isEmpty)
        #expect(cloud.articleCount == 0)

        // Subscribed again, it comes back on both with unread articles.
        try phone.subscribe(feedURL, items: ["one"])
        cloud.sync(phone)
        cloud.sync(mac)
        #expect(mac.store.feeds.map(\.url) == [feedURL])
        #expect(try !phone.article("one").isStarred)
    }

    @Test("BR-008: after leaving the account the library stays and its unsubscribes are forgotten")
    func accountChangeKeepsLibrary() throws {
        let (_, mac, phone) = try pair(items: ["one"])
        mac.store.setRead(true, articleID: try mac.article("one").id)
        let removed = URL(string: "https://beta.example/feed.xml")!
        try mac.subscribe(removed, items: [])
        try mac.store.removeFeed(id: try #require(mac.store.feeds.first { $0.url == removed }).id)

        mac.store.forgetAccount()

        #expect(mac.store.feeds.map(\.url) == [feedURL])
        #expect(try mac.article("one").isRead)
        // The next account gets the library as it is, and keeps its own feeds.
        try phone.subscribe(removed, items: [])
        let next = Cloud()
        next.sync(phone)
        next.sync(mac)
        next.sync(phone)
        #expect(Set(phone.store.feeds.map(\.url)) == [feedURL, removed])
    }

    @Test("A change that was not sent survives a restart")
    func unsentChangesAreSaved() throws {
        let (cloud, mac, phone) = try pair(items: ["one"])
        mac.store.setRead(true, articleID: try mac.article("one").id)
        mac.store.save()
        let restarted = try mac.reopened()
        cloud.sync(restarted)
        cloud.sync(phone)
        #expect(try phone.article("one").isRead)
    }

    @Test("A change made while the previous one is being sent stays to be sent")
    func changeDuringSend() throws {
        let device = try Device()
        try device.subscribe(feedURL, items: ["one"])
        let id = try device.article("one").id
        device.store.setRead(true, articleID: id)
        let name = SyncState.name(article: "one", feed: feedURL)
        let sent = try #require(device.store.ledger[name])
        device.store.setRead(false, articleID: id)

        device.store.updateLedger { $0.sent(sent, named: name) }

        #expect(device.store.ledger.unsent.contains(name))
    }

    /// Two devices that hold the same feed and are synchronized.
    private func pair(items: [String]) throws -> (Cloud, Device, Device) {
        let cloud = Cloud(), mac = try Device(), phone = try Device()
        try mac.subscribe(feedURL, items: items)
        cloud.sync(mac)
        cloud.sync(phone)
        try phone.load(feedURL, items: items)
        return (cloud, mac, phone)
    }
}

/// iCloud as the devices see it: it keeps the last state saved under each name, and refuses a state that was not made
/// from the one it holds, which CloudSync answers by merging and sending again.
@MainActor
private final class Cloud {
    private var states: [String: SyncState] = [:]
    private var deleted: Set<String> = []

    var articleCount: Int {
        states.values.filter { if case .article = $0 { true } else { false } }.count
    }

    /// One exchange: the device receives everything, then sends what it still has to send.
    func sync(_ device: Device) {
        device.store.apply(states, deleted: Array(deleted))
        let ledger = device.store.ledger
        for name in ledger.unsent {
            states[name] = ledger[name]
            deleted.remove(name)
        }
        for name in ledger.undeleted {
            states[name] = nil
            deleted.insert(name)
        }
        device.store.updateLedger { updated in
            for name in ledger.unsent { updated.sent(ledger[name]!, named: name) }
            for name in ledger.undeleted { updated.deleted(name) }
        }
    }
}

@MainActor
private final class Device {
    let store: FeedStore
    private let fileURL: URL

    convenience init() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "UC008-\(UUID().uuidString)")
        try self.init(fileURL: folder.appending(path: "library.json"))
    }

    private init(fileURL: URL) throws {
        self.fileURL = fileURL
        store = FeedStore(fileURL: fileURL)
    }

    func reopened() throws -> Device { try Device(fileURL: fileURL) }

    /// The library as version 1.0 saved it: without the ledger.
    func reopenedFromVersion1() throws -> Device {
        store.save()
        var library = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: fileURL)) as? [String: Any])
        library["sync"] = nil
        try JSONSerialization.data(withJSONObject: library).write(to: fileURL)
        return try reopened()
    }

    func subscribe(_ url: URL, items: [String]) throws {
        try store.subscribe(to: url, parsed: parsed(items))
    }

    /// A refresh that finds `items` in a feed that is already subscribed.
    func load(_ url: URL, items: [String]) throws {
        let feed = try #require(store.feeds.first { $0.url == url })
        store.apply(.success(.updated(parsed(items), etag: nil, lastModified: nil)), toFeed: feed.id)
    }

    func article(_ key: String) throws -> Article {
        try #require(store.articles.first { $0.key == key })
    }

    private func parsed(_ items: [String]) -> ParsedFeed {
        var feed = ParsedFeed()
        feed.title = "Alpha"
        feed.items = items.map { key in
            var item = ParsedItem()
            item.guid = key
            item.title = key
            return item
        }
        return feed
    }
}
