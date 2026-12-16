import Foundation
import XCTest
@testable import TVNext

final class NativeDanmakuOptionsTests: XCTestCase {
    private func isolatedDefaults() -> (UserDefaults, String) {
        let name = "dev.tvnext.danmaku.test.\(UUID().uuidString)"
        return (UserDefaults(suiteName: name)!, name)
    }

    func testTranscriptKeepsEarliestExactDuplicateInEachAdjustedSecond() {
        var options = DanmakuOptions()
        options.offset = 0.25
        let samples: [(Double, String)] = [
            (1.1, "same"), (0.9, "same"), (1.2, "Same"), (1, "another"), (1.8, "same"), (1.3, "another")
        ]
        let comments = samples.map { DanmakuComment(time: $0.0, mode: 1, size: 25, color: 0, text: $0.1) }
        let rows = options.transcriptRows(comments, query: "")
        XCTAssertEqual(rows.map(\.text), ["same", "another", "Same", "same"])
        XCTAssertEqual(rows.first?.position ?? -1, 1.15, accuracy: 0.001)
        XCTAssertEqual(rows.last?.position ?? -1, 2.05, accuracy: 0.001)
    }

    func testTranscriptUsesOffsetAndRespectsModeAndBlockedWordsWithOverlayOff() {
        var options = DanmakuOptions()
        options.enabled = false
        options.offset = -0.5
        options.blocked = "blocked"
        options.setVisible(false, for: .fixedTop)
        let comments = [
            DanmakuComment(time: 0, mode: 1, size: 25, color: 0, text: "before zero"),
            DanmakuComment(time: 2, mode: 1, size: 25, color: 0, text: "<Hello>"),
            DanmakuComment(time: 3, mode: 1, size: 25, color: 0, text: "blocked text"),
            DanmakuComment(time: 5, mode: 5, size: 25, color: 0, text: "hidden top")
        ]
        let expected = [NativeDanmakuTranscriptRow(position: 1.5, text: "<Hello>")]
        XCTAssertEqual(options.transcriptRows(comments, query: ""), expected)
        XCTAssertEqual(options.transcriptRows(comments, query: " HELLO "), expected)
        XCTAssertTrue(options.transcriptRows(comments, query: "zero").isEmpty)
        XCTAssertTrue(options.renderableComments(comments).isEmpty)
    }

    func testRoundTripAllPresentationOptionsWithoutMediaPayloads() {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        var options = DanmakuOptions()
        options.enabled = false
        options.opacity = 0.4
        options.fontSize = 30
        options.area = 0.25
        options.duration = 12
        options.fixedDuration = 3
        options.maxOnScreen = 90
        options.offset = -45
        options.blocked = "spoiler,剧透"
        XCTAssertTrue(DanmakuOptionsStore.save(options, to: defaults))
        XCTAssertEqual(DanmakuOptionsStore.load(from: defaults), options)
        let raw = String(decoding: defaults.data(forKey: DanmakuOptionsStore.key)!, as: UTF8.self)
        XCTAssertFalse(raw.contains("http://"))
        XCTAssertFalse(raw.contains("Authorization"))
        XCTAssertFalse(raw.contains("password"))
    }

    func testInvalidValuesNeverOverwriteLastGoodSnapshot() {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        var options = DanmakuOptions()
        options.offset = 20
        XCTAssertTrue(DanmakuOptionsStore.save(options, to: defaults))
        for invalid in [Double.nan, Double.infinity, -1, 1.1] {
            var bad = options
            bad.opacity = invalid
            XCTAssertFalse(DanmakuOptionsStore.save(bad, to: defaults))
            XCTAssertEqual(DanmakuOptionsStore.load(from: defaults), options)
        }
        var bad = options
        bad.blocked = String(repeating: "剧", count: 1_400)
        XCTAssertFalse(DanmakuOptionsStore.save(bad, to: defaults))
        XCTAssertEqual(DanmakuOptionsStore.load(from: defaults), options)
    }

    func testCorruptMissingAndOversizedSnapshotsFallbackToDefaults() {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        for data in [Data("{".utf8), Data("{\"enabled\":true}".utf8),
                     Data(repeating: 65, count: 8_193)] {
            defaults.set(data, forKey: DanmakuOptionsStore.key)
            XCTAssertEqual(DanmakuOptionsStore.load(from: defaults), DanmakuOptions())
        }
        var invalid = DanmakuOptions()
        invalid.duration = 100
        defaults.set(try! JSONEncoder().encode(invalid), forKey: DanmakuOptionsStore.key)
        XCTAssertEqual(DanmakuOptionsStore.load(from: defaults), DanmakuOptions())
    }

