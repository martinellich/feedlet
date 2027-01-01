import Foundation
import FeedletKit
import SwiftUI
import Testing
import ViewInspector

/// UC-008 Synchronize Library, as far as the app's main window takes part in it. The rules of the synchronization
/// are tested in `FeedletKitTests` (`SyncLedgerTests`).
@MainActor
@Suite("UC-008 Synchronize Library", .serialized)
struct UC008SynchronizeLibraryTest {

    @Test("A3: the displayed article list of a feed unsubscribed on another device gives way to Unread")
    func listOfFeedUnsubscribedElsewhereGivesWayToUnread() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "UC008-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let libraryURL = dir.appending(path: "library.json")
        let alpha = Feed(title: "Alpha", url: URL(string: "https://alpha.example/feed.xml")!)
        let beta = Feed(title: "Beta", url: URL(string: "https://beta.example/feed.xml")!)
        try JSONEncoder().encode(["feeds": [alpha, beta], "articles": []]).write(to: libraryURL)
        let store = FeedStore(fileURL: libraryURL)
        try #require(store.feeds.map(\.title) == ["Alpha", "Beta"])

        let view = ContentView()
        try await ViewHosting.host(view.environment(store).frame(width: 1000, height: 600)) {
            try await view.inspection.inspect { view in
                try view.actualView().environment(store).inspect().find(SidebarView.self).actualView()
                    .selection = .feed(alpha.id)
            }
            try await Task.sleep(for: .milliseconds(100))
            #expect(try await displayedList(of: view, store: store) == .feed(alpha.id))

            // Step 1: the feed leaves the store without the sidebar's Unsubscribe entry, as a synchronized change does.
            try store.removeFeed(id: alpha.id)
            try await Task.sleep(for: .milliseconds(100))

            // Step 2: Unread is displayed instead.
            #expect(try await displayedList(of: view, store: store) == .unread)
        }
    }

    /// The list the main window displays.
    private func displayedList(of view: ContentView, store: FeedStore) async throws -> SidebarItem? {
        let box = SelectionBox()
        try await view.inspection.inspect { view in
            box.value = try view.actualView().environment(store).inspect()
                .find(ArticleListView.self).actualView().sidebarSelection
        }
        return box.value
    }
}

private final class SelectionBox: @unchecked Sendable {
    var value: SidebarItem?
}
