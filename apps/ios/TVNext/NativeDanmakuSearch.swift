import Combine
import Foundation

struct NativeDanmakuSearchRequest: Encodable, Equatable {
    let name: String
    let episode: String
    let providerId: String?

    init(name: String, episode: String, providerId: String? = nil) {
        self.name = name
        self.episode = episode
        self.providerId = Self.approvedID(providerId)
    }

    func preferringApprovedProvider(_ enabled: Bool) -> Self {
        Self(name: name, episode: episode, providerId: enabled ? providerId : nil)
    }

    private static func approvedID(_ value: String?) -> String? {
        guard let value, value.utf8.count == 64,
              value.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
        return value
    }

    static func validated(name: String, episode: String) -> Self? {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, [name, episode].allSatisfy({ text in
            text.utf16.count <= 160 && !text.unicodeScalars.contains { scalar in
                scalar.value <= 31 || (127...159).contains(scalar.value)
            }
        }) else { return nil }
        return Self(name: title, episode: episode.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    static func forEpisode(siteAllowsSearch: Bool?, name: String, episode: String,
                           approvedProviderId: String? = nil) -> Self? {
        guard siteAllowsSearch == true, let query = validated(name: name, episode: episode) else { return nil }
        return Self(name: query.name, episode: query.episode, providerId: approvedProviderId)
    }
}

struct NativeDanmakuSearchContext: Hashable {
    let generation: Int
    let server: String
}

@MainActor
final class NativeDanmakuSearch: ObservableObject {
    typealias Fetch = @MainActor (TVNextAPI, NativeDanmakuSearchRequest) async throws -> [NativePlaybackResource]
    @Published private(set) var matches: [NativePlaybackResource] = []
    @Published private(set) var notice: String?
    @Published private(set) var busy = false
    private let fetch: Fetch
    private var pending: Task<Void, Never>?
    private var request = UUID()

    init(fetch: @escaping Fetch = { api, body in
        try await api.request("danmaku/search", body: body)
    }) { self.fetch = fetch }

    @discardableResult
    func search(name: String, episode: String, server: String,
                isCurrent: @escaping @MainActor () -> Bool) -> Task<Void, Never>? {
        cancel()
        guard isCurrent() else { return nil }
        guard let body = NativeDanmakuSearchRequest.validated(name: name, episode: episode) else {
            notice = "请输入片名，片名和集数各不超过 160 个字符。"
            return nil
        }
        guard let url = Self.httpURL(server) else {
            notice = "请先设置有效的 TV-Next 服务器地址。"
            return nil
        }
        let fetch = self.fetch
        let id = request
        busy = true
        let task = Task { @MainActor [weak self] in
            defer {
                if let self, self.request == id { self.pending = nil; self.busy = false }
            }
            do {
                guard !Task.isCancelled, isCurrent() else { return }
                let result = try await fetch(TVNextAPI(server: url), body)
                guard let self, !Task.isCancelled, self.request == id, isCurrent() else { return }
                var matches: [NativePlaybackResource] = []
                var seen = Set<String>()
                for item in result where Self.httpURL(item.url) != nil && seen.insert(item.url).inserted {
                    matches.append(item)
                    if matches.count == 50 { break }
                }
                self.matches = matches
                if matches.isEmpty { self.notice = "没有找到可用的弹幕源。" }
            } catch {
                guard let self, !Task.isCancelled, self.request == id, isCurrent() else { return }
                let text = (error as? NativeRequestError)?.errorDescription?.lowercased()
                self.notice = text == "service unavailable" || text == "http 503" || text == "no danmaku api configured"
                    ? "服务器尚未配置弹幕搜索接口。"
                    : "搜索弹幕失败，请稍后重试。"
            }
        }
        pending = task
        return task
    }

    func cancel() {
        request = UUID()
        pending?.cancel()
        pending = nil
        matches = []
        notice = nil
        busy = false
    }

    static func httpURL(_ text: String) -> URL? {
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme), url.host?.isEmpty == false,
              url.user == nil, url.password == nil, url.fragment == nil else { return nil }
        return url
    }
}
