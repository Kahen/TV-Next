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
    var hlsHint: Bool? = nil
    // A relay capability belongs to the active player only and is never encoded.
    var replay: NativeReplaySession? = nil
    // Ephemeral selection for retry. Never encoded or written to UserDefaults.
    var replaySelection: NativeReplaySelection? = nil
    private enum CodingKeys: String, CodingKey { case name, url, group, logo, tvgId, headers, headersRequired, timeshift, catchup, tvgName, channelNumber, hlsHint }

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

private struct NativeLibraryChannelIdentity: Hashable {
    let group: String
    let name: String
    let epgID: String
    let declaredNumber: String?

    init(_ channel: TVChannel) {
        group = channel.group
        name = channel.name
        epgID = channel.tvgId ?? ""
        declaredNumber = channel.declaredChannelNumber
    }
}

func playableLibraryChannel(_ channel: TVChannel) -> Bool {
    channel.replay == nil && channel.headersRequired != true && MediaAddress.valid(channel.url)
}

struct NativeLiveChannelNeighbors {
    let previous: TVChannel?
    let next: TVChannel?

    init?(playlist: [TVChannel], selected: TVChannel, acrossGroups: Bool = false) {
        guard playableLibraryChannel(selected), playlist.contains(selected) else { return nil }
        let selectedIdentity = NativeLibraryChannelIdentity(selected)
        var groups: [String: [TVChannel]] = [:]
        var groupOrder: [String] = []
        var seen = Set<NativeLibraryChannelIdentity>()
        for channel in playlist where acrossGroups || channel.group == selected.group {
            if groups[channel.group] == nil {
                groupOrder.append(channel.group)
                groups[channel.group] = []
            }
            guard playableLibraryChannel(channel), seen.insert(NativeLibraryChannelIdentity(channel)).inserted else { continue }
            groups[channel.group, default: []].append(channel)
        }
        guard let entries = groups[selected.group],
              let current = entries.firstIndex(where: { NativeLibraryChannelIdentity($0) == selectedIdentity }) else { return nil }
        let playableGroups = groupOrder.filter { groups[$0]?.isEmpty == false }
        var beforeBoundary: TVChannel?
        var afterBoundary: TVChannel?
        if acrossGroups {
            if playableGroups.count > 1, let index = playableGroups.firstIndex(of: selected.group) {
                let count = playableGroups.count
                beforeBoundary = groups[playableGroups[(index + count - 1) % count]]?.last
                afterBoundary = groups[playableGroups[(index + 1) % count]]?.first
            }
        } else if entries.count > 1 {
            beforeBoundary = entries.last
            afterBoundary = entries.first
        }
        previous = current > 0 ? entries[current - 1] : beforeBoundary
        next = current + 1 < entries.count ? entries[current + 1] : afterBoundary
        guard previous != nil || next != nil else { return nil }
    }
}

struct NativeLiveLineSelection {
    let channels: [TVChannel]
    let index: Int

    init?(playlist: [TVChannel], selected: TVChannel) {
        guard selected.replay == nil, !selected.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              playlist.contains(selected) else { return nil }
        let identity = NativeLibraryChannelIdentity(selected)
        var seen = Set<String>()
        var entries: [TVChannel] = []
        for channel in playlist where NativeLibraryChannelIdentity(channel) == identity {
            guard playableLibraryChannel(channel), seen.insert(channel.url).inserted else { continue }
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
