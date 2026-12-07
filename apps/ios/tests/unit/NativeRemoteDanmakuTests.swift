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
        let loader = NativeRemoteDanmakuLoader { [xml] _, url in
            fetched.append(url)
            return xml
        }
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
        let loader = NativeRemoteDanmakuLoader { _, url in
            try await withCheckedThrowingContinuation { continuation in
                pending[url] = continuation
                if url == firstURL { automaticStarted.fulfill() }
                else { manualStarted.fulfill() }
            }
        }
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
            let loader = NativeRemoteDanmakuLoader { _, _ in
                try await withCheckedThrowingContinuation { continuation in
                    pending = continuation
                    started.fulfill()
                }
            }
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

    func testAutomaticFailureShowsNonblockingNoticeAndManualRetryRemainsAvailable() async {
        let loader = NativeRemoteDanmakuLoader { _, _ in "Not comments" }
        var manualFailed = false
        await loader.loadFirst([first], enabled: true, visible: true, api: api, isCurrent: { true }) { _ in XCTFail() }?.value
        XCTAssertNotNil(loader.automaticError)
        await loader.load(first, api: api, isCurrent: { true }, onFailure: { manualFailed = true }) { _ in XCTFail() }.value
        XCTAssertTrue(manualFailed)
        XCTAssertNil(loader.automaticError)
    }
}
