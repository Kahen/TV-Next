import Foundation
import XCTest
@testable import TVNext

final class NativeEpisodeOrderTests: XCTestCase {
    func testIndependentModesSurviveReopenWithoutLeakingToOtherTitles() throws {
        let suite = "episode-order-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let source = "https://example.invalid/owned?fixture=private"
        let first = try XCTUnwrap(NativePlaybackSpeedTitle(subscription: source, site: "owned", title: "private-title"))
        let other = try XCTUnwrap(NativePlaybackSpeedTitle(subscription: source, site: "another", title: "private-title"))
        let store = NativeEpisodeOrderStore(defaults: defaults)
        store.save(NativeEpisodeOrder(reverseList: true, reversePlayback: true), for: first)

        let reopened = NativeEpisodeOrderStore(defaults: defaults)
        XCTAssertEqual(reopened.order(for: first), NativeEpisodeOrder(reverseList: true, reversePlayback: true))
        XCTAssertEqual(reopened.order(for: other), NativeEpisodeOrder())
        XCTAssertEqual(reopened.order(for: nil), NativeEpisodeOrder())
        reopened.save(NativeEpisodeOrder(reverseList: false, reversePlayback: true), for: first)
        XCTAssertEqual(store.order(for: first), NativeEpisodeOrder(reverseList: false, reversePlayback: true))
        let data = try XCTUnwrap(defaults.data(forKey: NativeEpisodeOrderStore.storageKey))
        let stored = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertFalse(stored.contains(source))
        XCTAssertFalse(stored.contains("private-title"))
        store.save(NativeEpisodeOrder(), for: first)
        XCTAssertNil(defaults.object(forKey: NativeEpisodeOrderStore.storageKey))
    }

    func testBoundsAndMalformedStorage() throws {
        let suite = "episode-order-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = NativeEpisodeOrderStore(defaults: defaults)
        let titles = try (0...100).map { index in
            try XCTUnwrap(NativePlaybackSpeedTitle(subscription: "owned", site: "local", title: String(index)))
        }
        for title in titles { store.save(NativeEpisodeOrder(reverseList: true), for: title) }
        XCTAssertEqual(store.order(for: titles[0]), NativeEpisodeOrder())
        XCTAssertTrue(store.order(for: titles[100]).reverseList)
        defaults.set(Data(repeating: 42, count: 32_001), forKey: NativeEpisodeOrderStore.storageKey)
        XCTAssertEqual(store.order(for: titles[100]), NativeEpisodeOrder())
        defaults.set(Data("not JSON".utf8), forKey: NativeEpisodeOrderStore.storageKey)
        XCTAssertEqual(store.order(for: titles[100]), NativeEpisodeOrder())
    }

    func testRemembersUniquePlayableLineDespiteReorderingButNeverGuesses() throws {
        func line(_ name: String, playable: Bool = true) -> NativeMediaDetail.Line {
            NativeMediaDetail.Line(name: name, episodes: [.init(name: "Episode", playable: playable)])
        }
        let main = line("Primary"), alternate = line("Owned Alternate")
        let digest = try XCTUnwrap(NativeSubscriptionLineMemory.rememberedDigest(lines: [main, alternate], index: 1))
        XCTAssertEqual(digest.utf8.count, 64)
        XCTAssertFalse(digest.contains("Owned"))
        XCTAssertEqual(NativeSubscriptionLineMemory.restoredLine(lines: [alternate, main], digest: digest), 0)
        XCTAssertNil(NativeSubscriptionLineMemory.restoredLine(lines: [main, line("Other")], digest: digest))
        XCTAssertNil(NativeSubscriptionLineMemory.restoredLine(lines: [alternate, line(alternate.name, playable: false)], digest: digest))
        XCTAssertNil(NativeSubscriptionLineMemory.restoredLine(lines: [main, line(alternate.name, playable: false)], digest: digest))
        XCTAssertNil(NativeSubscriptionLineMemory.rememberedDigest(lines: [main, line("   ")], index: 1))
    }

    func testLinePreferenceRoundTripsIndependentlyOfOrderSwitches() throws {
        let suite = "episode-line-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let title = try XCTUnwrap(NativePlaybackSpeedTitle(subscription: "fixture", site: "site", title: "title"))
        let store = NativeEpisodeOrderStore(defaults: defaults)
        let digest = String(repeating: "a", count: 64)
        store.save(NativeEpisodeOrder(reversePlayback: true, lastLineDigest: digest), for: title)
        var state = NativeEpisodeOrderStore(defaults: defaults).order(for: title)
        XCTAssertEqual(state.lastLineDigest, digest)
        state.lastLineDigest = nil
        store.save(state, for: title)
        XCTAssertTrue(store.order(for: title).reversePlayback)
        XCTAssertNil(store.order(for: title).lastLineDigest)
    }
}
