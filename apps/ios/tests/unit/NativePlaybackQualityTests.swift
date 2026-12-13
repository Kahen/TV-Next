import Foundation
import XCTest
@testable import TVNext

final class NativePlaybackQualityTests: XCTestCase {
    @MainActor
    func testQualityResumeWaitsForDurationAndConsumesOnlyForItsOwnGenerationAndItem() {
        let target = NSObject()
        let obsolete = NSObject()
        let item = ObjectIdentifier(target)
        let oldItem = ObjectIdentifier(obsolete)
        var pending = MediaLibraryStore.QualityResume(item: item, generation: 9, position: 38)

        XCTAssertNil(pending.consume(item: item, generation: 9, ready: true, duration: .nan))
        XCTAssertNil(pending.consume(item: oldItem, generation: 9, ready: true, duration: 80))
        XCTAssertNil(pending.consume(item: item, generation: 8, ready: true, duration: 80))
        XCTAssertEqual(pending.consume(item: item, generation: 9, ready: true, duration: 80), 38)
        XCTAssertNil(pending.consume(item: item, generation: 9, ready: true, duration: 80))
    }

    @MainActor
    func testQualityResumeAlsoHandlesDurationBeforeReadyAndRejectsOutOfRangePosition() {
        let target = NSObject()
        let item = ObjectIdentifier(target)
        var pending = MediaLibraryStore.QualityResume(item: item, generation: 2, position: 38)
        XCTAssertNil(pending.consume(item: item, generation: 2, ready: false, duration: 80))
        XCTAssertEqual(pending.consume(item: item, generation: 2, ready: true, duration: 80), 38)
        var tooShort = MediaLibraryStore.QualityResume(item: item, generation: 3, position: 38)
        XCTAssertNil(tooShort.consume(item: item, generation: 3, ready: true, duration: 30))
        XCTAssertNil(tooShort.consume(item: item, generation: 3, ready: true, duration: 80))
    }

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
