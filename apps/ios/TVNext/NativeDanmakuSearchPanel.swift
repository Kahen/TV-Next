import Foundation
import SwiftUI

@MainActor
struct NativeDanmakuSearchPanel: View {
    private enum Field: Hashable { case title, episode }
    @FocusState private var focused: Field?
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var search = NativeDanmakuSearch()
    @State private var name = ""
    @State private var episode = ""
    let context: NativeDanmakuSearchContext
    let isCurrent: @MainActor () -> Bool
    let onSelect: @MainActor (NativePlaybackResource) -> Void

    var body: some View {
        DisclosureGroup("按片名搜索弹幕") {
            VStack(alignment: .leading) {
                Text("点击搜索时，片名和集数才会发给服务器配置的弹幕接口。搜索结果需手动选择。")
                    .font(.caption).foregroundStyle(.secondary)
                TextField("弹幕片名", text: Binding(get: { name }, set: { value in
                    search.cancel()
                    name = value
                }))
                    .accessibilityIdentifier("danmaku-search-title")
                    .submitLabel(.search)
                    .focused($focused, equals: .title)
                    .onSubmit { submit() }
                TextField("弹幕集数（可选）", text: Binding(get: { episode }, set: { value in
                    search.cancel()
                    episode = value
                }))
                    .accessibilityIdentifier("danmaku-search-episode")
                    .submitLabel(.search)
                    .focused($focused, equals: .episode)
                    .onSubmit { submit() }
                Button("搜索弹幕", action: submit)
                    .buttonStyle(.bordered)
                    .disabled(search.busy || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if search.busy { ProgressView("正在搜索弹幕…") }
                if let notice = search.notice {
                    Text(notice).font(.caption).foregroundStyle(.secondary)
                }
                ForEach(search.matches) { resource in
                    Button("加载 " + resource.name) {
                        if isCurrent() { onSelect(resource) }
                    }.buttonStyle(.bordered)
                }
            }.textFieldStyle(.roundedBorder)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { search.cancel() }
        }
        .onDisappear { search.cancel() }
    }

    private func submit() {
        guard !search.busy else { return }
        if search.search(name: name, episode: episode, server: context.server, isCurrent: isCurrent) != nil {
            focused = nil
        }
    }
}
