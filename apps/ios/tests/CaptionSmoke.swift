import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

@main
struct CaptionSmoke {
    static func main() throws {
        let srt = """
        1
        00:00:01,100 --> 00:00:02,250
        Hello <i>world</i>

        2
        00:01:00,500 --> 00:01:02,000
        Second line
        """
        let srtCues = try CaptionParser.parse(Data(srt.utf8))
        precondition(srtCues.count == 2)
        precondition(srtCues[0].start == 1.1 && srtCues[0].end == 2.25)
        precondition(srtCues[0].text == "Hello world")
        precondition(srtCues[1].start == 60.5)

        precondition(CaptionTranscript.matchingIndices(in: srtCues, query: "  WORLD ") == [0])
        precondition(CaptionTranscript.matchingIndices(in: srtCues, query: "   ") == [0, 1])
        precondition(CaptionTranscript.matchingIndices(in: Array(repeating: srtCues[0], count: 5_001),
                                                       query: "world").count == 5_000)
        precondition(CaptionTranscript.seekTarget(for: srtCues[0], offset: 0.5, duration: 10) == 1.6)
        precondition(CaptionTranscript.seekTarget(for: srtCues[0], offset: -2, duration: 10) == nil)
        precondition(CaptionTranscript.seekTarget(for: srtCues[0], offset: 0, duration: .infinity) == nil)
        precondition(CaptionTranscript.seekTarget(for: srtCues[0], offset: 0, duration: 1.1) == nil)

        let overlap = CaptionCue(start: 1.5, end: 3, text: "Overlap")
        precondition(CaptionTranscript.activeIndex(in: [srtCues[0], overlap], at: 2, offset: 0.5) == 1)
        precondition(CaptionTranscript.activeIndex(in: [srtCues[0], overlap], at: 3.5, offset: 0.5) == nil)
        precondition(CaptionTranscript.activeIndex(in: srtCues, at: 2, offset: 1) == nil)
        precondition(CaptionTranscript.activeIndex(in: srtCues, at: .infinity, offset: 0) == nil)
        let lateCue = CaptionCue(start: 90, end: 92, text: "Second page")
        precondition(CaptionTranscript.activeIndex(in: Array(repeating: srtCues[0], count: 50) + [lateCue],
                                                   at: 91, offset: 0) == 50)

        // Real-world Files/SMB SRT files may be UTF-16LE or UTF-16BE.
        // Both must use an explicit BOM; legacy encoding guessing is forbidden.
        let multilingual = "1\n00:00:01,000 --> 00:00:02,000\n中文 UTF-16\n"
        for (bom, encoding) in [([UInt8]([0xFF, 0xFE]), String.Encoding.utf16LittleEndian),
                                ([UInt8]([0xFE, 0xFF]), String.Encoding.utf16BigEndian)] {
            var bytes = Data(bom)
            bytes.append(multilingual.data(using: encoding)!)
            let cues = try CaptionParser.parse(bytes)
            precondition(cues.count == 1 && cues[0].text == "中文 UTF-16")
        }
        let utf8BOM = Data([0xEF, 0xBB, 0xBF]) + Data(multilingual.utf8)
        let utf8BOMCues = try CaptionParser.parse(utf8BOM)
        precondition(utf8BOMCues.first?.text == "中文 UTF-16")
        for malformed in [Data([0xFF, 0xFE]), Data([0xFF, 0xFE, 0x31]),
                          Data([0xFE, 0xFF, 0xD8, 0x00]),
                          Data([0xFF, 0xFE, 0x00, 0xDC]),
                          Data([0xFF, 0xFE, 0x00, 0xD8, 0x31, 0x00]),
                          Data([0xD6, 0xD0])] {
            do {
                _ = try CaptionParser.parse(malformed)
                fatalError("Malformed or unsupported encoding accepted")
            } catch CaptionError.invalidEncoding {}
        }
        do {
            _ = try CaptionParser.parse(multilingual.data(using: .utf16LittleEndian)!)
            fatalError("BOM-less UTF-16 was accepted")
        } catch CaptionError.invalidEncoding {}

        // Legacy Simplified Chinese bytes are never guessed in Unicode mode.
        let gb18030 = Data("1\n00:00:01,000 --> 00:00:02,000\n".utf8) +
            Data([0xD6, 0xD0, 0xCE, 0xC4]) + Data("\n".utf8)
        do {
            _ = try CaptionParser.parse(gb18030)
            fatalError("Implicit GB18030 fallback accepted")
        } catch CaptionError.invalidEncoding {}
        let gbCues = try CaptionParser.parse(gb18030, encoding: .gb18030)
        precondition(gbCues.first?.text == "中文")
        for invalid in [Data([0x81]), Data([0xFF]), Data([0xFF, 0xFE, 0x31, 0x00]), utf8BOM] {
            do {
                _ = try CaptionParser.parse(invalid, encoding: .gb18030)
                fatalError("Malformed or BOM-marked GB18030 input accepted")
            } catch CaptionError.invalidEncoding {}
        }

        let vtt = """
        WEBVTT

        00:00:02.000 --> 00:00:05.000 align:start
        VTT caption
        """
        let vttCues = try CaptionParser.parse(Data(vtt.utf8))
        precondition(vttCues.count == 1 && vttCues[0].text == "VTT caption")

        // Exporters sometimes omit the empty line after the WEBVTT header.
        // The first cue must not disappear merely because it shares a block.
        let compactVtt = "WEBVTT\n00:00:01.000 --> 00:00:02.000\nFirst cue\n"
        let compactCues = try CaptionParser.parse(Data(compactVtt.utf8))
        precondition(compactCues.count == 1 && compactCues[0].text == "First cue")
        let titledVtt = "WEBVTT - exported\nfirst-cue\n00:00:03.000 --> 00:00:04.000\nSecond cue"
        let titledCues = try CaptionParser.parse(Data(titledVtt.utf8))
        precondition(titledCues.count == 1 && titledCues[0].text == "Second cue")
        do {
            _ = try CaptionParser.parse(Data("WEBVTT".utf8))
            fatalError("Header-only WebVTT accepted as a cue")
        } catch CaptionError.invalidTimeline {}

        // A literal ASS section marker in a timed cue is not an ASS document.
        let literalEvents = "1\n00:00:01,000 --> 00:00:02,000\n[Events]\n"
        let literalCues = try CaptionParser.parse(Data(literalEvents.utf8))
        precondition(literalCues.first?.text == "[Events]")

        let ass = """
        [Script Info]
        Title: authorized fixture
        [Events]
        Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
        Dialogue: 0,0:00:01.20,0:00:03.45,Default,,0,0,0,,{\\i1}Hello, <world>\\Nsecond line
        Dialogue: 0,0:60:00.00,0:61:00.00,Default,,0,0,0,,bad
        """
        let assCues = try CaptionParser.parse(Data(ass.utf8))
        precondition(assCues.count == 1)
        precondition(assCues[0].start == 1.2 && assCues[0].end == 3.45)
        precondition(assCues[0].text == "Hello, <world>\nsecond line")
        precondition(CaptionParser.activeText(assCues, at: 2) == "Hello, <world>\nsecond line")
        let styledAss = #"""
        [Script Info]
        Title: synthetic styled captions
        [Events]
        Format: Start, End, Style, Text
        Dialogue: 0:00:01.00,0:00:04.00,Caption,{\pos(10,20)}<b>Literal, not markup</b>
        Dialogue: 0:00:02.00,0:00:03.00,Unknown,Unstyled overlap
        [V4+ Styles]
        Format: Italic, Name, Fontname, Bold, Underline
        Style: -1,Caption,customfont,1,-1
        Style: -1,Malformed,missing fields
        """#
        let styledCues = try CaptionParser.parse(Data(styledAss.utf8))
        let styled = CaptionStyle(bold: true, italic: true, underline: true)
        let active = CaptionParser.activeLines(styledCues, at: 3.5, offset: 1)
        precondition(active == [
            CaptionDisplayLine(text: "<b>Literal, not markup</b>", style: styled),
            CaptionDisplayLine(text: "Unstyled overlap", style: CaptionStyle())
        ])
        precondition(CaptionParser.activeLines(styledCues, at: 4).isEmpty)
        precondition(srtCues[0].style == CaptionStyle() && vttCues[0].style == CaptionStyle())
        let legacy = #"""
        [V4 Styles]
        Format: Name, Bold, Italic
        Style: Legacy,0,-1
        [Events]
        Format: Start,End,Style,Text
        Dialogue: 0:00:01.00,0:00:02.00,Legacy,Plain text
        """#
        let legacyCues = try CaptionParser.parse(Data(legacy.utf8))
        precondition(legacyCues[0].style == CaptionStyle(italic: true))
        let strikeoutAss = #"""
        [V4+ Styles]
        Format: Name, StrikeOut, Underline
        Style: Marked,-1,0
        [Events]
        Format: Start, End, Style, Text
        Dialogue: 0:00:01.00,0:00:02.00,Marked,Old{\s0}New{\s1\u1}Both{\r}Old again
        Dialogue: 0:00:03.00,0:00:04.00,Unknown,Plain{\s1\unsupported} still plain
        """#
        let strikeoutCues = try CaptionParser.parse(Data(strikeoutAss.utf8))
        precondition(strikeoutCues.count == 2)
        let strikeout = CaptionStyle(strikeout: true)
        precondition(strikeoutCues[0].style == strikeout)
        precondition(strikeoutCues[0].runs == [
            CaptionRun(text: "Old", style: strikeout),
            CaptionRun(text: "New", style: CaptionStyle()),
            CaptionRun(text: "Both", style: CaptionStyle(underline: true, strikeout: true)),
            CaptionRun(text: "Old again", style: strikeout)
        ])
        precondition(strikeoutCues[1].runs == [CaptionRun(text: "Plain still plain", style: CaptionStyle())])

        let inlineAss = #"""
        [V4+ Styles]
        Format: Name,Bold,Italic,Underline
        Style: Owned,-1,0,0
        [Events]
        Format: Start,End,Style,Text
        Dialogue: 0:00:01.00,0:00:03.00,Owned,Base{\b0\i1\u1}Emphasis{\t(0,100,\b1)} <literal>{\r}Restored
        Dialogue: 0:00:01.50,0:00:02.50,Owned,{\pos(10,20)\i1}Other cue
        """#
        let inlineCues = try CaptionParser.parse(Data(inlineAss.utf8))
        let inlineLines = CaptionParser.activeLines(inlineCues, at: 2.5, offset: 0.5)
        precondition(inlineLines.first?.runs == [
            CaptionRun(text: "Base", style: CaptionStyle(bold: true)),
            CaptionRun(text: "Emphasis <literal>", style: CaptionStyle(italic: true, underline: true)),
            CaptionRun(text: "Restored", style: CaptionStyle(bold: true))
        ])
        precondition(inlineLines.last?.runs == [CaptionRun(text: "Other cue", style: CaptionStyle(bold: true))])
        precondition(CaptionParser.activeText(inlineCues, at: 2) == "BaseEmphasis <literal>Restored\nOther cue")
        // Alignment belongs to the cue, even when text styling resets within it.
        let positionedAss = #"""
        [V4 Styles]
        Format: Name,Alignment
        Style: Legacy,5
        [V4+ Styles]
        Format: Name,Alignment,Bold
        Style: Top,7,-1
        Style: Invalid,99,0
        [Events]
        Format: Start,End,Style,Text
        Dialogue: 0:00:01.00,0:00:04.00,Top,Top left
        Dialogue: 0:00:01.50,0:00:04.00,Top,{\an2}{\an6\i1}Middle right{\r} still
        Dialogue: 0:00:02.00,0:00:04.00,Top,{\t(0,5,\an3)}{\pos(1,2)\an4}{\an99}Top unchanged
        Dialogue: 0:00:02.10,0:00:04.00,Invalid,Unpositioned
        Dialogue: 0:00:03.00,0:00:04.00,Legacy,Legacy
        """#
        let positioned = try CaptionParser.parse(Data(positionedAss.utf8))
        precondition(positioned.map(\.alignment) == [.topLeft, .middleRight, .topLeft, nil, .topLeft])
        let positionedLines = CaptionParser.activeLines(positioned, at: 3, offset: 0.5)
        precondition(positionedLines.map(\.alignment) == [.topLeft, .middleRight, .topLeft, nil])
        precondition(positionedLines[1].runs == [
            CaptionRun(text: "Middle right", style: CaptionStyle(bold: true, italic: true)),
            CaptionRun(text: " still", style: CaptionStyle(bold: true))
        ])
        for (index, anchor) in CaptionAlignment.allCases.enumerated() {
            precondition(anchor.rawValue == index + 1 && anchor.row == index / 3 && anchor.column == index % 3)
        }
        let allAnchors = (1...9).map { "Dialogue: 0:00:01.00,0:00:02.00,{\\an\($0)}Align" }
        let allAnchorsSource = (["[Events]", "Format: Start,End,Text"] + allAnchors).joined(separator: "\n")
        let anchorCues = try CaptionParser.parse(Data(allAnchorsSource.utf8))
        precondition(Set(anchorCues.compactMap(\.alignment)) == Set(CaptionAlignment.allCases))
        let legacyCodes = [1, 2, 3, 9, 10, 11, 5, 6, 7]
        let legacyStyles = legacyCodes.map { "Style: S\($0),\($0)" }
        let legacyDialogues = legacyCodes.enumerated().flatMap { i, code in
            let start = String(format: "%02d", i * 2 + 1)
            let end = String(format: "%02d", i * 2 + 2)
            return [
                "Dialogue: 0:00:\(start).00,0:00:\(end).00,S\(code),Style",
                "Dialogue: 0:00:\(start).50,0:00:\(end).00,S2,{\\a\(code)\\an9}Inline",
            ]
        }
        let legacySource = (["[V4 Styles]", "Format: Name,Alignment"] + legacyStyles +
            ["[Events]", "Format: Start,End,Style,Text"] + legacyDialogues + [
                #"Dialogue: 0:00:21.00,0:00:22.00,S2,{\a8}Quirk"#,
                #"Dialogue: 0:00:23.00,0:00:24.00,S11,{\a0\i1}{\t(0,5,\a3)}Untouched"#,
            ]).joined(separator: "\n")
        let legacyAlignmentCues = try CaptionParser.parse(Data(legacySource.utf8))
        let expectedLegacy = CaptionAlignment.allCases.flatMap { [$0, $0] } + [.topLeft, .middleRight]
        precondition(legacyAlignmentCues.compactMap(\.alignment) == expectedLegacy)
        precondition(legacyAlignmentCues.last?.runs == [CaptionRun(text: "Untouched", style: CaptionStyle())])
        let absoluteAss = #"""
        [Script Info]
        PlayResX: 640
        PlayResY: 360
        [V4+ Styles]
        Format: Name,Alignment
        Style: Left,7
        [Events]
        Format: Start,End,Style,Text
        Dialogue: 0:00:01.00,0:00:03.00,Left,{\an6\pos(480, 90)\i1}Sign
        Dialogue: 0:00:01.50,0:00:03.00,Missing,{\pos(320.5,270)}No named anchor
        Dialogue: 0:00:02.00,0:00:03.00,Left,{\pos(641,12)\an8}{\t(0,5,\pos(2,3))}{\move(1,2,3,4)}Fallback
        """#
        let absoluteCues = try CaptionParser.parse(Data(absoluteAss.utf8))
        let absoluteLines = CaptionParser.activeLines(absoluteCues, at: 3, offset: 0.75)
        precondition(absoluteLines.map(\.position) == [
            CaptionPosition(x: 0.75, y: 0.25),
            CaptionPosition(x: 320.5 / 640, y: 0.75), nil
        ])
        precondition(absoluteLines.map(\.alignment) == [.middleRight, nil, .topLeft])
        precondition(absoluteLines[0].runs == [CaptionRun(text: "Sign", style: CaptionStyle(italic: true))])
        for invalid in ["PlayResX: 0", "PlayResX: 16385", "PlayResX: +640", "PlayResX: 640\nPlayResX: 640", "Title: Missing"] {
            let invalidFile = absoluteAss.replacingOccurrences(of: "PlayResX: 640", with: invalid)
            let invalidCues = try CaptionParser.parse(Data(invalidFile.utf8))
            precondition(invalidCues.allSatisfy { $0.position == nil })
            precondition(invalidCues[0].alignment == .topLeft)
        }
        // Portrait fullscreen must position landscape subtitles on the picture,
        // not in the letterbox. Cropping retains the cropped source coordinates.
        let landscapeVideo = CGSize(width: 1920, height: 1080)
        let portraitSurface = CGRect(x: 12, y: 20, width: 400, height: 800)
        let sample = CaptionPosition(x: 0.75, y: 0.25)
        let fitted = CaptionVideoFit.fit.videoRect(in: portraitSurface, presentationSize: landscapeVideo)
        precondition(fitted == CGRect(x: 12, y: 307.5, width: 400, height: 225))
        precondition(sample.projected(in: fitted) == CGPoint(x: 312, y: 363.75))
        let cropped = CaptionVideoFit.crop.videoRect(in: portraitSurface, presentationSize: landscapeVideo)
        precondition(cropped.minX < portraitSurface.minX && cropped.maxX > portraitSurface.maxX)
        precondition(abs(sample.projected(in: cropped).x - 567.5555555556) < 0.0001)
        precondition(abs(sample.projected(in: cropped).y - 220) < 0.0001)
        let stretched = CaptionVideoFit.stretch.videoRect(in: portraitSurface, presentationSize: landscapeVideo)
        precondition(stretched == portraitSurface && sample.projected(in: stretched) == CGPoint(x: 312, y: 220))
        precondition(CaptionVideoFit.fit.videoRect(in: portraitSurface, presentationSize: .zero) == portraitSurface)
        let landscapeSurface = CGRect(x: 0, y: 0, width: 800, height: 400)
        let portraitVideo = CGSize(width: 1080, height: 1920)
        precondition(CaptionVideoFit.fit.videoRect(in: landscapeSurface, presentationSize: portraitVideo)
                     == CGRect(x: 287.5, y: 0, width: 225, height: 400))
        let longInline = inlineAss.replacingOccurrences(of: "Base", with: String(repeating: "字", count: 1_996))
        let limited = try CaptionParser.parse(Data(longInline.utf8))
        precondition(limited[0].text.count == 2_000 && limited[0].runs.last?.text == "Emph")
        let overlapLimit = [
            CaptionCue(start: 1, end: 4, text: String(repeating: "甲", count: 1_990)),
            inlineCues[0]
        ]
        let clipped = CaptionParser.activeLines(overlapLimit, at: 2)
        precondition(clipped.last?.text == "BaseEmpha")
        precondition(clipped.last?.runs.last?.style == CaptionStyle(italic: true, underline: true))
        let denseOverrides = "[Events]\nFormat: Start,End,Text\nDialogue: 0:00:01.00,0:00:02.00," +
            String(repeating: #"{\b1}"#, count: 80_000) + #"{\b0}Visible"#
        let denseCues = try CaptionParser.parse(Data(denseOverrides.utf8))
        precondition(denseCues[0].runs == [CaptionRun(text: "Visible", style: CaptionStyle(bold: true))])
        do {
            _ = try CaptionParser.parse(Data("[Events]\nFormat: Start, End, Text\nDialogue: 0:00:02.00,0:00:01.00,invalid".utf8))
            fatalError("Invalid ASS timing accepted")
        } catch CaptionError.invalidTimeline {}

        do {
            _ = try CaptionParser.parse(Data("bad".utf8))
            fatalError("Malformed captions accepted")
        } catch CaptionError.invalidTimeline {}

        do {
            _ = try CaptionParser.parse(Data(repeating: 65, count: 1_048_577))
            fatalError("Oversized caption accepted")
        } catch CaptionError.tooLarge {}

        // Positive offset delays text; negative offset advances it.
        precondition(CaptionParser.activeText(srtCues, at: 1.5) == "Hello world")
        precondition(CaptionParser.activeText(srtCues, at: 1.5, offset: 1) == "")
        precondition(CaptionParser.activeText(srtCues, at: 2.5, offset: 1) == "Hello world")
        precondition(CaptionParser.activeText(srtCues, at: 0.5, offset: -1) == "Hello world")
        precondition(CaptionParser.activeText(srtCues, at: 2.25) == "")
        precondition(CaptionParser.activeText(srtCues, at: .infinity) == "")
        precondition(CaptionParser.activeText(srtCues, at: 1.5, offset: 11) == "")

        let overlapping = """
        WEBVTT

        00:00:01.000 --> 00:00:04.000
        First language

        00:00:02.000 --> 00:00:03.000
        Second language
        """
        let overlapCues = try CaptionParser.parse(Data(overlapping.utf8))
        precondition(CaptionParser.activeText(overlapCues, at: 2.5) == "First language\nSecond language")
        precondition(CaptionParser.activeText(overlapCues, at: 3) == "First language")
        precondition(CaptionParser.activeText(overlapCues, at: 4).isEmpty)
        precondition(CaptionParser.activeText(overlapCues, at: 3.5, offset: 1) == "First language\nSecond language")
        precondition(CaptionParser.activeText(overlapCues, at: 1.5, offset: -1) == "First language\nSecond language")
        let crowded = (1...6).map { CaptionCue(start: 1, end: 4, text: "Line \($0)") }
        precondition(CaptionParser.activeText(crowded, at: 2) == "Line 1\nLine 2\nLine 3\nLine 4")
        let long = [CaptionCue(start: 1, end: 4, text: String(repeating: "甲", count: 1_500)),
                    CaptionCue(start: 1, end: 4, text: String(repeating: "乙", count: 1_500))]
        precondition(CaptionParser.activeText(long, at: 2).count == 2_000)

        let entities = "WEBVTT\n00:00:00.000 --> 00:00:01.000\n&#x1F642; &#X41; &#66; &#0; &quot;word&quot; &amp;#65; &amp;lt;"
        let decoded = try CaptionParser.parse(Data(entities.utf8))
        precondition(decoded.first?.text == "🙂 A B &#0; \"word\" &#65; &lt;")
        let ttml = """
        <?xml version="1.0" encoding="UTF-16"?>
        <t:tt xmlns:t="http://www.w3.org/ns/ttml"><t:body><t:div>
          <t:p begin="00:00:02.00" end="4s">Overlap</t:p>
          <t:p begin="1250ms" dur="1.5s" end="6s">Owned <t:span>&lt;b&gt; &amp; sky</t:span><t:br/>Second</t:p>
          <t:p begin="1s" end="4s"><t:span begin="1s">Timed span</t:span></t:p>
          <t:p begin="00:00:00:12" end="4s">Frame time</t:p>
          <t:div begin="1s"><t:p begin="1s" end="2s">Inherited</t:p></t:div>
        </t:div></t:body></t:tt>
        """
        let ttmlCues = try CaptionParser.parse(ttml.data(using: .utf16)!)
        precondition(ttmlCues.count == 2)
        precondition(ttmlCues[0].start == 1.25 && ttmlCues[0].end == 2.75)
        precondition(ttmlCues[0].text == "Owned <b> & sky\nSecond")
        precondition(CaptionParser.activeText(ttmlCues, at: 3.25, offset: 1) == "Owned <b> & sky\nSecond\nOverlap")
        let malformedTTML = [
            "<settings/>",
            ttml.replacingOccurrences(of: "</t:body>", with: ""),
            "<!DOCTYPE tt>" + ttml,
            ttml.replacingOccurrences(of: "xmlns:t=", with: #"xmlns:ttp="http://www.w3.org/ns/ttml#parameter" ttp:timeBase="smpte" xmlns:t="#)
        ]
        for bad in malformedTTML {
            do {
                _ = try CaptionParser.parse(bad.data(using: .utf16)!)
                fatalError("Unsupported XML subtitle accepted")
            } catch CaptionError.invalidTimeline {}
        }
        print("TV-Next caption parser smoke tests passed")
    }
}
