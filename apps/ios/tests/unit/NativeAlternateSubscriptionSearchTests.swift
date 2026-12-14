import Foundation
import XCTest
@testable import TVNext

final class NativeAlternateSubscriptionSearchTests: XCTestCase {
    func testDecodesSiteFlagsAndPreservesAuthorizationAndExclusions() throws {
        let common: [String: Any] = ["type": 4, "searchable": true, "hidden": false, "support": "", "name": "Owned site"]
        func site(_ key: String, _ flags: [String: Any] = [:]) -> [String: Any] {
            common.merging(["key": key]) { _, new in new }.merging(flags) { _, new in new }
        }
        let data = try JSONSerialization.data(withJSONObject: [
            site("current"), site("same"), site("no-quick", ["quickSearch": false]),
            site("locked", ["changeable": false]), site("hidden", ["hidden": true]),
            site("disabled", ["searchable": false]), site("unknown", ["type": 99]),
            site("unapproved", ["type": 3]), site("approved", ["type": 3, "support": "android-spider"]),
        ])
        let sites = try JSONDecoder().decode([NativeSubscription.Site].self, from: data)
        XCTAssertEqual(NativeAlternateSubscriptionSearch.candidates(sites, excluding: "current", signedIn: false).map(\.key), ["same"])
        XCTAssertEqual(NativeAlternateSubscriptionSearch.candidates(sites, excluding: "current", signedIn: true).map(\.key), ["same", "approved"])
    }

    func testOnlyExactTitlesWithoutFoldersOrActionsAreEligible() {
        let items = [
            NativeMediaItem(id: "same", name: "同名", remarks: nil, folder: nil, action: nil),
            NativeMediaItem(id: "sequel", name: "同名2", remarks: nil, folder: nil, action: nil),
            NativeMediaItem(id: "folder", name: "同名", remarks: nil, folder: true, action: nil),
            NativeMediaItem(id: "action", name: "同名", remarks: nil, folder: nil, action: "login"),
        ]
        XCTAssertEqual(NativeAlternateSubscriptionSearch.matches(items, title: "同名").map(\.id), ["same"])
        XCTAssertEqual(NativeAlternateSubscriptionSearch.matches(Array(repeating: items[1], count: 40) + items, title: "同名").count, 0)
    }
}
