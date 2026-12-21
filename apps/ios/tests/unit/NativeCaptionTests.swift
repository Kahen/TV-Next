import Foundation
import XCTest
@testable import TVNext

final class NativeCaptionTests: XCTestCase {
    func testNumericAndNamedEntitiesInWebVTTAndSRT() throws {
        let vtt = """
        WEBVTT

        00:00:01.000 --> 00:00:03.000
        &#20013;&#x6587; &quot;Hi&quot; &apos;ok&apos; &nbsp; &#x1F600;
        """
        XCTAssertEqual(try CaptionParser.parse(Data(vtt.utf8)).first?.text,
                       "中文 \"Hi\" 'ok' \u{00A0} 😀")
        let srt = "1\n00:00:01,000 --> 00:00:03,000\n&#65; &amp; &#x42;\n"
        XCTAssertEqual(try CaptionParser.parse(Data(srt.utf8)).first?.text, "A & B")
    }

    func testMalformedNumericEntitiesRemainLiteralAndCannotInjectControls() throws {
        let text = """
        WEBVTT

        00:00:01.000 --> 00:00:03.000
        &#0; &#xD800; &#99999999; &#xZZ; &#10; &#x110000;
        """
        XCTAssertEqual(try CaptionParser.parse(Data(text.utf8)).first?.text,
                       "&#0; &#xD800; &#99999999; &#xZZ; &#10; &#x110000;")
    }

    func testBOMMarkedUTF16BothEndiannessesAndMalformedSurrogates() throws {
        let srt = "1\n00:00:01,000 --> 00:00:02,000\n中文字幕\n"
        for (bom, encoding) in [([UInt8]([0xFF, 0xFE]), String.Encoding.utf16LittleEndian),
                                ([UInt8]([0xFE, 0xFF]), String.Encoding.utf16BigEndian)] {
            var data = Data(bom)
            data.append(try XCTUnwrap(srt.data(using: encoding)))
            XCTAssertEqual(try CaptionParser.parse(data).first?.text, "中文字幕")
        }
        for invalid in [Data([0xFF, 0xFE]), Data([0xFF, 0xFE, 0x31]),
                        Data([0xFF, 0xFE, 0x00, 0xD8]),
                        Data([0xFE, 0xFF, 0xDC, 0x00])] {
            XCTAssertThrowsError(try CaptionParser.parse(invalid)) { error in
                guard case CaptionError.invalidEncoding = error else {
                    return XCTFail("Unexpected error: \(error)")
                }
            }
        }
        XCTAssertThrowsError(try CaptionParser.parse(Data([0xD6, 0xD0]))) { error in
            guard case CaptionError.invalidEncoding = error else {
                return XCTFail("Legacy charset should remain unsupported: \(error)")
            }
        }
    }

    func testExplicitGB18030ChineseCaptionsAndMalformedBytes() throws {
        let data = Data("1\n00:00:01,000 --> 00:00:02,000\n".utf8) +
            Data([0xD6, 0xD0, 0xCE, 0xC4]) + Data("\n".utf8)
        XCTAssertThrowsError(try CaptionParser.parse(data))
        XCTAssertEqual(try CaptionParser.parse(data, encoding: .gb18030),
                       [CaptionCue(start: 1, end: 2, text: "中文")])
        for malformed in [Data([0x81]), Data([0xFF]), Data([0xFF, 0xFE, 0x31, 0x00]),
                          Data([0xEF, 0xBB, 0xBF]) + data] {
            XCTAssertThrowsError(try CaptionParser.parse(malformed, encoding: .gb18030)) { error in
                guard case CaptionError.invalidEncoding = error else {
                    return XCTFail("Expected strict legacy decode failure: \(error)")
                }
            }
        }
    }

    func testOverlappingVTTDoesNotDropTheSecondLanguage() throws {
        let text = """
        WEBVTT

        00:00:01.000 --> 00:00:04.000
        First language

        00:00:02.000 --> 00:00:03.000
        Second language
        """
        let cues = try CaptionParser.parse(Data(text.utf8))
        XCTAssertEqual(CaptionParser.activeText(cues, at: 1), "First language")
        XCTAssertEqual(CaptionParser.activeText(cues, at: 2), "First language\nSecond language")
        XCTAssertEqual(CaptionParser.activeText(cues, at: 3), "First language")
        XCTAssertEqual(CaptionParser.activeText(cues, at: 4), "")
        XCTAssertEqual(CaptionParser.activeText(cues, at: 3.5, offset: 1), "First language\nSecond language")
        XCTAssertEqual(CaptionParser.activeText(cues, at: 1.5, offset: -1), "First language\nSecond language")
    }

