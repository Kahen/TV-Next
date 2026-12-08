import Combine
import Foundation

enum NativeAttachedDanmakuPolicy: String, CaseIterable, Hashable, Identifiable {
    case onlyAttached = "only-attached"
    case merge, replace
    var id: Self { self }
    var label: String {
        switch self {
        case .onlyAttached: "不自动搜索"
        case .merge: "搜索并合并"
        case .replace: "搜索并优先显示结果"
        }
    }
}

@MainActor
final class NativeRemoteDanmakuLoader: ObservableObject {
    enum AutomaticKind: Equatable { case attached, search, combined }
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
        guard enabled, visible, isCurrent(), let source = firstAttached(sources) else { return nil }
        return start(api: api, automatic: .attached, isCurrent: isCurrent, resolve: { source }, apply: apply)
    }

    @discardableResult
    func searchIfMissing(_ query: NativeDanmakuSearchRequest?, attached: [NativePlaybackResource], enabled: Bool,
                         visible: Bool, api: TVNextAPI, isCurrent: @escaping @MainActor () -> Bool,
                         apply: @escaping @MainActor ([DanmakuComment]) -> Void) -> Task<Void, Never>? {
        guard enabled, visible, attached.isEmpty, isCurrent(), let query else { return nil }
        return start(api: api, automatic: .search, isCurrent: isCurrent, resolve: firstSearchMatch(query, api), apply: apply)
    }

    @discardableResult
    func searchWithAttached(_ query: NativeDanmakuSearchRequest, attached: [NativePlaybackResource],
                            loadAttached: Bool, policy: NativeAttachedDanmakuPolicy,
                            visible: Bool, api: TVNextAPI, isCurrent: @escaping @MainActor () -> Bool,
                            apply: @escaping @MainActor ([DanmakuComment]) -> Void) -> Task<Void, Never>? {
        guard visible, !attached.isEmpty, policy != .onlyAttached, isCurrent() else { return nil }
        let initial = loadAttached ? firstAttached(attached) : nil
        return start(api: api, automatic: .combined, isCurrent: isCurrent, resolve: firstSearchMatch(query, api),
                     initial: initial, policy: policy, apply: apply)
    }

    private func firstAttached(_ sources: [NativePlaybackResource]) -> NativePlaybackResource? {
        // Original TV selects the first entry, not the first one that can load.
        guard let source = sources.first, let url = URL(string: source.url),
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              url.host?.isEmpty == false, url.user == nil, url.password == nil else { return nil }
        return source
    }

    private func firstSearchMatch(_ query: NativeDanmakuSearchRequest, _ api: TVNextAPI) -> Resolve {
        let search = self.search
        return {
            let results = try await search(api, query)
            return results.first { NativeDanmakuSearch.httpURL($0.url) != nil }
        }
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
                       initial: NativePlaybackResource? = nil, policy: NativeAttachedDanmakuPolicy = .onlyAttached,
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
            var earlier: [DanmakuComment] = []
            var loadedInitial = false
            if let initial, current() {
                do {
                    let text = try await fetch(api, initial.url)
                    guard current() else { return }
                    earlier = try DanmakuParser.parse(text)
                    loadedInitial = true
                    apply(earlier)
                } catch {
                    guard let self, current() else { return }
                    self.noticeKind = .combined
                    self.automaticError = "未能加载站点附带弹幕，仍会尝试搜索。"
                }
            }
            do {
                guard current(), let source = try await resolve(), current(),
                      !loadedInitial || source.url != initial?.url else { return }
                let text = try await fetch(api, source.url)
                guard current() else { return }
                let comments = try DanmakuParser.parse(text)
                guard kind != .combined || !comments.isEmpty else { return }
                apply(policy == .merge ? DanmakuParser.combine(earlier, comments) : comments)
            } catch {
                guard let self, current() else { return }
                if let kind {
                    self.noticeKind = kind
                    let unavailable = (error as? NativeRequestError)?.errorDescription?.lowercased() == "no danmaku api configured"
                    self.automaticError = switch kind {
                    case .attached: "未能自动加载站点弹幕，可手动选择来源重试。"
                    case .search, .combined: unavailable ? "服务器尚未配置弹幕搜索接口。" : "未能自动搜索弹幕，可手动搜索重试。"
                    }
                } else { onFailure() }
            }
        }
        task = pending
        return pending
    }

    func stopAutomatic(_ kind: AutomaticKind? = nil) {
        if let automatic, kind == nil || kind == automatic || automatic == .combined { cancel() }
        else if kind == nil || kind == noticeKind || noticeKind == .combined {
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
