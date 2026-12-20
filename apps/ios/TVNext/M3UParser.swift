import Foundation

enum PlaylistError: LocalizedError {
    case empty
    case tooLarge
    case tooManyLines

    var errorDescription: String? {
        switch self {
        case .empty: return "M3U 内容为空。"
        case .tooLarge: return "M3U 内容超过 1 MiB。"
        case .tooManyLines: return "M3U 行数超过 20000 行。"
        }
    }
}

enum MediaAddress {
    static func valid(_ value: String) -> Bool {
        guard value.count <= 2048, value == value.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              let components = URLComponents(string: value),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil else {
            return false
        }
        return true
    }
}

/// Offline parser for a safe, well-defined M3U subset; no network requests or code execution.
enum M3UParser {
    private static let attributeRegex = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9_-])([A-Za-z0-9_-]++)\s*+=\s*+(["'])(.*?)\2"#,
        options: []
    )

    // Match complete tokens in order, so quoted descriptions cannot introduce
    // guide declarations. Other M3U metadata retains its existing grammar.
    private static let guideAttributeRegex = try! NSRegularExpression(
        pattern: #"\G[ \t]+([A-Za-z0-9_-]++)[ \t]*+=[ \t]*+(?:"([^"]*)"|'([^']*)'|([^ \t"']++))(?=$|[ \t])"#
    )

    private static func declaredGuide(_ line: String) -> String? {
        guard line.utf8.count <= 8192 else { return nil }
        let metadata = String(line.dropFirst("#EXTM3U".count))
        let utf16 = metadata as NSString
        var consumed = 0
        var guides: [(String, String)] = []
        for match in guideAttributeRegex.matches(in: metadata, range: NSRange(location: 0, length: utf16.length)) {
            guard match.range.location == consumed else { return nil }
            consumed = NSMaxRange(match.range)
            let key = utf16.substring(with: match.range(at: 1)).lowercased()
            if key == "tvg-url" || key == "url-tvg",
               let valueRange = (2...4).map({ match.range(at: $0) }).first(where: { $0.location != NSNotFound }) {
                guides.append((key, utf16.substring(with: valueRange)))
            }
        }
        guard consumed == utf16.length else { return nil }
        let primary = guides.filter { $0.0 == "tvg-url" }
        let candidates = primary.isEmpty ? guides : primary
        return candidates.count == 1 ? guideSuggestion(candidates[0].1) : nil
    }

    static func parse(_ text: String) throws -> [TVChannel] {
        try parseDocument(text).channels
    }

    /// The local import button accepts M3U (including bare stream URLs) and
    /// the original TV's plain-text name,URL format. Neither parser fetches URLs.
    static func parseImport(_ text: String) throws -> TVPlaylistResponse {
        guard text.utf8.count <= 1_048_576 else { throw PlaylistError.tooLarge }
        let input = text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
        let lines = input.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.count <= 20_000 else { throw PlaylistError.tooManyLines }
        let m3u = lines.contains { raw in
            let line = raw.trimmingCharacters(in: .whitespaces).lowercased()
            return line == "#extm3u" || line.hasPrefix("#extm3u ") || line.hasPrefix("#extm3u\t")
                || line.hasPrefix("#extinf:") || line.hasPrefix("#extgrp:")
        }
        guard !m3u else { return try parseDocument(text) }
        let txt = lines.contains { raw in
            let fields = raw.split(separator: ",", maxSplits: 1, omittingEmptySubsequences: false)
            guard fields.count == 2 else { return false }
            let name = fields[0].trimmingCharacters(in: .whitespaces)
            let value = fields[1].trimmingCharacters(in: .whitespaces)
            return !name.isEmpty && !name.hasPrefix("#") && !name.contains("://")
                && (value.lowercased() == "#genre#" || value.contains("://"))
        }
        return txt ? parseLiveText(lines) : try parseDocument(text)
    }

    private static func parseLiveText(_ lines: [Substring]) -> TVPlaylistResponse {
        var group = "Uncategorized"
        var channels: [TVChannel] = []
        for raw in lines {
            let fields = raw.split(separator: ",", maxSplits: 1, omittingEmptySubsequences: false)
            guard fields.count == 2 else { continue }
            let name = fields[0].trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, !name.hasPrefix("#"), !name.contains("://"),
                  !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
            else { continue }
            let source = fields[1].trimmingCharacters(in: .whitespaces)
            if source.lowercased() == "#genre#" {
                group = String(name.prefix(100))
                continue
            }
            for rawURL in source.split(separator: "#", maxSplits: 20, omittingEmptySubsequences: false).prefix(20) {
                let url = rawURL.trimmingCharacters(in: .whitespaces)
                // Header-dependent entries must use the server-backed import;
                // dropping headers and playing the remainder is not equivalent.
                guard !url.contains("|"),
                      !url.unicodeScalars.contains(where: CharacterSet.whitespacesAndNewlines.contains),
                      MediaAddress.valid(url) else { continue }
                channels.append(TVChannel(name: String(name.prefix(200)), url: url, group: group, logo: nil, tvgId: nil))
                if channels.count == 1500 {
                    return TVPlaylistResponse(channels: channels, total: channels.count, epgSuggestion: nil)
                }
            }
        }
        return TVPlaylistResponse(channels: channels, total: channels.count, epgSuggestion: nil)
    }

    /// Metadata-only hint. It cannot initiate a request or become a library record.
    static func guideSuggestion(_ raw: String?) -> String? {
        guard let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              value.utf8.count <= 2048, !value.contains(","),
              !value.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) }),
              MediaAddress.valid(value),
              let address = URLComponents(string: value), address.fragment == nil
        else { return nil }
        return value
    }

    static func parseDocument(_ text: String) throws -> TVPlaylistResponse {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw PlaylistError.empty
        }
        guard text.utf8.count <= 1_048_576 else { throw PlaylistError.tooLarge }
        var result: [TVChannel] = []
        var nextName: String?
        var group = "Uncategorized"
        var logo: String?
        var tvgId: String?
        var tvgName: String?
        var channelNumber: String?
        var lineCount = 0
        var defaultCatchup: NativeCatchup?
        var guide: String?
        var seenHeader = false
        var catchup: NativeCatchup?
        var usedDescriptor = false

        func resetDescriptor() {
            nextName = nil
            group = "Uncategorized"
            logo = nil
            tvgId = nil
            tvgName = nil
            channelNumber = nil
            catchup = nil
            usedDescriptor = false
        }

        for raw in text.components(separatedBy: .newlines) {
            lineCount += 1
            if lineCount > 20_000 { throw PlaylistError.tooManyLines }
            // A UTF-8 BOM is valid only at the start of the playlist, before #EXTM3U.
            // Do not strip BOMs from later lines or stream URLs.
            let normalized = lineCount == 1 && raw.hasPrefix("\u{FEFF}")
                ? String(raw.dropFirst()) : raw
            let line = normalized.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.lowercased().hasPrefix("#extm3u") {
                if usedDescriptor { resetDescriptor() }
                let pairs = attributePairs(in: line)
                defaultCatchup = parseCatchup(Dictionary(pairs, uniquingKeysWith: { _, last in last }))
                if !seenHeader {
                    seenHeader = true
                    guide = declaredGuide(line)
                }
            } else if line.lowercased().hasPrefix("#extinf") {
                if usedDescriptor { resetDescriptor() }
                let end = metadataEnd(in: line)
                let attrs = attributes(in: String(line[..<end]))
                let title = end == line.endIndex ? "" : String(line[line.index(after: end)...])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                catchup = parseCatchup(attrs)
                nextName = (title.isEmpty ? nil : title)
                    ?? attrs["tvg-name"].flatMap { $0.isEmpty ? nil : $0 }
                    ?? "Unnamed"
                // EXTGRP may precede EXTINF; only an explicit group-title overrides it.
                group = attrs["group-title"].flatMap { $0.isEmpty ? nil : $0 } ?? group
                logo = attrs["tvg-logo"]
                tvgId = attrs["tvg-id"].flatMap { $0.isEmpty ? nil : $0 }
                channelNumber = TVChannel.validChannelNumber(attrs["tvg-chno"])
                tvgName = attrs["tvg-name"].flatMap { raw in
                    let alias = raw.trimmingCharacters(in: .whitespaces)
                    guard !alias.isEmpty, !alias.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
                    else { return nil }
                    return String(alias.prefix(150))
                }
            } else if line.lowercased().hasPrefix("#extgrp:") {
                if usedDescriptor { resetDescriptor() }
                let extracted = String(line.dropFirst(8)).trimmingCharacters(in: .whitespacesAndNewlines)
                group = extracted.isEmpty ? "Uncategorized" : extracted
            } else if !line.isEmpty && !line.hasPrefix("#") {
                let accepted = MediaAddress.valid(line)
                if accepted && result.count < 1500 {
                    let displayName = nextName ?? URLComponents(string: line)?.host ?? "Stream"
                    result.append(TVChannel(
                        name: String(displayName.prefix(200)),
                        url: line,
                        group: String(group.prefix(100)),
                        logo: logo.flatMap { MediaAddress.valid($0) ? $0 : nil },
                        tvgId: tvgId.map { String($0.prefix(150)) },
                        catchup: catchup ?? defaultCatchup ?? pltvCatchup(line), tvgName: tvgName, channelNumber: channelNumber
                    ))
                }
                // Like the original TV, consecutive URLs share the channel metadata.
                if accepted && nextName != nil { usedDescriptor = true } else { resetDescriptor() }
            }
        }
        return TVPlaylistResponse(channels: result, total: result.count,
                                  epgSuggestion: result.isEmpty ? nil : guide)
    }

    private static func pltvCatchup(_ address: String) -> NativeCatchup? {
        guard let url = URLComponents(string: address), url.fragment == nil,
              url.percentEncodedPath.contains("/PLTV/") else { return nil }
        return NativeCatchup(source: "?playseek=${(b)yyyyMMddHHmmss}-${(e)yyyyMMddHHmmss}",
                             regex: "/PLTV/", replace: "/PLTV/,/TVOD/")
    }

    private static func parseCatchup(_ attrs: [String:String]) -> NativeCatchup? {
        guard let source=attrs["catchup-source"],!source.isEmpty else { return nil }
        return NativeCatchup(type:attrs["catchup"] ?? "append",days:attrs["catchup-days"] ?? "7",source:source,replace:attrs["catchup-replace"] ?? "")
    }

    /// EXTINF metadata ends at the first comma outside quoted attributes.
    private static func metadataEnd(in line: String) -> String.Index {
        var quote: Character?
        for index in line.indices {
            let character = line[index]
            if character == "\"" || character == "'" {
                if quote == nil { quote = character }
                else if quote == character { quote = nil }
            } else if character == "," && quote == nil {
                return index
            }
        }
        return line.endIndex
    }

    private static func attributes(in line: String) -> [String: String] {
        Dictionary(attributePairs(in: line), uniquingKeysWith: { _, last in last })
    }

    private static func attributePairs(in line: String) -> [(String, String)] {
        let range = NSRange(line.startIndex..<line.endIndex, in: line)
        return attributeRegex.matches(in: line, range: range).compactMap { match in
            guard let keyRange = Range(match.range(at: 1), in: line),
                  let valueRange = Range(match.range(at: 3), in: line) else { return nil }
            return (line[keyRange].lowercased(), String(line[valueRange]))
        }
    }
}
