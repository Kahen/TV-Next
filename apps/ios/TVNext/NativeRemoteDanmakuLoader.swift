import Combine
import Foundation

@MainActor
final class NativeRemoteDanmakuLoader: ObservableObject {
    enum AutomaticKind: Equatable { case attached, search }
    typealias Fetch = @MainActor (TVNextAPI, String) async throws -> String
    typealias Resolve = @MainActor () async throws -> NativePlaybackResource?
    @Published private(set) var automaticError: String?
    private let fetch: Fetch
    private let search: NativeDanmakuSearch.Fetch
    private var request = UUID()
    private var task: Task<Void, Never>?
    private var automatic: AutomaticKind?
    private var noticeKind: AutomaticKind?

    init(search: @escaping NativeDanmakuSearch.Fetch = { api, query in
        try await api.request("danmaku/search", body: query)
    }, fetch: @escaping Fetch = { api, url in
        let response: NativeTextResponse = try await api.request("resources/text", body: NativeResourceRequest(url: url))
        return response.content
    }) {
        self.search = search
        self.fetch = fetch
    }

    @discardableResult
    func loadFirst(_ sources: [NativePlaybackResource], enabled: Bool, visible: Bool, api: TVNextAPI,
                   isCurrent: @escaping @MainActor () -> Bool,
                   apply: @escaping @MainActor ([DanmakuComment]) -> Void) -> Task<Void, Never>? {
        // Original TV selects the first entry, not the first one that can load.
        guard enabled, visible, isCurrent(), let source = sources.first,
              let url = URL(string: source.url), let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme), url.host?.isEmpty == false,
              url.user == nil, url.password == nil else { return nil }
        return start(api: api, automatic: .attached, isCurrent: isCurrent, resolve: { source }, apply: apply)
    }

    @discardableResult
    func searchIfMissing(_ query: NativeDanmakuSearchRequest?, attached: [NativePlaybackResource], enabled: Bool,
                         visible: Bool, api: TVNextAPI, isCurrent: @escaping @MainActor () -> Bool,
                         apply: @escaping @MainActor ([DanmakuComment]) -> Void) -> Task<Void, Never>? {
        guard enabled, visible, attached.isEmpty, isCurrent(), let query else { return nil }
        let search = self.search
        return start(api: api, automatic: .search, isCurrent: isCurrent, resolve: {
            let results = try await search(api, query)
            return results.first { NativeDanmakuSearch.httpURL($0.url) != nil }
        }, apply: apply)
    }

    @discardableResult
    func load(_ source: NativePlaybackResource, api: TVNextAPI,
              isCurrent: @escaping @MainActor () -> Bool,
              onFailure: @escaping @MainActor () -> Void = {},
              apply: @escaping @MainActor ([DanmakuComment]) -> Void) -> Task<Void, Never> {
        start(api: api, automatic: nil, isCurrent: isCurrent, resolve: { source }, onFailure: onFailure, apply: apply)
    }

    private func start(api: TVNextAPI, automatic kind: AutomaticKind?,
                       isCurrent: @escaping @MainActor () -> Bool, resolve: @escaping Resolve,
                       onFailure: @escaping @MainActor () -> Void = {},
                       apply: @escaping @MainActor ([DanmakuComment]) -> Void) -> Task<Void, Never> {
        cancel()
        let id = request
        automatic = kind
        let fetch = self.fetch
        let pending = Task { @MainActor [weak self] in
            defer {
                if let self, self.request == id { self.task = nil; self.automatic = nil }
            }
            @MainActor func current() -> Bool {
                !Task.isCancelled && self?.request == id && isCurrent()
            }
            do {
                guard current(), let source = try await resolve(), current() else { return }
                let text = try await fetch(api, source.url)
                guard current() else { return }
                apply(try DanmakuParser.parse(text))
            } catch {
                guard let self, current() else { return }
                if let kind {
                    self.noticeKind = kind
                    let unavailable = (error as? NativeRequestError)?.errorDescription?.lowercased() == "no danmaku api configured"
                    self.automaticError = switch kind {
                    case .attached: "未能自动加载站点弹幕，可手动选择来源重试。"
                    case .search: unavailable ? "服务器尚未配置弹幕搜索接口。" : "未能自动搜索弹幕，可手动搜索重试。"
                    }
                } else { onFailure() }
            }
        }
        task = pending
        return pending
    }

    func stopAutomatic(_ kind: AutomaticKind? = nil) {
        if let automatic, kind == nil || kind == automatic { cancel() }
        else if kind == nil || kind == noticeKind {
            automaticError = nil
            noticeKind = nil
        }
    }

    func cancel() {
        request = UUID()
        task?.cancel()
        task = nil
        automatic = nil
        automaticError = nil
        noticeKind = nil
    }
}
