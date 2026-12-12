import Foundation

struct NativeTimeshift: Codable, Equatable {
    let url: String; let start: Int64; let window: Int64
    func range(now: Int64) -> ClosedRange<Int64>? {
        guard start > 0, start < now, window > 0,
              url.range(of: #"\{time\}|%7Btime%7D"#, options: [.regularExpression, .caseInsensitive]) != nil else { return nil }
        return max(start, now - window)...now
    }
}
struct NativeCatchup: Codable, Equatable {
    var type = "append"; var days = "7"; var source: String; var regex = ""; var replace = ""
}
struct NativeReplaySession: Codable, Equatable {
    let path: String; let expiresAt: Int64; let hls: Bool; let time: Int64
}
struct NativeReplaySelection: Equatable {
    let time: Int64
    let stop: Int64?
    let timezone: String
}
struct NativeReplayRequest: Encodable {
    let channel: TVChannel; let time: Int64; let stop: Int64?; let timezone: String
}

struct TVChannel: Codable, Identifiable, Equatable {
    let name: String
    let url: String
    let group: String
    let logo: String?
    let tvgId: String?
    var headers: [String:String]? = nil
    var headersRequired: Bool? = nil
    var timeshift: NativeTimeshift? = nil
    var catchup: NativeCatchup? = nil
    var tvgName: String? = nil
    var channelNumber: String? = nil
    // A relay capability belongs to the active player only and is never encoded.
    var replay: NativeReplaySession? = nil
    // Ephemeral selection for retry. Never encoded or written to UserDefaults.
    var replaySelection: NativeReplaySelection? = nil
    private enum CodingKeys: String, CodingKey { case name, url, group, logo, tvgId, headers, headersRequired, timeshift, catchup, tvgName, channelNumber }

    var id: String { group + "|" + name + "|" + url }
    var declaredChannelNumber: String? { Self.validChannelNumber(channelNumber) }
    var normalizingChannelNumber: TVChannel {
        var channel = self
        channel.channelNumber = declaredChannelNumber
        return channel
    }

    static func validChannelNumber(_ raw: String?) -> String? {
        guard let number = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              (1...10).contains(number.utf8.count) else { return nil }
        let parts = number.utf8.split(separator: 46, omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count),
              (1...6).contains(parts[0].count),
              parts.count == 1 || (1...3).contains(parts[1].count),
              parts.allSatisfy({ $0.allSatisfy { (48...57).contains($0) } }) else { return nil }
        return number
    }
}

struct NativeLiveLineSelection {
    let channels: [TVChannel]
    let index: Int

    init?(playlist: [TVChannel], selected: TVChannel) {
        guard selected.replay == nil, !selected.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              playlist.contains(selected) else { return nil }
        var seen = Set<String>()
        var entries: [TVChannel] = []
        for channel in playlist where channel.name == selected.name && channel.group == selected.group {
            guard (channel.tvgId ?? "") == (selected.tvgId ?? ""),
                  channel.declaredChannelNumber == selected.declaredChannelNumber,
                  channel.replay == nil, channel.headersRequired != true, MediaAddress.valid(channel.url),
                  seen.insert(channel.url).inserted else { continue }
            entries.append(channel.url == selected.url ? selected : channel)
        }
        guard selected.headersRequired != true, entries.count > 1,
              let index = entries.firstIndex(of: selected) else { return nil }
        channels = entries
        self.index = index
    }

    var next: TVChannel { channels[(index + 1) % channels.count] }
}

struct NativeNumberedChannel: Identifiable {
    let id: Int
    let channel: TVChannel
    let number: String?

    static func playlist(_ channels: [TVChannel]) -> [Self] {
        var next = 0
        return channels.enumerated().map { index, channel in
            if let number = channel.declaredChannelNumber {
                return Self(id: index, channel: channel, number: number)
            }
            next += 1
            return Self(id: index, channel: channel, number: String(next))
        }
    }

    static func uniqueMatch(_ entries: [Self], query: String) -> TVChannel? {
        guard let number = TVChannel.validChannelNumber(query) else { return nil }
        var found: TVChannel?
        for entry in entries where entry.number == number {
            guard found == nil else { return nil }
            found = entry.channel
        }
        return found
    }
}

struct TVPlaylistResponse: Decodable {
    let channels: [TVChannel]
    let total: Int
    let epgSuggestion: String?
}

private struct TextImportRequest: Encodable {
    let content: String
}

struct TVNextAPI {
    let server: URL
    var token: String? = nil

    func parsePlaylist(_ content: String) async throws -> TVPlaylistResponse {
        guard let scheme = server.scheme?.lowercased(),
              scheme == "https" || scheme == "http" else {
            throw APIError.invalidServer
        }
        let endpoint = server.appending(path: "api/v1/playlists/parse")
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(TextImportRequest(content: content))
        request.timeoutInterval = 20

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 200 else {
            throw APIError.serverRejected
        }
        return try JSONDecoder().decode(TVPlaylistResponse.self, from: data)
    }
}

enum APIError: LocalizedError {
    case invalidServer
    case serverRejected

    var errorDescription: String? {
        switch self {
        case .invalidServer: return "服务器 URL 必须使用 http 或 https。"
        case .serverRejected: return "服务器无法解析播放列表，请检查地址与输入内容。"
        }
    }
}
