import CryptoKit
import Foundation

/// What the devices of a Reader tell each other about one feed address.
struct SubscriptionState: Codable, Hashable, Sendable {
    var url: URL
    var title: String
    var siteURL: URL?
    /// False once the Reader unsubscribed: the record stays, so a device that was offline learns about it.
    var isSubscribed: Bool
    /// Milliseconds since 1970; 0 for a state from before the library was synchronized.
    var changed: Int64
}

/// What the devices of a Reader tell each other about one article. The article itself is not sent: every device
/// loads it from its feed.
struct ArticleState: Codable, Hashable, Sendable {
    var feedURL: URL
    var isRead: Bool
    var readChanged: Int64
    var isStarred: Bool
    var starredChanged: Int64
}

/// A state as it travels through iCloud, under the same name on every device.
enum SyncState: Hashable, Sendable {
    case subscription(SubscriptionState)
    case article(ArticleState)

    // UC-008 BR-003: feeds and articles have random ids on each device, so the shared name is made of the feed
    // address and the article's identity within its feed (UC-003 BR-004). Hashed: record names are short ASCII.
    static func name(feed url: URL) -> String {
        "feed-" + hash(url.absoluteString)
    }

    static func name(article key: String, feed url: URL) -> String {
        "article-" + hash(url.absoluteString + "\n" + key)
    }

    private static func hash(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

/// The library's record of what is synchronized: the last known state of every subscription and article by its
/// shared name, and which of them iCloud does not have yet. Saved as part of the library.
struct SyncLedger: Codable, Sendable {
    private(set) var subscriptions: [String: SubscriptionState] = [:]
    private(set) var articles: [String: ArticleState] = [:]
    /// Names of states that still have to be sent.
    private(set) var unsent: Set<String> = []
    /// Names of states that still have to be deleted in iCloud.
    private(set) var undeleted: Set<String> = []

    subscript(name: String) -> SyncState? {
        if let state = subscriptions[name] { return .subscription(state) }
        if let state = articles[name] { return .article(state) }
        return nil
    }

    // MARK: - Changes on this device

    /// Records the library as it is, with states older than any change the Reader makes from now on.
    // UC-008 BR-004: libraries that meet for the first time are joined.
    mutating func adopt(feeds: [Feed], articles: [Article]) {
        self = SyncLedger()
        let urls = Dictionary(feeds.map { ($0.id, $0.url) }, uniquingKeysWith: { first, _ in first })
        for feed in feeds {
            let name = SyncState.name(feed: feed.url)
            subscriptions[name] = SubscriptionState(
                url: feed.url, title: feed.title, siteURL: feed.siteURL, isSubscribed: true, changed: 0
            )
            unsent.insert(name)
        }
        for article in articles where article.isRead || article.isStarred {
            guard let url = urls[article.feedID] else { continue }
            let name = SyncState.name(article: article.key, feed: url)
            self.articles[name] = ArticleState(
                feedURL: url, isRead: article.isRead, readChanged: 0, isStarred: article.isStarred, starredChanged: 0
            )
            unsent.insert(name)
        }
    }

    mutating func subscribed(to feed: Feed) {
        setSubscription(feed, isSubscribed: true)
    }

    // UC-008 BR-005: the unsubscribe is kept, so it reaches devices that are offline now.
    mutating func unsubscribed(from feed: Feed) {
        setSubscription(feed, isSubscribed: false)
        removeArticles(ofFeed: feed.url)
    }

    private mutating func setSubscription(_ feed: Feed, isSubscribed: Bool) {
        let name = SyncState.name(feed: feed.url)
        subscriptions[name] = SubscriptionState(
            url: feed.url, title: feed.title, siteURL: feed.siteURL, isSubscribed: isSubscribed,
            changed: Self.timestamp(after: subscriptions[name]?.changed)
        )
        unsent.insert(name)
    }

    mutating func read(_ article: Article, ofFeed url: URL) {
        change(article, ofFeed: url) { state in
            state.isRead = article.isRead
            state.readChanged = Self.timestamp(after: state.readChanged)
        }
    }

    mutating func starred(_ article: Article, ofFeed url: URL) {
        change(article, ofFeed: url) { state in
            state.isStarred = article.isStarred
            state.starredChanged = Self.timestamp(after: state.starredChanged)
        }
    }

    private mutating func change(_ article: Article, ofFeed url: URL, _ body: (inout ArticleState) -> Void) {
        let name = SyncState.name(article: article.key, feed: url)
        var state = articles[name] ?? ArticleState(
            feedURL: url, isRead: article.isRead, readChanged: 0, isStarred: article.isStarred, starredChanged: 0
        )
        body(&state)
        articles[name] = state
        unsent.insert(name)
        undeleted.remove(name)
    }

    /// Forgets articles that left the library, here and in iCloud.
    mutating func removeArticles(named names: some Sequence<String>) {
        for name in names where articles.removeValue(forKey: name) != nil {
            unsent.remove(name)
            undeleted.insert(name)
        }
    }

    private mutating func removeArticles(ofFeed url: URL) {
        removeArticles(named: articles.filter { $0.value.feedURL == url }.map(\.key))
    }

    /// Now, but always later than the state the change replaces, also when another device's clock is ahead.
    private static func timestamp(after previous: Int64?) -> Int64 {
        max(Int64(Date.now.timeIntervalSince1970 * 1000), (previous ?? 0) + 1)
    }

    // MARK: - Changes from other devices

    /// Joins a state from iCloud with the one known here. A state that is newer here stays and is sent again.
    // UC-008 BR-002: the latest change wins, separately for subscription, read, and starred; of two states from the
    // same moment the one that is subscribed, read, or starred wins.
    mutating func merge(_ remote: SyncState, named name: String) {
        undeleted.remove(name)
        let merged: SyncState
        switch remote {
        case .subscription(let remote):
            var state = remote
            if let local = subscriptions[name],
               (local.changed, local.isSubscribed ? 1 : 0) > (remote.changed, remote.isSubscribed ? 1 : 0) {
                state = local
            }
            subscriptions[name] = state
            if !state.isSubscribed { removeArticles(ofFeed: state.url) }
            merged = .subscription(state)
        case .article(let remote):
            var state = remote
            if let local = articles[name] {
                if (local.readChanged, local.isRead ? 1 : 0) > (remote.readChanged, remote.isRead ? 1 : 0) {
                    state.isRead = local.isRead
                    state.readChanged = local.readChanged
                }
                if (local.starredChanged, local.isStarred ? 1 : 0) > (remote.starredChanged, remote.isStarred ? 1 : 0) {
                    state.isStarred = local.isStarred
                    state.starredChanged = local.starredChanged
                }
            }
            articles[name] = state
            merged = .article(state)
        }
        if merged == remote { unsent.remove(name) } else { unsent.insert(name) }
    }

    /// A state was deleted in iCloud because its article left the library of another device. The article here keeps
    /// its state; a change that was not sent yet is sent.
    mutating func deletedRemotely(_ name: String) {
        undeleted.remove(name)
        if !unsent.contains(name) { articles[name] = nil }
    }

    // MARK: - Sending

    /// iCloud has `state` now. A change made while it was being sent stays unsent.
    mutating func sent(_ state: SyncState, named name: String) {
        if self[name] == state { unsent.remove(name) }
    }

    mutating func deleted(_ name: String) {
        undeleted.remove(name)
    }

    /// iCloud holds none of the states (new account, or its data was deleted): everything has to be sent.
    mutating func markAllUnsent() {
        unsent = Set(subscriptions.keys).union(articles.keys)
        undeleted = []
    }
}