    func testSRTAndWebVTTLiteralEventsTextDoesNotSwitchToASS() throws {
        let srt = """
        1
        00:00:01,000 --> 00:00:02,000
        First line
        [Events]
        Final line
        """
        XCTAssertEqual(try CaptionParser.parse(Data(srt.utf8)).first?.text,
                       "First line\n[Events]\nFinal line")
        let vtt = """
        WEBVTT

        00:00:01.000 --> 00:00:02.000
        [Events]
        """
        XCTAssertEqual(try CaptionParser.parse(Data(vtt.utf8)).first?.text, "[Events]")
    }

    func testASSHeaderAfterWhitespaceOnlyLinesStillParses() throws {
        let ass = """
         

        \t
        [Script Info]
        Title: whitespace header
        [Events]
        Format: Start, End, Text
        Dialogue: 0:00:01.00,0:00:02.00,Working
        """
        XCTAssertEqual(try CaptionParser.parse(Data(ass.utf8)).first?.text, "Working")
    }

    func testASSHeaderDetectionAcceptsScriptInfoAndRejectsInvalidDialogue() throws {
        let ass = """
        [Script Info]
        Title: Owned captions
        [Events]
        Format: Start, End, Text
        Dialogue: 0:00:01.00,0:00:02.00,Working
        """
        XCTAssertEqual(try CaptionParser.parse(Data(ass.utf8)).first?.text, "Working")
        let invalid = """
        [Events]
        Format: Start, End, Text
        Dialogue: bad,bad,Invalid
        """
        XCTAssertThrowsError(try CaptionParser.parse(Data(invalid.utf8))) { error in
            guard case CaptionError.invalidTimeline = error else {
                return XCTFail("Expected invalid ASS timeline: \(error)")
            }
        }
    }

    func testOverlappingASSDialogueUsesTheSameBoundedTextOverlay() throws {
        let text = """
        [Events]
        Format: Start, End, Text
        Dialogue: 0:00:01.00,0:00:03.00,First\\Nline
        Dialogue: 0:00:02.00,0:00:04.00,{\\i1}Second, with comma
        """
        let cues = try CaptionParser.parse(Data(text.utf8))
        XCTAssertEqual(CaptionParser.activeText(cues, at: 2.5), "First\nline\nSecond, with comma")
        XCTAssertEqual(CaptionParser.activeText(cues, at: 3), "Second, with comma")
        XCTAssertEqual(CaptionParser.activeText(cues, at: 4), "")
    }

