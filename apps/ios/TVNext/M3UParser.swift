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

    static func parse(_ text: String) throws -> [TVChannel] {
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
        var lineCount = 0
        var defaultCatchup: NativeCatchup?
        var catchup: NativeCatchup?

        for raw in text.components(separatedBy: .newlines) {
            lineCount += 1
            if lineCount > 20_000 { throw PlaylistError.tooManyLines }
            // A UTF-8 BOM is valid only at the start of the playlist, before #EXTM3U.
            // Do not strip BOMs from later lines or stream URLs.
            let normalized = lineCount == 1 && raw.hasPrefix("\u{FEFF}")
                ? String(raw.dropFirst()) : raw
            let line = normalized.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.lowercased().hasPrefix("#extm3u") {
                defaultCatchup = parseCatchup(attributes(in:line))
            } else if line.lowercased().hasPrefix("#extinf") {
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
                tvgName = attrs["tvg-name"].flatMap { raw in
                    let alias = raw.trimmingCharacters(in: .whitespaces)
                    guard !alias.isEmpty, !alias.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
                    else { return nil }
                    return String(alias.prefix(150))
                }
            } else if line.lowercased().hasPrefix("#extgrp:") {
                let extracted = String(line.dropFirst(8)).trimmingCharacters(in: .whitespacesAndNewlines)
                group = extracted.isEmpty ? "Uncategorized" : extracted
            } else if !line.isEmpty && !line.hasPrefix("#") {
                if MediaAddress.valid(line) && result.count < 1500 {
                    let displayName = nextName ?? URLComponents(string: line)?.host ?? "Stream"
                    result.append(TVChannel(
                        name: String(displayName.prefix(200)),
                        url: line,
                        group: String(group.prefix(100)),
                        logo: logo.flatMap { MediaAddress.valid($0) ? $0 : nil },
                        tvgId: tvgId.map { String($0.prefix(150)) },
                        catchup: catchup ?? defaultCatchup ?? pltvCatchup(line), tvgName: tvgName
                    ))
                }
                nextName = nil
                group = "Uncategorized"
                logo = nil
                tvgId = nil
                tvgName = nil
                catchup = nil
            }
        }
        return result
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
        let range = NSRange(line.startIndex..<line.endIndex, in: line)
        var result: [String: String] = [:]
        for match in attributeRegex.matches(in: line, range: range) {
            guard let keyRange = Range(match.range(at: 1), in: line),
                  let valueRange = Range(match.range(at: 3), in: line) else {
                continue
            }
            result[line[keyRange].lowercased()] = String(line[valueRange])
        }
        return result
    }
}
