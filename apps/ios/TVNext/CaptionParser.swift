import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif
import CoreFoundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// Explicit selected-file charset choice. Never infer legacy encodings from arbitrary bytes.
enum CaptionTextEncoding: String, Sendable {
    case unicode
    case gb18030
}

struct CaptionForeground: Equatable {
    let red: UInt8
    let green: UInt8
    let blue: UInt8
    let opacity: UInt8

    fileprivate init(assBGR value: UInt32, alpha: UInt8) {
        red = UInt8(truncatingIfNeeded: value)
        green = UInt8(truncatingIfNeeded: value >> 8)
        blue = UInt8(truncatingIfNeeded: value >> 16)
        opacity = 255 - alpha // ASS transparency is inverted.
    }

    fileprivate func withASSAlpha(_ alpha: UInt8) -> CaptionForeground {
        let bgr = UInt32(red) | (UInt32(green) << 8) | (UInt32(blue) << 16)
        return CaptionForeground(assBGR: bgr, alpha: alpha)
    }
}

struct CaptionStyle: Equatable {
    var bold = false
    var italic = false
    var underline = false
    var strikeout = false
    var foreground: CaptionForeground? = nil
}

struct CaptionRun: Equatable {
    let text: String
    let style: CaptionStyle
}

enum CaptionAlignment: Int, CaseIterable {
    case bottomLeft = 1, bottomCenter, bottomRight
    case middleLeft, middleCenter, middleRight
    case topLeft, topCenter, topRight

    var row: Int { (rawValue - 1) / 3 }
    var column: Int { (rawValue - 1) % 3 }
}

/// Fractional position in the playback surface; values are validated at parse time.
struct CaptionPosition: Hashable {
    let x: Double
    let y: Double

    func projected(in video: CGRect) -> CGPoint {
        CGPoint(x: video.minX + CGFloat(x) * video.width, y: video.minY + CGFloat(y) * video.height)
    }
}

/// Matches the AVKit picture fit modes without depending on AVKit in parser tests.
enum CaptionVideoFit: Equatable {
    case fit, stretch, crop

    func videoRect(in surface: CGRect, presentationSize: CGSize) -> CGRect {
        guard self != .stretch, surface.width.isFinite, surface.height.isFinite,
              surface.width > 0, surface.height > 0,
              presentationSize.width.isFinite, presentationSize.height.isFinite,
              presentationSize.width > 0, presentationSize.height > 0 else { return surface }
        let scaleX = surface.width / presentationSize.width
        let scaleY = surface.height / presentationSize.height
        let scale = self == .crop ? max(scaleX, scaleY) : min(scaleX, scaleY)
        let width = presentationSize.width * scale
        let height = presentationSize.height * scale
        guard width.isFinite, height.isFinite, width > 0, height > 0 else { return surface }
        return CGRect(x: surface.midX - width / 2, y: surface.midY - height / 2,
                      width: width, height: height)
    }
}

struct CaptionDisplayLine: Equatable {
    let runs: [CaptionRun]
    var text: String { runs.map(\.text).joined() }

    let alignment: CaptionAlignment?
    let position: CaptionPosition?

    init(runs: [CaptionRun], alignment: CaptionAlignment? = nil, position: CaptionPosition? = nil) {
        self.runs = runs
        self.alignment = alignment
        self.position = position
    }
    init(text: String, style: CaptionStyle) {
        self.init(runs: [CaptionRun(text: text, style: style)])
    }
}

struct CaptionCue: Equatable {
    let start: TimeInterval
    let end: TimeInterval
    let runs: [CaptionRun]
    var text: String { runs.map(\.text).joined() }
    let style: CaptionStyle
    let alignment: CaptionAlignment?
    let position: CaptionPosition?

    init(start: TimeInterval, end: TimeInterval, text: String, style: CaptionStyle = CaptionStyle()) {
        self.init(start: start, end: end, runs: [CaptionRun(text: text, style: style)], style: style)
    }

    init(start: TimeInterval, end: TimeInterval, runs: [CaptionRun], style: CaptionStyle,
         alignment: CaptionAlignment? = nil, position: CaptionPosition? = nil) {
        self.start = start
        self.end = end
        self.runs = runs
        self.style = style
        self.alignment = alignment
        self.position = position
    }
}

enum CaptionTranscript {
    static let limit = 5_000
    static let pageSize = 50

