import Foundation
import XCTest
@testable import TVNext

final class CaptionFileSelectionTests: XCTestCase {
    private func files(_ names: String...) -> [URL] {
        names.map { URL(fileURLWithPath: "/selected").appendingPathComponent($0) }
    }

    func testRanksExactAndLanguageVariantsWithoutMatchingAdjacentEpisodes() throws {
        let urls = files("剧.S01E010.srt", "剧.s01e01.zh-Hans.ass", "剧.S01E01.MP4",
                         "剧.s01e01.SRT", "剧.S01E01.en.vtt")
        let selected = try LocalPlaybackFiles(urls)
        XCTAssertEqual(selected.media, urls[2])
        XCTAssertEqual(selected.captions, [urls[3], urls[4], urls[1]])
    }

    func testFallbackAndSingleFilePlayback() throws {
        let urls = files("Movie.mov", "中文.ssa", "English.vtt")
        XCTAssertEqual(try LocalPlaybackFiles(urls).captions, [urls[2], urls[1]])
        XCTAssertTrue(try LocalPlaybackFiles([urls[0]]).captions.isEmpty)
    }

    func testRejectsAmbiguousMediaAndUnsupportedSidecars() {
        for urls in [files("only.srt"), files("a.mp4", "b.mov"), files("a.mp4", "a.zip")] {
            XCTAssertThrowsError(try LocalPlaybackFiles(urls))
        }
    }

    func testFolderListsOnlyImmediateRegularMediaAndRanksItsSidecars() async throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        for name in ["One.mp4", "Two.mov", "One.srt", "One.en.vtt", "Other.ass", "ignored.zip"] {
            try Data().write(to: folder.appendingPathComponent(name))
        }
        let nested = folder.appendingPathComponent("Folder.mp4", isDirectory: true)
        try fm.createDirectory(at: nested, withIntermediateDirectories: false)
        try Data().write(to: nested.appendingPathComponent("Hidden.mov"))
        try fm.createSymbolicLink(at: folder.appendingPathComponent("One.link.srt"),
                                 withDestinationURL: folder.appendingPathComponent("Other.ass"))
        let list = try await LocalMediaFolder.load(folder)
        XCTAssertEqual(list.directory, folder)
        XCTAssertEqual(list.media.map(\.lastPathComponent), ["One.mp4", "Two.mov"])
        let first = try XCTUnwrap(list.media.first)
        let last = try XCTUnwrap(list.media.last)
        XCTAssertEqual(try list.selection(for: first).captions.map(\.lastPathComponent), ["One.srt", "One.en.vtt"])
        XCTAssertEqual(Set(try list.selection(for: last).captions.map(\.lastPathComponent)),
                       Set(["One.srt", "One.en.vtt", "Other.ass"]))
        XCTAssertThrowsError(try list.selection(for: nested.appendingPathComponent("Hidden.mov")))
    }

    func testFolderRejectsOversizeWithoutReturningPartialChoices() async throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        try Data().write(to: folder.appendingPathComponent("Owned.mp4"))
        for i in 0..<512 { try Data().write(to: folder.appendingPathComponent("\(i).txt")) }
        do {
            _ = try await LocalMediaFolder.load(folder)
            XCTFail("Oversized folder returned partial choices")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("512"))
        }
    }

}