    func testBlockedWordsAreTruncatedOnScalarBoundary() {
        let long = String(repeating: "剧", count: 2_000)
        let bounded = DanmakuOptionsStore.boundedBlocked(long)
        XCTAssertEqual(bounded.utf8.count, 4_095)
        XCTAssertFalse(bounded.contains("�"))
        var options = DanmakuOptions()
        options.blocked = bounded
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        XCTAssertTrue(DanmakuOptionsStore.save(options, to: defaults))
        XCTAssertEqual(DanmakuOptionsStore.load(from: defaults).blocked, bounded)
    }

    func testFourIndependentTypesFilterLoadedCommentsBeforeLayout() throws {
        let comments = try DanmakuParser.parse("""
        <i><d p="0,1,25,0">scroll</d><d p="1,5,25,0">top</d>
        <d p="2,4,25,0">bottom</d><d p="3,6,25,0">reverse</d></i>
        """)
        var options = DanmakuOptions()
        XCTAssertEqual(options.renderableComments(comments), comments)
        for mode in NativeDanmakuMode.allCases {
            var oneMode = options
            for candidate in NativeDanmakuMode.allCases {
                oneMode.setVisible(candidate == mode, for: candidate)
            }
            XCTAssertEqual(oneMode.renderableComments(comments).map(\.mode), [mode.rawValue])
        }
        options.blocked = " top，bottom "
        options.setVisible(false, for: .scrolling)
        XCTAssertEqual(options.renderableComments(comments).map(\.text), ["reverse"])
        options.enabled = false
        XCTAssertTrue(options.renderableComments(comments).isEmpty)
        XCTAssertTrue(options.shows(.reverse), "The global toggle must not clear type choices")
    }

