import Foundation
import XCTest
@testable import TVNext

final class NativeEpgRequestTests: XCTestCase {
    func testDefaultAndBlankTimezoneAreOmitted() throws {
        let channels = [NativeEpgChannelRequest(id: "tv", name: "TV")]
        for zone in [nil, NativeEpgRequest.normalizedSourceTimeZone(" \t\n ")] {
            let result = try json(NativeEpgRequest(xml: "<tv/>", channels: channels, sourceTimeZone: zone))
            XCTAssertNil(result["sourceTimeZone"])
            XCTAssertEqual(result["xml"] as? String, "<tv/>")
        }
    }

    func testSourceTimezoneEncodesForLocalAndSavedGuideWithoutChangingChannelMatch() throws {
        let channels = [NativeEpgChannelRequest(id: "tv", name: "TV", tvgName: "Guide TV")]
        let local = try json(NativeEpgRequest(xml: "<tv/>", channels: channels,
            sourceTimeZone: NativeEpgRequest.normalizedSourceTimeZone(" Asia/Shanghai ")))
        XCTAssertEqual(local["sourceTimeZone"] as? String, "Asia/Shanghai")
        let cached = try json(NativeEpgRequest(channels: channels,
            sourceTimeZone: NativeEpgRequest.normalizedSourceTimeZone(" +08:00 ")))
        XCTAssertEqual(cached["sourceTimeZone"] as? String, "+08:00")
        XCTAssertNil(cached["xml"])
        XCTAssertEqual((cached["channels"] as? [[String: String]])?.first?["tvgName"], "Guide TV")
    }

    func testLiveResponseDecodesWithOrWithoutTheSourceZoneHint() throws {
        let withoutHint = Data(#"{"channels":[],"warnings":[]}"#.utf8)
        let withHint = Data(#"{"channels":[],"warnings":[],"epgTimeZoneSuggestion":"+08:00"}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(NativeLiveResponse.self, from: withoutHint).epgTimeZoneSuggestion)
        XCTAssertEqual(try JSONDecoder().decode(NativeLiveResponse.self, from: withHint).epgTimeZoneSuggestion, "+08:00")
    }

    private func json(_ request: NativeEpgRequest) throws -> [String: Any] {
        let data = try JSONEncoder().encode(request)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
}
