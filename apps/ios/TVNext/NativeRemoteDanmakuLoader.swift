import Combine
import Foundation

@MainActor
final class NativeRemoteDanmakuLoader: ObservableObject {
    typealias Fetch = @MainActor (TVNextAPI, String) async throws -> String
    @Published private(set) var automaticError: String?
    private let fetch: Fetch
    private var request = UUID()
    private var task: Task<Void, Never>?
    private var automatic = false

    init(fetch: @escaping Fetch = { api, url in
        let response: NativeTextResponse = try await api.request("resources/text", body: NativeResourceRequest(url: url))
        return response.content
    }) { self.fetch = fetch }

    @discardableResult
    func loadFirst(_ sources: [NativePlaybackResource], enabled: Bool, visible: Bool, api: TVNextAPI,
                   isCurrent: @escaping @MainActor () -> Bool,
                   apply: @escaping @MainActor ([DanmakuComment]) -> Void) -> Task<Void, Never>? {
        // Original TV selects the first entry, not the first one that can load.
        guard enabled, visible, isCurrent(), let source = sources.first,
              let url = URL(string: source.url), let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme), url.host?.isEmpty == false,
              url.user == nil, url.password == nil else { return nil }
        return load(source, api: api, automatically: true, isCurrent: isCurrent, apply: apply)
    }

    @discardableResult
    func load(_ source: NativePlaybackResource, api: TVNextAPI, automatically: Bool = false,
              isCurrent: @escaping @MainActor () -> Bool,
              onFailure: @escaping @MainActor () -> Void = {},
              apply: @escaping @MainActor ([DanmakuComment]) -> Void) -> Task<Void, Never> {
        cancel()
        let id = request
        automatic = automatically
        let fetch = self.fetch
        let pending = Task { @MainActor [weak self] in
            defer {
                if let self, self.request == id { self.task = nil; self.automatic = false }
            }
            do {
                guard !Task.isCancelled, isCurrent() else { return }
                let text = try await fetch(api, source.url)
                guard let self, !Task.isCancelled, self.request == id, isCurrent() else { return }
                apply(try DanmakuParser.parse(text))
            } catch {
                guard let self, !Task.isCancelled, self.request == id, isCurrent() else { return }
                if automatically { self.automaticError = "未能自动加载站点弹幕，可手动选择来源重试。" }
                else { onFailure() }
            }
        }
        task = pending
        return pending
    }

    func stopAutomatic() {
        if automatic { cancel() }
        else { automaticError = nil }
    }

    func cancel() {
        request = UUID()
        task?.cancel()
        task = nil
        automatic = false
        automaticError = nil
    }
}
