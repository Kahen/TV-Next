import XCTest
@testable import TVNext

final class NativeEpisodeNavigationTests: XCTestCase {
    func testSkipsUnavailableEpisodesWithoutChangingOriginalIndex() {
        let playable = [true, false, true, false, true]
        XCTAssertEqual(NativeEpisodeNavigation.adjacent(to: 0, playable: playable, direction: 1), 2)
        XCTAssertEqual(NativeEpisodeNavigation.adjacent(to: 4, playable: playable, direction: -1), 2)
    }

    func testDoesNotWrapAtLineBoundaries() {
        let playable = [true, false, true]
        XCTAssertNil(NativeEpisodeNavigation.adjacent(to: 0, playable: playable, direction: -1))
        XCTAssertNil(NativeEpisodeNavigation.adjacent(to: 2, playable: playable, direction: 1))
    }

    func testReversePlaybackUsesOriginalIndicesAndSkipsUnavailableEpisodes() {
        let playable = [true, false, true, false, true]
        XCTAssertEqual(NativeEpisodeNavigation.adjacent(to: 4, playable: playable, direction: 1, reversed: true), 2)
        XCTAssertEqual(NativeEpisodeNavigation.adjacent(to: 0, playable: playable, direction: -1, reversed: true), 2)
        XCTAssertNil(NativeEpisodeNavigation.adjacent(to: 0, playable: playable, direction: 1, reversed: true))
        XCTAssertNil(NativeEpisodeNavigation.adjacent(to: 4, playable: playable, direction: -1, reversed: true))
        XCTAssertNil(NativeEpisodeNavigation.adjacent(to: 0, playable: playable, direction: Int.min, reversed: true))
    }

    func testPendingRelayKeepsOwnershipUntilAnotherRequestReplacesIt() {
        XCTAssertTrue(NativeEpisodeNavigation.ownsPlayback(12, current: 12))
        XCTAssertFalse(NativeEpisodeNavigation.ownsPlayback(12, current: 13))
        XCTAssertFalse(NativeEpisodeNavigation.ownsPlayback(nil, current: 12))
    }

    func testLineSwitchMatchesNameInsteadOfPositionAndIgnoresUnavailableRows() {
        XCTAssertEqual(NativeEpisodeNavigation.matchingEpisode(
            named: " 第2集 ", in: [("第2集", false), ("第1集", true), ("第2集", true)]), 2)
    }

    func testLineSwitchDeclinesAmbiguousMissingOrBlankNames() {
        XCTAssertNil(NativeEpisodeNavigation.matchingEpisode(
            named: "第2集", in: [("第2集", true), (" 第2集 ", true)]))
        XCTAssertNil(NativeEpisodeNavigation.matchingEpisode(named: "第2集", in: [("第1集", true)]))
        XCTAssertNil(NativeEpisodeNavigation.matchingEpisode(named: " ", in: [(" ", true)]))
    }

    func testFallbackSkipsAmbiguousLinesAndNeverWraps() {
        let lines = [[("E2", true)], [("E2", true), ("E2", true)], [("E1", true), ("E2", true)]]
        let next = NativeEpisodeNavigation.nextLine(after: 0, matching: "E2", in: lines)
        XCTAssertEqual(next?.line, 2)
        XCTAssertEqual(next?.episode, 1)
        XCTAssertNil(NativeEpisodeNavigation.nextLine(after: 2, matching: "E2", in: lines))
        XCTAssertNil(NativeEpisodeNavigation.nextLine(after: -1, matching: "E2", in: lines))
    }

    func testFallbackOnlyAcceptsStructuredGatewayFailures() {
        for code in [502, 504] { XCTAssertTrue(NativeRequestError.httpStatus(code, "error").retryablePlaybackResolverFailure) }
        for code in [401, 403, 429, 500] { XCTAssertFalse(NativeRequestError.httpStatus(code, "error").retryablePlaybackResolverFailure) }
        XCTAssertFalse(NativeRequestError.message("HTTP 502").retryablePlaybackResolverFailure)
    }

    func testRejectsMissingStaleOrInvalidNavigation() {
        XCTAssertNil(NativeEpisodeNavigation.adjacent(to: nil, playable: [true], direction: 1))
        XCTAssertNil(NativeEpisodeNavigation.adjacent(to: 3, playable: [true], direction: -1))
        XCTAssertNil(NativeEpisodeNavigation.adjacent(to: 0, playable: [true], direction: 0))
        XCTAssertNil(NativeEpisodeNavigation.adjacent(to: 0, playable: [], direction: 1))
        XCTAssertNil(NativeEpisodeNavigation.adjacent(to: 1, playable: [false, false], direction: 1))
    }
}
