import Foundation
import XCTest
@testable import TVNext

@MainActor
final class NativeDanmakuSearchTests: XCTestCase {
    private let server = "https://api.example"
    private let first = NativePlaybackResource(name: "Owned match", url: "https://example.invalid/comment.xml")

    func testExplicitSearchUsesOnlyTitleAndEpisodeAndFiltersChoices() async {
        let match = first
        var payloads: [[String: String]] = []
        let search = NativeDanmakuSearch { api, body in
            XCTAssertEqual(api.server.absoluteString, "https://api.example")
            XCTAssertNil(api.token)
            let encoded = try JSONEncoder().encode(body)
            payloads.append(try JSONDecoder().decode([String: String].self, from: encoded))
            return [NativePlaybackResource(name: "Callback", url: "spider://owned/episode"),
                    NativePlaybackResource(name: "Credentials", url: "https://user:password@example.invalid/comments"),
                    match, match]
        }
        XCTAssertTrue(payloads.isEmpty)
        let task = search.search(name: "  甲片  ", episode: " 第 1 集 ", server: server, isCurrent: { true })
        XCTAssertNotNil(task)
        await task?.value
        XCTAssertEqual(payloads, [["name":"甲片", "episode":"第 1 集"]])
        XCTAssertEqual(search.matches.map(\.name), [first.name])
        XCTAssertEqual(search.matches.map(\.url), [first.url])
        XCTAssertFalse(search.busy)
        XCTAssertNil(search.notice)
    }

    func testNoSearchForInvalidInputServerOrPlayback() {
        let search = NativeDanmakuSearch { _, _ in XCTFail("Unexpected network request"); return [] }
        for (title, episode) in [("  ", ""), (String(repeating: "甲", count: 161), ""), ("甲", "1\n2")] {
            XCTAssertNil(search.search(name: title, episode: episode, server: server, isCurrent: { true }))
            XCTAssertNotNil(search.notice)
        }
        XCTAssertNil(search.search(name: "Owned", episode: "", server: "https://user@api.example", isCurrent: { true }))
        XCTAssertNotNil(search.notice)
        XCTAssertNil(search.search(name: "Owned", episode: "", server: server, isCurrent: { false }))
        XCTAssertNil(search.notice)
        XCTAssertTrue(search.matches.isEmpty)
    }

    func testEditedQueryAndPlaybackChangeDiscardLateResults() async {
        for explicitCancel in [true, false] {
            var pending: CheckedContinuation<[NativePlaybackResource], Error>?
            let started = expectation(description: "Search request started")
            let search = NativeDanmakuSearch { _, _ in
                try await withCheckedThrowingContinuation { continuation in
                    pending = continuation
                    started.fulfill()
                }
            }
            var current = true
            let task = search.search(name: "Old", episode: "", server: server, isCurrent: { current })
            await fulfillment(of: [started], timeout: 3)
            if explicitCancel { search.cancel() }
            else { current = false }
            pending?.resume(returning: [first])
            await task?.value
            XCTAssertTrue(search.matches.isEmpty)
            XCTAssertNil(search.notice)
            XCTAssertFalse(search.busy)
        }
    }

    func testDistinguishesUnconfiguredServerFromEmptySearchAndAllowsRetry() async {
        var disabled = true
        let search = NativeDanmakuSearch { _, _ in
            if disabled { throw NativeRequestError.message("Service Unavailable") }
            return []
        }
        await search.search(name: "Owned", episode: "", server: server, isCurrent: { true })?.value
        XCTAssertEqual(search.notice, "服务器尚未配置弹幕搜索接口。")
        disabled = false
        await search.search(name: "Owned", episode: "2", server: server, isCurrent: { true })?.value
        XCTAssertEqual(search.notice, "没有找到可用的弹幕源。")
        XCTAssertTrue(search.matches.isEmpty)
        XCTAssertFalse(search.busy)
    }
}