    func testLegacySnapshotAndAllHiddenModeMaskArePreserved() throws {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let legacy = Data(#"{"enabled":true,"opacity":0.4,"fontSize":18,"area":0.25,"duration":6,"offset":10,"blocked":"fixture"}"#.utf8)
        defaults.set(legacy, forKey: DanmakuOptionsStore.key)
        var options = DanmakuOptionsStore.load(from: defaults)
        XCTAssertEqual(options.opacity, 0.4)
        XCTAssertEqual(options.offset, 10)
        XCTAssertNil(options.modeMask)
        XCTAssertEqual(options.effectiveFixedDuration, 5)
        XCTAssertEqual(options.effectiveMaxOnScreen, 150)
        XCTAssertEqual(options.duration, 6)
        XCTAssertTrue(NativeDanmakuMode.allCases.allSatisfy { options.shows($0) })

        for mode in NativeDanmakuMode.allCases { options.setVisible(false, for: mode) }
        XCTAssertEqual(options.visibleModeMask, 0)
        XCTAssertTrue(DanmakuOptionsStore.save(options, to: defaults))
        XCTAssertEqual(DanmakuOptionsStore.load(from: defaults), options)

        var invalid = options
        invalid.modeMask = 16
        XCTAssertFalse(DanmakuOptionsStore.save(invalid, to: defaults))
        XCTAssertEqual(DanmakuOptionsStore.load(from: defaults), options)
        defaults.set(try JSONEncoder().encode(invalid), forKey: DanmakuOptionsStore.key)
        XCTAssertEqual(DanmakuOptionsStore.load(from: defaults), DanmakuOptions())
    }

    func testInvalidTimingDoesNotOverwriteSavedPreferences() {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        var valid = DanmakuOptions()
        valid.fixedDuration = 2
        valid.maxOnScreen = 500
        XCTAssertTrue(DanmakuOptionsStore.save(valid, to: defaults))
        var invalid = valid
        invalid.fixedDuration = .nan
        XCTAssertFalse(DanmakuOptionsStore.save(invalid, to: defaults))
        invalid.fixedDuration = 10
        invalid.maxOnScreen = 501
        XCTAssertFalse(DanmakuOptionsStore.save(invalid, to: defaults))
        XCTAssertEqual(DanmakuOptionsStore.load(from: defaults), valid)
    }

    func testFixedCommentsExpireIndependentlyAndFreeTheLaneOnTheBoundary() throws {
        let comments = try DanmakuParser.parse("""
        <i><d p="0,5,25,0">Top</d><d p="0,1,25,0">Scroll</d>
        <d p="1,5,25,0">Pending</d><d p="2,5,25,0">Next</d></i>
        """)
        var options = DanmakuOptions()
        options.fixedDuration = 2
        let schedule = options.scheduleDanmaku(comments, width: 800, lanes: 1) { _ in 120 }
        XCTAssertEqual(schedule.map { $0.comment.text }, ["Top", "Scroll", "Next"])
        XCTAssertEqual(schedule.map(\.end), [2, 8, 4])
    }

    func testSimultaneousLimitIsSharedAndHiddenCommentsDoNotCount() throws {
        let fixed = String(repeating: #"<d p="0,5,25,0">Top</d>"#, count: 9)
        let comments = try DanmakuParser.parse("<i>" + fixed + """
        <d p="0,1,25,0">Scroll</d><d p="1,4,25,0">Capped</d>
        <d p="2,6,25,0">Freed</d><d p="3,4,25,0">Bottom</d></i>
        """)
        var options = DanmakuOptions()
        options.fixedDuration = 2
        options.maxOnScreen = 10
        let schedule = options.scheduleDanmaku(comments, width: 800, lanes: 20) { _ in 120 }
        XCTAssertFalse(schedule.contains { $0.comment.text == "Capped" })
        XCTAssertEqual(schedule.suffix(3).map(\.end), [8, 10, 5])
        options.setVisible(false, for: .fixedTop)
        let withoutTop = options.scheduleDanmaku(comments, width: 800, lanes: 20) { _ in 120 }
        XCTAssertEqual(withoutTop.map { $0.comment.text }, ["Scroll", "Capped", "Freed", "Bottom"])
    }

    func testIndependentLaneCapsRespectGeometryAndShareScrollingPool() throws {
        let comments = try DanmakuParser.parse("""
        <i><d p="0,1,25,0">scroll</d><d p="0,6,25,0">reverse</d>
        <d p="0,5,25,0">T1</d><d p="0,5,25,0">T2</d>
        <d p="0,4,25,0">B1</d><d p="0,4,25,0">B2</d><d p="0,4,25,0">B3</d></i>
        """)
        var options = DanmakuOptions()
        XCTAssertEqual(options.scheduleDanmaku(comments, width: 800, lanes: 3) { _ in 120 }.count, 7)
        options.setLaneLimit(1, for: .scroll)
        options.setLaneLimit(1, for: .top)
        options.setLaneLimit(2, for: .bottom)
        let limited = options.scheduleDanmaku(comments, width: 800, lanes: 3) { _ in 120 }
        XCTAssertEqual(limited.map { $0.comment.text }, ["scroll", "T1", "B1", "B2"])
        XCTAssertEqual(limited.map(\.lane), [0, 0, 0, 1])
        XCTAssertEqual(options.scheduleDanmaku(comments, width: 800, lanes: 1) { _ in 120 }.count, 3)
    }

    func testLaneSettingsRoundTripWithZeroAsAutomaticAndRejectBadSnapshots() {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        var options = DanmakuOptions()
        XCTAssertEqual(NativeDanmakuLaneGroup.allCases.map { options.laneLimit($0) }, [0, 0, 0])
        options.setLaneLimit(21, for: .scroll)
        options.setLaneLimit(4, for: .top)
        options.setLaneLimit(0, for: .top)
        options.setLaneLimit(4, for: .bottom)
        XCTAssertTrue(DanmakuOptionsStore.save(options, to: defaults))
        XCTAssertEqual(DanmakuOptionsStore.load(from: defaults), options)
        XCTAssertEqual(NativeDanmakuLaneGroup.allCases.map { options.laneLimit($0) }, [20, 0, 4])
        var invalid = options
        invalid.bottomLaneLimit = 11
        XCTAssertFalse(DanmakuOptionsStore.save(invalid, to: defaults))
        XCTAssertEqual(DanmakuOptionsStore.load(from: defaults), options)
    }

    func testClearAndSuiteIsolation() {
        let (first, firstName) = isolatedDefaults()
        let (second, secondName) = isolatedDefaults()
        defer {
            first.removePersistentDomain(forName: firstName)
            second.removePersistentDomain(forName: secondName)
        }
        var options = DanmakuOptions()
        options.enabled = false
        XCTAssertTrue(DanmakuOptionsStore.save(options, to: first))
        XCTAssertEqual(DanmakuOptionsStore.load(from: second), DanmakuOptions())
        DanmakuOptionsStore.clear(from: first)
        XCTAssertNil(first.data(forKey: DanmakuOptionsStore.key))
        XCTAssertEqual(DanmakuOptionsStore.load(from: first), DanmakuOptions())
    }
}
