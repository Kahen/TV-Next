import Foundation
import XCTest
@testable import TVNext

@MainActor
final class NativeRemoteDanmakuTests: XCTestCase {
    private let api = TVNextAPI(server: URL(string: "https://api.example")!)
    private let first = NativePlaybackResource(name: "First", url: "https://example.invalid/first.xml")
    private let second = NativePlaybackResource(name: "Second", url: "https://example.invalid/second.xml")
    private let xml = "<i><d p=\"0,1,25,16777215\">Fixture</d></i>"

    func testOptInShowsOnlyFirstHTTPSourceForFreshPlayback() async {
        var fetched: [String] = []
        let loader = NativeRemoteDanmakuLoader(fetch: { [xml] _, url in
            fetched.append(url)
            return xml
        })
        var current = 1
        var comments: [DanmakuComment] = []
        let notHTTP = NativePlaybackResource(name: "Callback", url: "spider://owned/episode")
        let embeddedCredentials = NativePlaybackResource(name: "Private", url: "https://user:secret@example.invalid/one.xml")
        XCTAssertNil(loader.loadFirst([first], enabled: false, visible: true, api: api, isCurrent: { true }) { _ in XCTFail() })
        XCTAssertNil(loader.loadFirst([first], enabled: true, visible: false, api: api, isCurrent: { true }) { _ in XCTFail() })
        XCTAssertNil(loader.loadFirst([first], enabled: true, visible: true, api: api, isCurrent: { false }) { _ in XCTFail() })
        XCTAssertNil(loader.loadFirst([], enabled: true, visible: true, api: api, isCurrent: { true }) { _ in XCTFail() })
        XCTAssertNil(loader.loadFirst([notHTTP, second], enabled: true, visible: true, api: api, isCurrent: { true }) { _ in XCTFail() })
        XCTAssertNil(loader.loadFirst([embeddedCredentials, second], enabled: true, visible: true, api: api, isCurrent: { true }) { _ in XCTFail() })
        XCTAssertTrue(fetched.isEmpty)
        let task = loader.loadFirst([first, second], enabled: true, visible: true, api: api, isCurrent: { current == 1 }) {
            comments = $0
        }
        XCTAssertNotNil(task)
        await task?.value
        XCTAssertEqual(fetched, [first.url])
        XCTAssertEqual(comments.map(\.text), ["Fixture"])

        let stale = loader.loadFirst([second], enabled: true, visible: true, api: api, isCurrent: { current == 1 }) { _ in XCTFail() }
        current = 2
        await stale?.value
        XCTAssertEqual(fetched, [first.url])
    }

    func testManualChoiceWinsAndIsNotCancelledByTurningOffAutomaticLoading() async {
        var pending: [String: CheckedContinuation<String, Error>] = [:]
        let automaticStarted = expectation(description: "Automatic request started")
        let manualStarted = expectation(description: "Manual request started")
        let firstURL = first.url
        let loader = NativeRemoteDanmakuLoader(fetch: { _, url in
            try await withCheckedThrowingContinuation { continuation in
                pending[url] = continuation
                if url == firstURL { automaticStarted.fulfill() }
                else { manualStarted.fulfill() }
            }
        })
        let auto = loader.loadFirst([first, second], enabled: true, visible: true, api: api, isCurrent: { true }) { _ in XCTFail() }
        await fulfillment(of: [automaticStarted], timeout: 3)
        var applied: [String] = []
        let manual = loader.load(second, api: api, isCurrent: { true }) { applied = $0.map(\.text) }
        await fulfillment(of: [manualStarted], timeout: 3)
        loader.stopAutomatic()
        pending.removeValue(forKey: second.url)?.resume(returning: xml)
        await manual.value
        pending.removeValue(forKey: first.url)?.resume(returning: xml.replacingOccurrences(of: "Fixture", with: "Stale"))
        await auto?.value
        XCTAssertEqual(applied, ["Fixture"])
        XCTAssertNil(loader.automaticError)
    }