    static func matchingIndices(in cues: [CaptionCue], query: String) -> [Int] {
        let needle = String(query.prefix(120)).trimmingCharacters(in: .whitespacesAndNewlines)
        return cues.prefix(limit).indices.filter {
            needle.isEmpty || cues[$0].text.localizedCaseInsensitiveContains(needle)
        }
    }

    static func activeIndex(in cues: [CaptionCue], at time: TimeInterval, offset: TimeInterval) -> Int? {
        let clock = time - offset
        guard time.isFinite, time >= 0, clock.isFinite else { return nil }
        var result: Int?
        var lastStart = -TimeInterval.infinity
        for (index, cue) in cues.prefix(limit).enumerated() {
            if cue.start.isFinite, cue.end.isFinite,
               cue.start <= clock, clock < cue.end, cue.start >= lastStart {
                result = index
                lastStart = cue.start
            }
        }
        return result
    }

    static func seekTarget(for cue: CaptionCue, offset: TimeInterval, duration: TimeInterval) -> TimeInterval? {
        let target = cue.start + offset
        guard target.isFinite, target >= 0, duration.isFinite, duration > 0,
              duration < 604_800, target < duration else { return nil }
        return target
    }
}

enum CaptionError: LocalizedError {
    case empty
    case tooLarge
    case invalidEncoding
    case invalidTimeline
    case unavailableFile

    var errorDescription: String? {
        switch self {
        case .empty: return "字幕文件为空。"
        case .tooLarge: return "字幕文件超过 1 MiB。"
        case .invalidEncoding: return "字幕编码无效：默认支持 UTF-8 / 带 BOM 的 UTF-16；旧字幕请在导入前手动选择 GB18030。"
        case .invalidTimeline: return "未识别有效的字幕时间轴；仅支持基础 SRT / WebVTT / ASS / SSA / TTML 文本字幕。"
        case .unavailableFile: return "无法读取文件 App 或 SMB 共享中的字幕；请检查共享连接与文件权限。"
        }
    }
}

/// Bounded SRT / WebVTT / ASS / SSA / TTML parser. Never executes markup or loads URLs.
/// ASS retains basic styling, keypad alignment and bounded static coordinates.
enum CaptionParser {
    static let supportedExtensions: Set<String> = ["srt", "vtt", "ass", "ssa", "ttml", "dfxp", "xml"]

