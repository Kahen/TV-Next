import Foundation
import XCTest
@testable import TVNext

final class NativePlaybackQualityTests: XCTestCase {
    func testPlaybackQualityIsOptionalAndRequestKeepsTheOriginalIndexAndName() throws {
        let legacy = Data(#"{"url":"https://example.org/movie.mp4","name":"E1","lineName":"Main","headers":{},"danmaku":[],"subtitles":[]}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(NativeMediaPlayback.self, from: legacy).qualities)
        let sd = NativePlaybackQuality(index: 0, name: "SD")
        let hd = NativePlaybackQuality(index: 3, name: "HD")
        XCTAssertEqual(NativePlaybackQuality.usable([sd, hd]), [sd, hd])
        XCTAssertTrue(NativePlaybackQuality.usable([sd, hd, .init(index: 4, name: "HD")]).isEmpty)
        XCTAssertTrue(NativePlaybackQuality.usable([sd, .init(index: 32, name: "HD")]).isEmpty)
        var request = NativeSiteRequest()
        request.lineIndex = 2
        request.episodeIndex = 4
        request.quality = hd
        let encoded = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any])
        let quality = try XCTUnwrap(encoded["quality"] as? [String: Any])
        XCTAssertEqual(quality["index"] as? Int, 3)
        XCTAssertEqual(quality["name"] as? String, "HD")
        XCTAssertEqual(encoded["lineIndex"] as? Int, 2)
        XCTAssertEqual(encoded["episodeIndex"] as? Int, 4)
    }
}
