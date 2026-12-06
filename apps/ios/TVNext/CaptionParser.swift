import Foundation
import CoreFoundation

/// Explicit selected-file charset choice. Never infer legacy encodings from arbitrary bytes.
enum CaptionTextEncoding: String, Sendable {
    case unicode
    case gb18030
}

struct CaptionStyle: Equatable {
    var bold = false
    var italic = false
    var underline = false
}

struct CaptionDisplayLine: Equatable {
    let text: String
    let style: CaptionStyle
}

struct CaptionCue: Equatable {
    let start: TimeInterval
    let end: TimeInterval
    let text: String
    let style: CaptionStyle

    init(start: TimeInterval, end: TimeInterval, text: String, style: CaptionStyle = CaptionStyle()) {
        self.start = start
        self.end = end
        self.text = text
        self.style = style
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
        case .invalidTimeline: return "未识别有效的字幕时间轴；仅支持基础 SRT / WebVTT / ASS / SSA 文本字幕。"
        case .unavailableFile: return "无法读取文件 App 或 SMB 共享中的字幕；请检查共享连接与文件权限。"
        }
    }
}

/// Bounded SRT / WebVTT / ASS / SSA parser. Never executes markup or loads URLs.
/// Only static ASS bold/italic/underline are retained; rich styles and positioning are out of scope.
enum CaptionParser {
    private static let timing = try! NSRegularExpression(
        pattern: #"^(\d{2,3}:\d{2}:\d{2}[.,]\d{3}|\d{2}:\d{2}[.,]\d{3})\s+-->\s+(\d{2,3}:\d{2}:\d{2}[.,]\d{3}|\d{2}:\d{2}[.,]\d{3})(?:\s+.*)?$"#
    )
    private static let tags = try! NSRegularExpression(pattern: #"<[^>]*>"#)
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


    private static func namedAssStyles(_ lines: [Substring]) -> [String: CaptionStyle] {
        var styles: [String: CaptionStyle] = [:]
        var inStyles = false
        var fields: [String] = []
        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let lower = line.lowercased()
            if line.first == "[", line.last == "]" {
                inStyles = lower == "[v4 styles]" || lower == "[v4+ styles]"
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
            styles[name] = CaptionStyle(bold: enabled("bold"), italic: enabled("italic"),
                                        underline: enabled("underline"))
        }
        return styles
    }

    /// ASS/SSA Dialogue records use the declared [Events] Format fields.
    /// The final Text field may contain commas. Presentation overrides are stripped.
    private static func parseAss(_ input: String) throws -> [CaptionCue] {
        var inEvents = false
        var fields: [String] = []
        var cues: [CaptionCue] = []
        let lines = input.split(separator: "\n", omittingEmptySubsequences: false)
        let styles = namedAssStyles(lines)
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
            let text = String(columns[fields.count - 1])
                .replacingOccurrences(of: #"\{\\[^{}]*\}"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: "\\N", with: "\n")
                .replacingOccurrences(of: "\\n", with: "\n")
                .replacingOccurrences(of: "\\h", with: "\u{00A0}")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            // SwiftUI Text renders literal angle brackets safely; only ASS overrides are removed.
            guard !text.isEmpty else { continue }
            let style = fields.firstIndex(of: "style")
                .flatMap { styles[columns[$0].trimmingCharacters(in: .whitespaces)] } ?? CaptionStyle()
            cues.append(CaptionCue(start: start, end: end, text: String(text.prefix(2_000)), style: style))
            if cues.count >= 5_000 { break }
        }
        guard !cues.isEmpty else { throw CaptionError.invalidTimeline }
        return cues.sorted { $0.start < $1.start }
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
            let text = String(cue.text.prefix(remaining))
            lines.append(CaptionDisplayLine(text: text, style: cue.style))
            remaining -= text.count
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