    private static let timing = try! NSRegularExpression(
        pattern: #"^(\d{2,3}:\d{2}:\d{2}[.,]\d{3}|\d{2}:\d{2}[.,]\d{3})\s+-->\s+(\d{2,3}:\d{2}:\d{2}[.,]\d{3}|\d{2}:\d{2}[.,]\d{3})(?:\s+.*)?$"#
    )
    private static let tags = try! NSRegularExpression(pattern: #"<[^>]*>"#)
    private static let assBlock = try! NSRegularExpression(pattern: #"\{(\\[^{}]*)\}"#)
    private static let assPoint = try! NSRegularExpression(
        pattern: #"^pos\([ \t]*([0-9]{1,5}(?:\.[0-9]{1,4})?)[ \t]*,[ \t]*([0-9]{1,5}(?:\.[0-9]{1,4})?)[ \t]*\)$"#
    )
    private static let cueEntity = try! NSRegularExpression(
        pattern: #"&(amp|lt|gt|quot|apos|nbsp|#[xX][0-9a-fA-F]{1,6}|#[0-9]{1,7});"#
    )

    /// Decode cue text without interpreting the result as markup or entities.
    private static func decodeCueEntities(_ input: String) -> String {
        let source = input as NSString
        var result = ""
        var cursor = 0
        let fullRange = NSRange(location: 0, length: source.length)
        cueEntity.enumerateMatches(in: input, range: fullRange) { match, _, _ in
            guard let match else { return }
            let token = source.substring(with: match.range(at: 1))
            let replacement: String
            switch token {
            case "amp": replacement = "&"
            case "lt": replacement = "<"
            case "gt": replacement = ">"
            case "quot": replacement = "\""
            case "apos": replacement = "'"
            case "nbsp": replacement = "\u{00A0}"
            default:
                let digits = token.dropFirst()
                let isHex = digits.first == "x" || digits.first == "X"
                guard let value = UInt32(isHex ? digits.dropFirst() : digits, radix: isHex ? 16 : 10),
                      let scalar = Unicode.Scalar(value),
                      !CharacterSet.controlCharacters.contains(scalar) else { return }
                replacement = String(scalar)
            }
            result += source.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            result += replacement
            cursor = NSMaxRange(match.range)
        }
        result += source.substring(from: cursor)
        return result
    }

    static func parse(_ data: Data, encoding: CaptionTextEncoding = .unicode) throws -> [CaptionCue] {
        guard !data.isEmpty else { throw CaptionError.empty }
        guard data.count <= 1_048_576 else { throw CaptionError.tooLarge }
        // Unicode is the default. GB18030 is opt-in for a user-selected Files
        // or WebDAV subtitle; never guess a legacy charset or reinterpret BOM input.
        let littleEndian = data.starts(with: [0xFF, 0xFE])
        let bigEndian = data.starts(with: [0xFE, 0xFF])
        let decoded: String?
        if encoding == .gb18030 {
            guard !littleEndian, !bigEndian, !data.starts(with: [0xEF, 0xBB, 0xBF]) else {
                throw CaptionError.invalidEncoding
            }
            // CoreFoundation's GB18030-2000 identifier is 0x0632. Resolve
            // the corresponding NSStringEncoding instead of guessing bytes.
            let nsEncoding = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(0x0632))
            decoded = String(data: data, encoding: String.Encoding(rawValue: nsEncoding))
        } else if littleEndian || bigEndian {
            guard data.count > 2, data.count.isMultiple(of: 2) else {
                throw CaptionError.invalidEncoding
            }
            // Foundation may replace malformed UTF-16 on some platforms.
            // Validate surrogate pairing ourselves to fail closed everywhere.
            var expectsLowSurrogate = false
            for offset in stride(from: 2, to: data.count, by: 2) {
                let first = UInt16(data[offset])
                let second = UInt16(data[offset + 1])
                let unit = littleEndian ? first | (second << 8) : (first << 8) | second
                if expectsLowSurrogate {
                    guard (0xDC00...0xDFFF).contains(unit) else {
                        throw CaptionError.invalidEncoding
                    }
                    expectsLowSurrogate = false
                } else if (0xD800...0xDBFF).contains(unit) {
                    expectsLowSurrogate = true
                } else if (0xDC00...0xDFFF).contains(unit) {
                    throw CaptionError.invalidEncoding
                }
            }
            guard !expectsLowSurrogate else { throw CaptionError.invalidEncoding }
            decoded = String(data: data, encoding: .utf16)
        } else {
            decoded = String(data: data, encoding: .utf8)
        }
        guard var input = decoded else { throw CaptionError.invalidEncoding }

        input = input.replacingOccurrences(of: "\u{FEFF}", with: "")
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        if input.drop(while: { $0.isWhitespace }).first == "<" {
            return try NativeTTMLParser.parse(input)
        }

        // An SRT/WebVTT cue may literally contain "[Events]". Only dispatch to
        // ASS when the document begins with an ASS section header.
        let firstLine = input.split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .first(where: { !$0.isEmpty })
        if ["[events]", "[script info]", "[v4 styles]", "[v4+ styles]"].contains(firstLine ?? "") {
            return try parseAss(input)
        }
        var result: [CaptionCue] = []
        let blocks = input.components(separatedBy: "\n\n")
        for block in blocks.prefix(12_000) {
            var lines = block.split(separator: "\n", omittingEmptySubsequences: true)
                .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            guard !lines.isEmpty else { continue }
            // Some exported WebVTT files omit the blank line after WEBVTT.
            // Keep the cue that follows the header in the same block, while
            // still ignoring a header-only block and metadata-only blocks.
            if lines[0] == "WEBVTT" || lines[0].hasPrefix("WEBVTT ") ||
                lines[0].hasPrefix("WEBVTT\t") {
                lines.removeFirst()
                guard !lines.isEmpty else { continue }
            }
            if lines[0].hasPrefix("NOTE") || lines[0] == "STYLE" ||
                lines[0] == "REGION" { continue }
            let timingIndex = lines.firstIndex(where: { $0.contains("-->") })
            guard let index = timingIndex, index <= 1, lines.count > index + 1 else { continue }

            let range = NSRange(lines[index].startIndex..<lines[index].endIndex, in: lines[index])
            guard let match = timing.firstMatch(in: lines[index], range: range),
                  let startRange = Range(match.range(at: 1), in: lines[index]),
                  let endRange = Range(match.range(at: 2), in: lines[index]),
                  let start = seconds(String(lines[index][startRange])),
                  let end = seconds(String(lines[index][endRange])),
                  end > start else { continue }

            let caption = lines.dropFirst(index + 1).joined(separator: "\n")
            let rangeForTags = NSRange(caption.startIndex..<caption.endIndex, in: caption)
            let stripped = tags.stringByReplacingMatches(
                in: caption, range: rangeForTags, withTemplate: ""
            )
            let decodedCaption = decodeCueEntities(stripped)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if decodedCaption.isEmpty { continue }
            result.append(CaptionCue(start: start, end: end, text: String(decodedCaption.prefix(2_000))))
            if result.count >= 5_000 { break }
        }
        guard !result.isEmpty else { throw CaptionError.invalidTimeline }
        return result.sorted { $0.start < $1.start }
    }


    private struct AssStyle {
        var text = CaptionStyle()
        var alignment: CaptionAlignment?
    }

    private static func namedAssStyles(_ lines: [Substring]) -> [String: AssStyle] {
        var styles: [String: AssStyle] = [:]
        var inStyles = false
        var modernStyles = false
        var fields: [String] = []
        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let lower = line.lowercased()
            if line.first == "[", line.last == "]" {
                modernStyles = lower == "[v4+ styles]"
                inStyles = lower == "[v4 styles]" || modernStyles
                fields = []
                continue
            }
            guard inStyles else { continue }
            if lower.hasPrefix("format:") {
                fields = line.dropFirst(7).split(separator: ",", omittingEmptySubsequences: false)
                    .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
                continue
            }
            guard lower.hasPrefix("style:"), (1...32).contains(fields.count),
                  let index = fields.firstIndex(of: "name") else { continue }
            let values = line.dropFirst(6).split(separator: ",", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            guard values.count == fields.count else { continue }
            let name = values[index]
            guard !name.isEmpty, name.count <= 120,
                  styles[name] != nil || styles.count < 128 else { continue }
            func enabled(_ key: String) -> Bool {
                guard let index = fields.firstIndex(of: key) else { return false }
                return values[index] == "-1" || values[index] == "1"
            }
            let value = fields.firstIndex(of: "alignment").map { values[$0] }
            var foreground: CaptionForeground?
            if modernStyles, let index = fields.firstIndex(of: "primarycolour"),
               let hex = assHexColour(values[index][...], allowAlpha: true) {
                foreground = CaptionForeground(assBGR: hex, alpha: UInt8(truncatingIfNeeded: hex >> 24))
            }
            styles[name] = AssStyle(text: CaptionStyle(bold: enabled("bold"), italic: enabled("italic"),
                                                     underline: enabled("underline"), strikeout: enabled("strikeout"),
                                                     foreground: foreground),
                                    alignment: value.flatMap { modernStyles ? assAlignment($0) : legacyAssAlignment($0) })
        }
        return styles
    }

    // Accept only the explicit ASS hex subset; no text can enter the renderer as a colour.
    private static func assHexColour(_ input: Substring, allowAlpha: Bool) -> UInt32? {
        guard input.hasPrefix("&H") || input.hasPrefix("&h") else { return nil }
        var digits = input.dropFirst(2)
        if digits.last == "&" { digits = digits.dropLast() }
        let count = digits.utf8.count
        guard count == 6 || (allowAlpha && count == 8),
              digits.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) })
        else { return nil }
        return UInt32(digits, radix: 16)
    }

    private static func assInlinePrimaryAlpha(_ token: Substring) -> UInt8? {
        var value: Substring
        if token.hasPrefix("alpha") { value = token.dropFirst(5) }
        else if token.hasPrefix("1a") { value = token.dropFirst(2) }
        else { return nil }
        guard value.hasPrefix("&H") || value.hasPrefix("&h") else { return nil }
        value = value.dropFirst(2)
        if value.last == "&" { value = value.dropLast() }
        guard value.utf8.count == 2,
              value.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) })
        else { return nil }
        return UInt8(value, radix: 16)
    }

    private static func assInlinePrimaryColour(_ token: Substring) -> UInt32? {
        if token.hasPrefix("1c") { return assHexColour(token.dropFirst(2), allowAlpha: false) }
        if token.hasPrefix("c") { return assHexColour(token.dropFirst(), allowAlpha: false) }
        return nil
    }

    private static func assAlignment(_ value: String) -> CaptionAlignment? {
        guard value.utf8.count == 1, let number = Int(value) else { return nil }
        return CaptionAlignment(rawValue: number)
    }

    // SSA uses bit-coded rows, not the ASS numeric keypad.
    private static func legacyAssAlignment(_ value: String) -> CaptionAlignment? {
        switch value {
        case "1": return .bottomLeft
        case "2": return .bottomCenter
        case "3": return .bottomRight
        case "5": return .topLeft
        case "6": return .topCenter
        case "7": return .topRight
        case "9": return .middleLeft
        case "10": return .middleCenter
        case "11": return .middleRight
        default: return nil
        }
    }

    private static func assInlineAlignment(_ token: Substring) -> CaptionAlignment? {
        if token.hasPrefix("an") { return assAlignment(String(token.dropFirst(2))) }
        guard token.hasPrefix("a") else { return nil }
        let legacy = String(token.dropFirst())
        // libass follows VSFilter for these two otherwise invalid inline values.
        return legacy == "4" || legacy == "8" ? .topLeft : legacyAssAlignment(legacy)
    }

    private struct AssResolution {
        let width: Double
        let height: Double
    }

    private static func assResolution(_ lines: [Substring]) -> AssResolution? {
        var inInfo = false
        var dimensions: [String: Double] = [:]
        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.first == "[", line.last == "]" {
                let name = line.lowercased()
                if inInfo || name == "[events]" { break }
                inInfo = name == "[script info]"
                continue
            }
            guard inInfo, let separator = line.firstIndex(of: ":") else { continue }
            let key = line[..<separator].trimmingCharacters(in: .whitespaces).lowercased()
            guard key == "playresx" || key == "playresy" else { continue }
            let value = line[line.index(after: separator)...].trimmingCharacters(in: .whitespaces)
            guard (1...5).contains(value.utf8.count), value.utf8.allSatisfy({ (48...57).contains($0) }),
                  let number = Int(value), (1...16_384).contains(number), dimensions[key] == nil else { return nil }
            dimensions[key] = Double(number)
        }
        guard let width = dimensions["playresx"], let height = dimensions["playresy"] else { return nil }
        return AssResolution(width: width, height: height)
    }

    private static func assPosition(_ token: String, resolution: AssResolution?) -> CaptionPosition? {
        guard let resolution,
              let match = assPoint.firstMatch(in: token, range: NSRange(location: 0, length: token.utf16.count)),
              let xRange = Range(match.range(at: 1), in: token), let yRange = Range(match.range(at: 2), in: token),
              let x = Double(token[xRange]), let y = Double(token[yRange]),
              x <= resolution.width, y <= resolution.height else { return nil }
        return CaptionPosition(x: x / resolution.width, y: y / resolution.height)
    }

    /// ASS/SSA Dialogue records use the declared [Events] Format fields.
    /// The final Text field may contain commas and simple inline text styling.
    private static func parseAss(_ input: String) throws -> [CaptionCue] {
        var inEvents = false
        var fields: [String] = []
        var cues: [CaptionCue] = []
        let lines = input.split(separator: "\n", omittingEmptySubsequences: false)
        let styles = namedAssStyles(lines)
        let resolution = assResolution(lines)
        for raw in lines {
            let line = String(raw).trimmingCharacters(in: .whitespacesAndNewlines)
            if line.first == "[", line.last == "]" {
                inEvents = line.lowercased() == "[events]"
                fields = []
                continue
            }
            guard inEvents else { continue }
            if line.lowercased().hasPrefix("format:") {
                fields = line.dropFirst(7).split(separator: ",", omittingEmptySubsequences: false)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                continue
            }
            guard line.lowercased().hasPrefix("dialogue:"), (3...32).contains(fields.count),
                  fields.last == "text", let startIndex = fields.firstIndex(of: "start"),
                  let endIndex = fields.firstIndex(of: "end"), startIndex != endIndex else { continue }
            let columns = line.dropFirst(9).split(separator: ",",
                                                    maxSplits: fields.count - 1,
                                                    omittingEmptySubsequences: false)
            guard columns.count == fields.count,
                  let start = assSeconds(String(columns[startIndex]).trimmingCharacters(in: .whitespaces)),
                  let end = assSeconds(String(columns[endIndex]).trimmingCharacters(in: .whitespaces)),
                  end > start else { continue }
            let style = fields.firstIndex(of: "style")
                .flatMap { styles[columns[$0].trimmingCharacters(in: .whitespaces)] } ?? AssStyle()
            let (runs, alignment, position) = assRuns(String(columns[fields.count - 1]), style: style,
                                                       resolution: resolution)
            guard !runs.isEmpty else { continue }
            cues.append(CaptionCue(start: start, end: end, runs: runs, style: style.text,
                                   alignment: alignment, position: position))
            if cues.count >= 5_000 { break }
        }
        guard !cues.isEmpty else { throw CaptionError.invalidTimeline }
        return cues.sorted { $0.start < $1.start }
    }

    private static func assRuns(_ value: String, style: AssStyle, resolution: AssResolution?)
        -> ([CaptionRun], CaptionAlignment?, CaptionPosition?) {
        let source = value as NSString
        var runs: [CaptionRun] = []
        var active = style.text
        var alphaOverride: UInt8? = nil
        var alignment = style.alignment
        var position: CaptionPosition?
        var cursor = 0
        var remaining = 2_000
        var changes = 0
        func append(_ raw: String) {
            var text = raw.replacingOccurrences(of: "\\N", with: "\n")
                .replacingOccurrences(of: "\\n", with: "\n")
                .replacingOccurrences(of: "\\h", with: "\u{00A0}")
            if runs.isEmpty {
                text = String(text.drop(while: { $0.isWhitespace }))
            }
            text = String(text.prefix(remaining))
            guard !text.isEmpty else { return }
            remaining -= text.count
            var runStyle = active
            if let alphaOverride {
                let foreground = active.foreground ?? CaptionForeground(assBGR: 0xffffff, alpha: 0)
                runStyle.foreground = foreground.withASSAlpha(alphaOverride)
            }
            if let previous = runs.last, previous.style == runStyle {
                runs[runs.count - 1] = CaptionRun(text: previous.text + text, style: runStyle)
            } else {
                runs.append(CaptionRun(text: text, style: runStyle))
            }
        }
        // A single regex enumeration avoids repeatedly bridging the entire
        // Swift string to UTF-16 for short and densely packed override blocks.
        assBlock.enumerateMatches(in: value, range: NSRange(location: 0, length: source.length)) { match, _, stop in
            guard let block = match else { return }
            append(source.substring(with: NSRange(location: cursor, length: block.range.location - cursor)))
            cursor = NSMaxRange(block.range)
            guard remaining > 0 else {
                stop.pointee = true
                return
            }
            guard changes < 128, block.range(at: 1).length <= 192 else { return }
            let command = source.substring(with: block.range(at: 1))
            let tokens = command.split(separator: "\\", omittingEmptySubsequences: false).dropFirst()
            guard (1...12).contains(tokens.count) else { return }
            var nextPosition: CaptionPosition?
            // Validate the entire block before applying style or position changes.
            for token in tokens {
                switch token {
                case "b0", "b1", "i0", "i1", "u0", "u1", "s0", "s1", "r", "c", "1c", "alpha", "1a": continue
                default:
                    if assInlineAlignment(token) != nil || assInlinePrimaryColour(token) != nil ||
                        assInlinePrimaryAlpha(token) != nil { continue }
                    guard nextPosition == nil, let point = assPosition(String(token), resolution: resolution)
                    else { return }
                    nextPosition = point
                }
            }
            if let nextPosition { position = nextPosition }
            changes += 1
            var blockAlignmentSeen = false
            for token in tokens {
                switch token {
                case "b0", "b1": active.bold = token.last == "1"
                case "i0", "i1": active.italic = token.last == "1"
                case "u0", "u1": active.underline = token.last == "1"
                case "s0", "s1": active.strikeout = token.last == "1"
                case "r":
                    active = style.text
                    alphaOverride = nil
                case "alpha", "1a": alphaOverride = nil
                case "c", "1c": active.foreground = style.text.foreground
                default:
                    if let alpha = assInlinePrimaryAlpha(token) {
                        alphaOverride = alpha
                        continue
                    }
                    if let colour = assInlinePrimaryColour(token) {
                        active.foreground = CaptionForeground(assBGR: colour,
                            alpha: 255 - (active.foreground?.opacity ?? 255))
                        continue
                    }
                    if !blockAlignmentSeen, let parsed = assInlineAlignment(token) {
                        alignment = parsed
                        blockAlignmentSeen = true
                    }
                }
            }
        }
        if remaining > 0 { append(source.substring(from: cursor)) }
        while let last = runs.last {
            let trimmed = String(last.text.reversed().drop(while: { $0.isWhitespace }).reversed())
            if trimmed == last.text { break }
            runs.removeLast()
            if !trimmed.isEmpty {
                runs.append(CaptionRun(text: trimmed, style: last.style))
                break
            }
        }
        return (runs, alignment, position)
    }

    private static func assSeconds(_ value: String) -> TimeInterval? {
        let parts = value.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 3,
              let hour = Int(parts[0]), let minute = Int(parts[1]),
              hour >= 0, hour <= 99, minute >= 0, minute < 60 else { return nil }
        let secondParts = parts[2].split(separator: ".", omittingEmptySubsequences: false)
        guard secondParts.count == 2, (1...2).contains(secondParts[1].count),
              let second = Int(secondParts[0]), let fraction = Int(secondParts[1]),
              second >= 0, second < 60 else { return nil }
        return Double((hour * 60 + minute) * 60 + second) +
            Double(fraction) / (secondParts[1].count == 1 ? 10 : 100)
    }

    /// Positive offset delays text relative to media time; negative advances it.
    static func activeLines(_ cues: [CaptionCue], at time: TimeInterval,
                            offset: TimeInterval = 0) -> [CaptionDisplayLine] {
        guard time.isFinite, offset.isFinite, offset >= -10, offset <= 10 else { return [] }
        let subtitleTime = time - offset
        var remaining = 2_000
        var lines: [CaptionDisplayLine] = []
        for cue in cues.lazy.filter({ subtitleTime >= $0.start && subtitleTime < $0.end }).prefix(4) {
            // Count the line separator against the same cap as the plain-text overlay.
            if !lines.isEmpty { remaining -= 1 }
            guard remaining > 0 else { break }
            var runs: [CaptionRun] = []
            for run in cue.runs where remaining > 0 {
                let text = String(run.text.prefix(remaining))
                runs.append(CaptionRun(text: text, style: run.style))
                remaining -= text.count
            }
            lines.append(CaptionDisplayLine(runs: runs, alignment: cue.alignment, position: cue.position))
        }
        return lines
    }

    static func activeText(_ cues: [CaptionCue], at time: TimeInterval, offset: TimeInterval = 0) -> String {
        activeLines(cues, at: time, offset: offset).map(\.text).joined(separator: "\n")
    }

    private static func seconds(_ value: String) -> TimeInterval? {
        let parts = value.replacingOccurrences(of: ",", with: ".").split(separator: ":")
        guard parts.count == 2 || parts.count == 3 else { return nil }
        let hour = parts.count == 3 ? Int(parts[0]) : 0
        let minute = Int(parts[parts.count - 2])
        let second = Double(parts[parts.count - 1])
        guard let h = hour, let m = minute, let s = second,
              h >= 0, m >= 0, m < 60, s >= 0, s < 60 else { return nil }
        return Double(h * 3600 + m * 60) + s
    }
}