    func testCancellationAndChangedPlaybackDiscardLateResults() async {
        for explicitStop in [true, false] {
            var pending: CheckedContinuation<String, Error>?
            let started = expectation(description: "Resource request started")
            let loader = NativeRemoteDanmakuLoader(fetch: { _, _ in
                try await withCheckedThrowingContinuation { continuation in
                    pending = continuation
                    started.fulfill()
                }
            })
            var current = true
            let request = loader.loadFirst([first], enabled: true, visible: true, api: api, isCurrent: { current }) { _ in
                XCTFail("Late comments must not appear")
            }
            await fulfillment(of: [started], timeout: 3)
            if explicitStop { loader.stopAutomatic() }
            else { current = false }
            pending?.resume(returning: xml)
            await request?.value
            XCTAssertNil(loader.automaticError)
        }
    }

    func testSearchRequiresConfirmedSiteOptInVisibilityAndNoAttachedSource() async throws {
        let siteJSON = """
        {"key":"demo","name":"Demo","type":1,"searchable":true,"hidden":false,"support":"http"}
        """
        let decoder = JSONDecoder()
        let old = try decoder.decode(NativeSubscription.Site.self, from: Data(siteJSON.utf8))
        let enabled = try decoder.decode(NativeSubscription.Site.self, from:
            Data(siteJSON.replacingOccurrences(of: "}", with: ",\"danmakuSearch\":true}").utf8))
        let disabled = try decoder.decode(NativeSubscription.Site.self, from:
            Data(siteJSON.replacingOccurrences(of: "}", with: ",\"danmakuSearch\":false}").utf8))
        XCTAssertNil(NativeDanmakuSearchRequest.forEpisode(siteAllowsSearch: old.danmakuSearch, name: "Series", episode: "02"))
        XCTAssertNil(NativeDanmakuSearchRequest.forEpisode(siteAllowsSearch: disabled.danmakuSearch, name: "Series", episode: "02"))
        XCTAssertNil(NativeDanmakuSearchRequest.forEpisode(siteAllowsSearch: enabled.danmakuSearch, name: " ", episode: "02"))
        let body = try XCTUnwrap(NativeDanmakuSearchRequest.forEpisode(
            siteAllowsSearch: enabled.danmakuSearch, name: " Series ", episode: " 02 "))
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(body)) as? [String: String])
        XCTAssertEqual(payload, ["name": "Series", "episode": "02"])

        var queries: [NativeDanmakuSearchRequest] = []
        var urls: [String] = []
        let loader = NativeRemoteDanmakuLoader(search: { [first, second] _, query in
            queries.append(query)
            return [NativePlaybackResource(name: "Invalid", url: "spider://fixture/comments"), first, second]
        }, fetch: { [xml] _, url in urls.append(url); return xml })
        XCTAssertNil(loader.searchIfMissing(nil, attached: [], enabled: true, visible: true, api: api, isCurrent: { true }) { _ in XCTFail() })
        XCTAssertNil(loader.searchIfMissing(body, attached: [first], enabled: true, visible: true, api: api, isCurrent: { true }) { _ in XCTFail() })
        XCTAssertNil(loader.searchIfMissing(body, attached: [], enabled: false, visible: true, api: api, isCurrent: { true }) { _ in XCTFail() })
        XCTAssertNil(loader.searchIfMissing(body, attached: [], enabled: true, visible: false, api: api, isCurrent: { true }) { _ in XCTFail() })
        XCTAssertTrue(queries.isEmpty)
        var comments: [String] = []
        let task = loader.searchIfMissing(body, attached: [], enabled: true, visible: true, api: api, isCurrent: { true }) {
            comments = $0.map(\.text)
        }
        await task?.value
        XCTAssertEqual(queries, [body])
        XCTAssertEqual(urls, [first.url])
        XCTAssertEqual(comments, ["Fixture"])
    }

    func testLateSearchCannotStartResourceFetchAfterChangingPlaybackOrManualChoice() async {
        for manualWins in [true, false] {
            var pending: CheckedContinuation<[NativePlaybackResource], Error>?
            let started = expectation(description: "Search request started")
            var urls: [String] = []
            let loader = NativeRemoteDanmakuLoader(search: { _, _ in
                try await withCheckedThrowingContinuation { continuation in
                    pending = continuation
                    started.fulfill()
                }
            }, fetch: { [xml] _, url in urls.append(url); return xml })
            var current = true
            let automatic = loader.searchIfMissing(.init(name: "Fixture", episode: "1"), attached: [], enabled: true,
                visible: true, api: api, isCurrent: { current }) { _ in XCTFail("Stale search should not apply") }
            await fulfillment(of: [started], timeout: 3)
            var manualComments: [String] = []
            if manualWins {
                await loader.load(second, api: api, isCurrent: { true }) { manualComments = $0.map(\.text) }.value
            } else { current = false }
            pending?.resume(returning: [first])
            await automatic?.value
            XCTAssertEqual(urls, manualWins ? [second.url] : [])
            XCTAssertEqual(manualComments, manualWins ? ["Fixture"] : [])
        }
    }

    func testTurningOffSearchDuringResourceLoadDiscardsComments() async {
        var pending: CheckedContinuation<String, Error>?
        let started = expectation(description: "Search result download started")
        let loader = NativeRemoteDanmakuLoader(search: { [first] _, _ in [first] }, fetch: { _, _ in
            try await withCheckedThrowingContinuation { continuation in
                pending = continuation
                started.fulfill()
            }
        })
        let task = loader.searchIfMissing(.init(name: "Fixture", episode: "1"), attached: [], enabled: true,
            visible: true, api: api, isCurrent: { true }) { _ in XCTFail("Cancelled result must not apply") }
        await fulfillment(of: [started], timeout: 3)
        loader.stopAutomatic(.search)
        pending?.resume(returning: xml)
        await task?.value
        XCTAssertNil(loader.automaticError)
    }

    func testSearchWithoutConfiguredEndpointDoesNotRequestAResource() async {
        let loader = NativeRemoteDanmakuLoader(search: { _, _ in
            throw NativeRequestError.message("no danmaku api configured")
        }, fetch: { _, _ in XCTFail("Search failed"); return "" })
        let task = loader.searchIfMissing(.init(name: "Fixture", episode: ""), attached: [], enabled: true,
            visible: true, api: api, isCurrent: { true }) { _ in XCTFail("No result") }
        await task?.value
        XCTAssertEqual(loader.automaticError, "服务器尚未配置弹幕搜索接口。")
        loader.stopAutomatic(.attached)
        XCTAssertNotNil(loader.automaticError)
        loader.stopAutomatic(.search)
        XCTAssertNil(loader.automaticError)
    }

    func testConfiguredPolicyMergesOrReplacesAfterShowingAttachedAndKeepsItOnFailure() async {
        for policy in [NativeAttachedDanmakuPolicy.merge, .replace] {
            for missingProvider in [false, true] {
                var requests: [String] = []
                let loader = NativeRemoteDanmakuLoader(search: { [second] _, query in
                    XCTAssertEqual(query, .init(name: "Owned", episode: "Two"))
                    if missingProvider { throw NativeRequestError.message("no danmaku api configured") }
                    return [second]
                }, fetch: { [first, xml] _, url in
                    requests.append(url)
                    return url == first.url ? xml : "<i><d p=\"1,1,25,0\">Match</d></i>"
                })
                var rendered: [[String]] = []
                let task = loader.searchWithAttached(.init(name: "Owned", episode: "Two"), attached: [first],
                    loadAttached: true, policy: policy, visible: true, api: api, isCurrent: { true }) {
                    rendered.append($0.map(\.text))
                }
                await task?.value
                let last = policy == .merge ? ["Fixture", "Match"] : ["Match"]
                XCTAssertEqual(rendered, missingProvider ? [["Fixture"]] : [["Fixture"], last])
                XCTAssertEqual(requests, missingProvider ? [first.url] : [first.url, second.url])
            }
        }
    }

    func testCombinedRequestRespectsDefaultAndCancellationBetweenPhases() async {
        var result: CheckedContinuation<[NativePlaybackResource], Error>?
        let started = expectation(description: "Search started after displaying attached comments")
        let loader = NativeRemoteDanmakuLoader(search: { _, _ in
            try await withCheckedThrowingContinuation { continuation in
                result = continuation
                started.fulfill()
            }
        }, fetch: { [first, xml] _, url in
            XCTAssertEqual(url, first.url, "Discarded search should not start loading its match")
            return xml
        })
        let query = NativeDanmakuSearchRequest(name: "Owned", episode: "Two")
        XCTAssertNil(loader.searchWithAttached(query, attached: [first], loadAttached: true, policy: .onlyAttached,
            visible: true, api: api, isCurrent: { true }) { _ in XCTFail() })
        var rendered: [[String]] = []
        let task = loader.searchWithAttached(query, attached: [first], loadAttached: true, policy: .merge,
            visible: true, api: api, isCurrent: { true }) { rendered.append($0.map(\.text)) }
        await fulfillment(of: [started], timeout: 3)
        XCTAssertEqual(rendered, [["Fixture"]])
        loader.stopAutomatic(.combined)
        result?.resume(returning: [second])
        await task?.value
        XCTAssertEqual(rendered, [["Fixture"]])
    }

    func testCombineOrdersByTimeAndBoundsTheCount() {
        let attached = DanmakuComment(time: 2, mode: 1, size: 25, color: 0, text: "Attached")
        let searched = DanmakuComment(time: 1, mode: 1, size: 25, color: 0, text: "Match")
        let combined = DanmakuParser.combine([attached], Array(repeating: searched, count: 20_000))
        XCTAssertEqual(combined.count, 20_000)
        XCTAssertEqual(combined.first, searched)
        XCTAssertEqual(combined.last, attached)
    }

    func testApprovedProviderIsOptInAndLegacyDocumentNeedsNoSelector() throws {
        let id = String(repeating: "a", count: 64)
        let legacy = #"{"content":"{}","url":"","sites":[],"depots":[],"liveCount":0,"warnings":[]}"#
        let withID = String(legacy.dropLast()) + ",\"danmakuProviderId\":\"\(id)\"}"
        let decoder = JSONDecoder()
        XCTAssertNil(try decoder.decode(NativeSubscription.self, from: Data(legacy.utf8)).danmakuProviderId)
        let document = try decoder.decode(NativeSubscription.self, from: Data(withID.utf8))
        let episode = try XCTUnwrap(NativeDanmakuSearchRequest.forEpisode(
            siteAllowsSearch: true, name: "Owned", episode: "Two", approvedProviderId: document.danmakuProviderId))
        XCTAssertNil(episode.preferringApprovedProvider(false).providerId)
        XCTAssertEqual(episode.preferringApprovedProvider(true).providerId, id)
        let body = try JSONEncoder().encode(episode.preferringApprovedProvider(true))
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: String])
        XCTAssertEqual(fields, ["name":"Owned","episode":"Two","providerId":id])
        for bad in ["https://unapproved.invalid/comments", id + "\n", String(repeating: "A", count: 64)] {
            XCTAssertNil(NativeDanmakuSearchRequest.forEpisode(siteAllowsSearch: true,
                name: "Owned", episode: "Two", approvedProviderId: bad)?.preferringApprovedProvider(true).providerId)
        }
        XCTAssertNil(NativeDanmakuSearchRequest.forEpisode(siteAllowsSearch: false,
            name: "Owned", episode: "Two", approvedProviderId: id))
    }

    func testRefusedProviderIsNotRetriedAgainstDefault() async {
        let id = String(repeating: "a", count: 64)
        var requested: [NativeDanmakuSearchRequest] = []
        let loader = NativeRemoteDanmakuLoader(search: { _, query in
            requested.append(query)
            throw NativeRequestError.message("Unknown approved danmaku provider")
        }, fetch: { _, _ in XCTFail("Refused search must not load a resource"); return "" })
        let task = loader.searchIfMissing(.init(name: "Owned", episode: "Two", providerId: id), attached: [],
            enabled: true, visible: true, api: api, isCurrent: { true }) { _ in XCTFail() }
        await task?.value
        XCTAssertEqual(requested, [.init(name: "Owned", episode: "Two", providerId: id)])
        XCTAssertNotNil(loader.automaticError)
    }

    func testAutomaticFailureShowsNonblockingNoticeAndManualRetryRemainsAvailable() async {
        let loader = NativeRemoteDanmakuLoader(fetch: { _, _ in "Not comments" })
        var manualFailed = false
        await loader.loadFirst([first], enabled: true, visible: true, api: api, isCurrent: { true }) { _ in XCTFail() }?.value
        XCTAssertNotNil(loader.automaticError)
        await loader.load(first, api: api, isCurrent: { true }, onFailure: { manualFailed = true }) { _ in XCTFail() }.value
        XCTAssertTrue(manualFailed)
        XCTAssertNil(loader.automaticError)
    }
}
