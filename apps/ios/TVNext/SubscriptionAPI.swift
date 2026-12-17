import Foundation

struct NativeSubscription: Decodable {
    struct Site: Decodable, Identifiable {
        let key: String; let name: String; let type: Int; let searchable: Bool; let hidden: Bool; let support: String
        let danmakuSearch: Bool?
        let quickSearch: Bool?; let changeable: Bool?
        var id: String { key }
        var supported: Bool { [0,1,2,4].contains(type) || (type == 3 && support == "android-spider") }
    }
    struct Depot: Decodable, Identifiable { let name: String; let url: String; var id: String { url } }
    let content: String; let url: String; let sites: [Site]; let depots: [Depot]; let liveCount: Int; let warnings: [String]
    let danmakuProviderId: String?
}
struct NativeMediaItem: Decodable, Identifiable {
    let id: String; let name: String; let remarks: String?; let folder: Bool?; let action: String?
}
struct NativeMediaPage: Decodable {
    struct Category: Decodable, Identifiable { let id: String; let name: String }
    let categories: [Category]; let items: [NativeMediaItem]; let total: Int; let page: Int; let hasMore: Bool
    let filters: [String:[NativeSiteFilter]]?
}
struct NativeMediaDetail: Decodable {
    struct Episode: Decodable { let name: String; let playable: Bool }
    struct Line: Decodable { let name: String; let episodes: [Episode] }
    let item: NativeMediaItem; let description: String?; let lines: [Line]
}
struct NativePlaybackResource: Decodable, Identifiable { let name: String; let url: String; var id: String { url } }
struct NativePlaybackQuality: Codable, Identifiable, Equatable {
    let index: Int
    let name: String
    var id: Int { index }

    static func usable(_ raw: [Self]?) -> [Self] {
        guard let raw, (2...32).contains(raw.count) else { return [] }
        let valid = raw.filter {
            (0..<32).contains($0.index) && !$0.name.isEmpty && $0.name.count <= 80 &&
                $0.name.trimmingCharacters(in: .whitespacesAndNewlines) == $0.name &&
                $0.name.rangeOfCharacter(from: .controlCharacters) == nil
        }
        let unique = valid.filter { choice in
            valid.filter { $0.index == choice.index || $0.name == choice.name }.count == 1
        }
        return unique.count >= 2 ? unique : []
    }
}
struct NativeMediaPlayback: Decodable {
    let timeshift: NativeTimeshift?
    let url: String; let name: String; let lineName: String; let headers: [String:String]
    let danmaku: [NativePlaybackResource]; let subtitles: [NativePlaybackResource]
    let skipSegments: NativeProviderSkipSegments?
    let qualities: [NativePlaybackQuality]?
    let selectedQualityIndex: Int?
}
struct NativeSiteRequest: Encodable {
    var content = ""; var url = ""; var siteKey = ""; var categoryId: String?; var query: String?; var vodId: String?
    var page = 1; var lineIndex = 0; var episodeIndex = 0; var action: String?
    var filters: [String:String] = [:]
    var bypassCache = false
    var quality: NativePlaybackQuality?
}
struct NativeSubscriptionRequest: Encodable { let content: String; let url: String }
struct NativeResourceRequest: Encodable { let url: String }
struct NativeTextResponse: Decodable { let content: String }

extension TVNextAPI {
    func get<T: Decodable>(_ operation: String) async throws -> T {
        guard let scheme=server.scheme?.lowercased(),["http","https"].contains(scheme),server.host != nil,server.user == nil,server.password == nil else { throw APIError.invalidServer }
        var request=URLRequest(url:server.appending(path:"api/v1/"+operation));request.timeoutInterval=20
        if let token { request.setValue("Bearer " + token,forHTTPHeaderField:"Authorization") }
        let (bytes,response)=try await URLSession.shared.bytes(for:request)
        var data=Data()
        for try await byte in bytes { if data.count>=4_194_304 { throw APIError.serverRejected };data.append(byte) }
        guard let http=response as? HTTPURLResponse,http.statusCode==200 else {
            let error=try? JSONDecoder().decode([String:String].self,from:data)
            throw NativeRequestError.message(error?["error"] ?? "服务器请求失败")
        }
        return try JSONDecoder().decode(T.self,from:data)
    }

    func request<T: Decodable, Body: Encodable>(_ operation: String, body: Body) async throws -> T {
        guard let scheme = server.scheme?.lowercased(), ["http","https"].contains(scheme),
              server.host != nil, server.user == nil, server.password == nil else { throw APIError.invalidServer }
        var request = URLRequest(url: server.appending(path: "api/v1/" + operation))
        request.httpMethod = "POST"; request.timeoutInterval = 20
        if let token { request.setValue("Bearer " + token,forHTTPHeaderField:"Authorization") }
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        var data = Data()
        for try await byte in bytes {
            if data.count >= 4_194_304 { throw APIError.serverRejected }
            data.append(byte)
        }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            let error = try? JSONDecoder().decode([String:String].self,from:data)
            throw NativeRequestError.httpStatus((response as? HTTPURLResponse)?.statusCode,
                                                error?["error"] ?? "服务器请求失败")
        }
        return try JSONDecoder().decode(T.self, from: data)
    }
}
enum NativeRequestError: LocalizedError {
    case message(String)
    case httpStatus(Int?, String)
    var errorDescription: String? {
        switch self {
        case .message(let text), .httpStatus(_, let text): return text
        }
    }
    var retryablePlaybackResolverFailure: Bool {
        guard case let .httpStatus(status, _) = self, let status else { return false }
        return status == 502 || status == 504
    }
}

struct NativeCloudRequest: Encodable { let server: String; let token: String; let path: String; let password: String; let page: Int }
struct NativeCloudPage: Decodable {
    struct Entry: Decodable, Identifiable { let name: String; let directory: Bool; let size: Int64; var id: String { name } }
    let path: String; let entries: [Entry]; let page: Int; let hasMore: Bool
}
struct NativeCloudPlayback: Decodable { let url: String; let name: String; let headers: [String:String] }

struct NativeLiveRequest: Encodable { let content: String; let url: String; let liveIndex: Int }
struct NativeLiveResponse: Decodable { let channels: [TVChannel]; let warnings: [String]; let epgSuggestion: String?; let epgTimeZoneSuggestion: String? }

enum NativeCloudPlaybackValidation {
    /// Cloud URLs are returned by a self-hosted service, not by the user-facing URL field.
    /// Reject non-network schemes and URL-embedded credentials before handing them to AVPlayer.
    static func validated(_ playback: NativeCloudPlayback) -> NativeCloudPlayback? {
        let raw = playback.url
        guard !raw.isEmpty, raw.utf8.count <= 8192,
              !raw.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0) }),
              let url = URLComponents(string: raw),
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil, url.fragment == nil,
              playback.headers.count <= 32 else { return nil }
        let tokenCharacters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789!#$%&'*+-.^_`|~")
        for (name, value) in playback.headers {
            guard !name.isEmpty, name.utf8.count <= 128,
                  name.unicodeScalars.allSatisfy({ tokenCharacters.contains($0) }),
                  value.utf8.count <= 4096,
                  !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return nil }
        }
        return playback
    }
}