    func testASSPrimaryColourAndInlineOverridesPreserveChannelOrderAndOpacity() throws {
        let text = #"""
        [V4+ Styles]
        Format: Name, PrimaryColour, Bold
        Style: Named,&H80223344,-1
        [Events]
        Format: Start, End, Style, Text
        Dialogue: 0:00:01.00,0:00:04.00,Named,Base{\c&H112233&\b0}Changed{\1c&HFF0000&}Blue{\1c}Colour reset{\r}Style reset
        """#
        let runs = try XCTUnwrap(CaptionParser.activeLines(CaptionParser.parse(Data(text.utf8)), at: 2).first).runs
        XCTAssertEqual(runs.map(\.text), ["Base", "Changed", "Blue", "Colour reset", "Style reset"])
        XCTAssertEqual(runs.map(\.style.bold), [true, false, false, false, true])
        XCTAssertEqual(runs.map { $0.style.foreground?.red }, [0x44, 0x33, 0, 0x44, 0x44])
        XCTAssertEqual(runs.map { $0.style.foreground?.green }, [0x33, 0x22, 0, 0x33, 0x33])
        XCTAssertEqual(runs.map { $0.style.foreground?.blue }, [0x22, 0x11, 255, 0x22, 0x22])
        XCTAssertEqual(runs.map { $0.style.foreground?.opacity }, [127, 127, 127, 127, 127])
    }

    func testASSForegroundAlphaComposesWithColourAndResetsIndependently() throws {
        let text = #"""
        [V4+ Styles]
        Format: Name, PrimaryColour
        Style: Tinted,&H80112233
        [Events]
        Format: Start, End, Style, Text
        Dialogue: 0:00:01.00,0:00:03.00,Tinted,Base{\alpha&HFF&}Hidden{\c&H0000ff&}Red hidden{\1a&H00&}Red opaque{\1a}Red default{\alpha&H40\c}Tint reduced{\r}Base again
        Dialogue: 0:00:04.00,0:00:06.00,Unknown,Plain{\b1\1a&Hzz&} still plain{\1a&h80}White{\alpha}Plain again
        """#
        let cues = try CaptionParser.parse(Data(text.utf8))
        let runs = try XCTUnwrap(CaptionParser.activeLines(cues, at: 2).first).runs
        XCTAssertEqual(runs.map(\.text), ["Base", "Hidden", "Red hidden", "Red opaque",
                                           "Red default", "Tint reduced", "Base again"])
        XCTAssertEqual(runs.map { $0.style.foreground?.opacity }, [127, 0, 0, 255, 127, 191, 127])
        XCTAssertEqual(runs.map { $0.style.foreground?.red }, [0x33, 0x33, 255, 255, 255, 0x33, 0x33])
        let unstyled = try XCTUnwrap(CaptionParser.activeLines(cues, at: 5).first).runs
        XCTAssertEqual(unstyled.map(\.text), ["Plain still plain", "White", "Plain again"])
        XCTAssertEqual(unstyled.map { $0.style.foreground?.opacity }, [nil, 127, nil])
        XCTAssertEqual(unstyled.map { $0.style.foreground?.blue }, [nil, 255, nil])
        XCTAssertTrue(unstyled.allSatisfy { !$0.style.bold })
    }

    func testASSMalformedColourDoesNotApplyAndPlainTextKeepsDefault() throws {
        let text = #"""
        [V4+ Styles]
        Format: Name, PrimaryColour
        Style: Bad,&H12345g
        [Events]
        Format: Start, End, Style, Text
        Dialogue: 0:00:01.00,0:00:03.00,Bad,Plain{\b1\c&H0000ZZ&}bad{\c&H0000ff&}Red{\c}Default
        """#
        let runs = try XCTUnwrap(CaptionParser.activeLines(CaptionParser.parse(Data(text.utf8)), at: 2).first).runs
        XCTAssertEqual(runs.map(\.text), ["Plainbad", "Red", "Default"])
        XCTAssertTrue(runs.allSatisfy { !$0.style.bold })
        XCTAssertEqual(runs.map { $0.style.foreground?.red }, [nil, 255, nil])
        XCTAssertEqual(runs.map { $0.style.foreground?.blue }, [nil, 0, nil])
        XCTAssertEqual(runs.map { $0.style.foreground?.opacity }, [nil, 255, nil])
    }

    func testCrowdedAndLongOverlapsCannotGrowTheOverlayWithoutBound() {
        let crowded = (1...100).map { CaptionCue(start: 1, end: 3, text: "Line \($0)") }
        XCTAssertEqual(CaptionParser.activeText(crowded, at: 2), "Line 1\nLine 2\nLine 3\nLine 4")
        let long = [CaptionCue(start: 1, end: 3, text: String(repeating: "甲", count: 1_500)),
                    CaptionCue(start: 1, end: 3, text: String(repeating: "乙", count: 1_500))]
        XCTAssertEqual(CaptionParser.activeText(long, at: 2), String(repeating: "甲", count: 1_500) + "\n" + String(repeating: "乙", count: 499))
    }

    func testSRTOverlapStillHonorsFiniteOffsetValidation() throws {
        let text = """
        1
        00:00:01,000 --> 00:00:04,000
        First

        2
        00:00:02,000 --> 00:00:03,000
        Second
        """
        let cues = try CaptionParser.parse(Data(text.utf8))
        XCTAssertEqual(CaptionParser.activeText(cues, at: 2.5), "First\nSecond")
        XCTAssertEqual(CaptionParser.activeText(cues, at: .nan), "")
        XCTAssertEqual(CaptionParser.activeText(cues, at: .infinity), "")
        XCTAssertEqual(CaptionParser.activeText(cues, at: 2.5, offset: .nan), "")
        XCTAssertEqual(CaptionParser.activeText(cues, at: 2.5, offset: 11), "")
    }
}