/// Accepts explicit paragraph timing and literal text, never external XML
/// resources, styling, clocks that depend on asset metadata, or timed spans.
private final class NativeTTMLParser: NSObject, XMLParserDelegate {
    private enum Frame { case root, container, paragraph, span, ignored }
    private struct Cue {
        let start: TimeInterval
        let end: TimeInterval
        var text = ""
        var remaining = 2_000
        var textNodes = 0
        var valid = true
    }
    private static let namespaces = ["http://www.w3.org/ns/ttml", "http://www.w3.org/2006/10/ttaf1"]
    private static let forbidden = try! NSRegularExpression(pattern: #"<!\s*(?:DOCTYPE|ENTITY)\b"#, options: .caseInsensitive)
    private static let declaration = try! NSRegularExpression(pattern: #"^<\?xml\s[^?]{1,508}\?>"#)
    private static let clock = try! NSRegularExpression(pattern: #"^\d{2,4}:[0-5]\d:[0-5]\d(?:\.\d{1,6})?$"#)
    private static let offset = try! NSRegularExpression(pattern: #"^\d{1,8}(?:\.\d{1,6})?(?:ms|h|m|s)$"#)
    private var frames: [Frame] = []
    private var namespace = ""
    private var cue: Cue?
    private var result: [CaptionCue] = []
    private var paragraphs = 0

    static func parse(_ source: String) throws -> [CaptionCue] {
        let input = source.trimmingCharacters(in: .whitespacesAndNewlines)
        let range = NSRange(input.startIndex..<input.endIndex, in: input)
        guard forbidden.firstMatch(in: input, range: range) == nil else { throw CaptionError.invalidTimeline }
        // The enclosing decoder already handled file encoding. Strip the XML
        // declaration before passing the normalized UTF-8 to XMLParser.
        let xml = declaration.stringByReplacingMatches(in: input, range: range, withTemplate: "")
        let parser = XMLParser(data: Data(xml.utf8))
        let handler = NativeTTMLParser()
        parser.delegate = handler
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        guard parser.parse(), parser.parserError == nil, !handler.result.isEmpty else {
            throw CaptionError.invalidTimeline
        }
        return handler.result.sorted { $0.start < $1.start }
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName _: String?, attributes: [String: String]) {
        guard frames.count < 64 else { parser.abortParsing(); return }
        let timed = attributes["begin"] != nil || attributes["end"] != nil || attributes["dur"] != nil ||
            (attributes["timeContainer"] ?? "par") != "par"
        let frame: Frame
        if frames.isEmpty {
            guard name == "tt", let namespaceURI, Self.namespaces.contains(namespaceURI), !timed,
                  !attributes.contains(where: { ($0.key == "timeBase" || $0.key.hasSuffix(":timeBase")) && $0.value != "media" })
            else { parser.abortParsing(); return }
            namespace = namespaceURI
            frame = .root
        } else if namespaceURI != namespace {
            frame = .ignored
        } else if frames.last == .root && name == "body" && !timed {
            frame = .container
        } else if frames.last == .container && name == "div" && !timed && frames.count < 18 {
            frame = .container
        } else if frames.last == .container && name == "p" {
            paragraphs += 1
            if paragraphs <= 12_000 && result.count < 5_000,
               (attributes["timeContainer"] ?? "par") == "par",
               let times = Self.interval(attributes) {
                cue = Cue(start: times.0, end: times.1)
                frame = .paragraph
            } else {
                frame = .ignored
            }
        } else if frames.last == .paragraph || frames.last == .span {
            if timed { cue?.valid = false }
            if name == "br" && !timed { append("\n") }
            frame = name == "span" && !timed ? .span : .ignored
        } else {
            frame = .ignored
        }
        frames.append(frame)
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if frames.last == .paragraph || frames.last == .span, (cue?.remaining ?? 0) > 0 {
            append(String(string.prefix(2_000))
                .replacingOccurrences(of: #"[\t\n\r ]+"#, with: " ", options: .regularExpression))
        }
    }

    func parser(_ parser: XMLParser, foundCDATA data: Data) {
        if let text = String(data: data, encoding: .utf8) { self.parser(parser, foundCharacters: text) }
    }

    func parser(_ parser: XMLParser, didEndElement _: String, namespaceURI _: String?, qualifiedName _: String?) {
        guard frames.popLast() == .paragraph, let selected = cue else { return }
        cue = nil
        guard selected.valid else { return }
        let text = selected.text.split(separator: "\n").map {
            $0.replacingOccurrences(of: #" +"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }.filter { !$0.isEmpty }.joined(separator: "\n")
        if !text.isEmpty { result.append(CaptionCue(start: selected.start, end: selected.end, text: text)) }
    }

    private func append(_ value: String) {
        guard cue?.valid == true else { return }
        cue?.textNodes += 1
        if (cue?.textNodes ?? 0) > 1_024 { cue?.valid = false; return }
        guard let remaining = cue?.remaining, remaining > 0 else { return }
        let text = String(value.prefix(remaining))
        cue?.text += text
        cue?.remaining -= text.count
    }

    private static func interval(_ attributes: [String: String]) -> (TimeInterval, TimeInterval)? {
        guard let begin = attributes["begin"], let start = seconds(begin) else { return nil }
        func limit(_ key: String) -> TimeInterval? {
            guard let value = attributes[key] else { return .infinity }
            return seconds(value)
        }
        guard let absolute = limit("end"), let duration = limit("dur") else { return nil }
        let end = min(absolute, start + duration)
        return end > start && end < 36_000_000 ? (start, end) : nil
    }

    private static func seconds(_ value: String) -> TimeInterval? {
        guard value.utf8.count <= 24 else { return nil }
        let range = NSRange(value.startIndex..<value.endIndex, in: value)
        let time: Double
        if clock.firstMatch(in: value, range: range)?.range == range {
            let parts = value.split(separator: ":").compactMap { Double($0) }
            guard parts.count == 3 else { return nil }
            time = parts[0] * 3600 + parts[1] * 60 + parts[2]
        } else if offset.firstMatch(in: value, range: range)?.range == range {
            let units = value.hasSuffix("ms") ? 2 : 1
            guard let number = Double(value.dropLast(units)) else { return nil }
            switch value.suffix(units) {
            case "h": time = number * 3600
            case "m": time = number * 60
            case "s": time = number
            default: time = number / 1000
            }
        } else {
            return nil
        }
        return time < 36_000_000 ? (time * 1000).rounded() / 1000 : nil
    }
}
