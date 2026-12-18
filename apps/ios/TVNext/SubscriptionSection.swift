import CoreGraphics
import SwiftUI
import AVFoundation

struct SubscriptionSection: View {
    let serverURL: String
    var session: NativeHomeSession? = nil
    let onPlay: (NativeMediaPlayback, String, NativeDanmakuSearchRequest?, NativePlaybackSpeedTitle?, Int?, Bool) -> Int?
    /// Track ownership before a relayed player item is ready.
    let activePlaybackGeneration: () -> Int
    let activePlayerItem: () -> AVPlayerItem?
    var onImport: (([TVChannel], String?, String?) -> Void)? = nil
    @State private var address = ""
    @State private var content = ""
    @State private var rememberURL = false
    @State private var document: NativeSubscription?
    @State private var siteKey = ""
    @State private var query = ""
    @State private var appliedSearchQuery: String?
    @State private var page: NativeMediaPage?
    @State private var mode = "home"
    @State private var category: String?
    @State private var filterCatalog: [String:[NativeSiteFilter]]=[:]
    @State private var filters: [String:String]=[:]
    @State private var appliedFilters: [String:String]=[:]
    @State private var actionResult: NativeSubscriptionAction?
    @State private var actionBrowser: NativeActionBrowserPage?
    @State private var retryAction: NativeActionRetryContext?
    @State private var detail: NativeMediaDetail?
    @State private var searchTargetKey = NativeSearchTarget.all
    @State private var crossSiteResults: [NativeSearchHit<NativeMediaItem>] = []
    @State private var crossSiteResultQuery = ""
    @State private var crossSiteFailures: [String] = []
    @State private var crossSiteFailedKeys: [String] = []
    @State private var crossSiteSearchKeyword: String?
    @State private var crossSiteSourceOrder: [String] = []
    @State private var crossSiteSourceNames: [String: String] = [:]
    @State private var crossSiteWarnings: [String] = []
    @State private var crossSiteWarningState = NativeSearchWarningState.empty
    @State private var crossSiteCompleted = false
    @State private var pageJump = ""
    @State private var crossSiteSelectedProvider = ""
    @State private var line = 0
    @State private var autoLineFallback = false
    @State private var lineFallbackNotice: String?
    @State private var lastPlayedEpisode: Int?
    @State private var autoAdvance = false
    @State private var ownedPlaybackGeneration: Int?
    @State private var qualityChoices: [NativePlaybackQuality] = []
    @State private var selectedQualityIndex: Int?
    @State private var episodeQuery = ""
    @State private var episodeOrder = NativeEpisodeOrder()
    @State private var rememberedEpisode: (line: Int, index: Int)?
    @State private var episodeOrderTitle: NativePlaybackSpeedTitle?
    private let episodeOrderStore = NativeEpisodeOrderStore()
    @State private var error: String?
    @State private var busy = false
    @State private var alternateSearch: Task<Void, Never>?
    @State private var alternateSearchID = UUID()
    @State private var alternateResult: NativeSearchResult<NativeMediaItem>?
    @State private var alternateNames: [String: String] = [:]
    @State private var alternateError = false
    @State private var pending: Task<Void,Never>?
    @State private var generation = UUID()

    var body: some View {
        GroupBox("TVBox / FongMi 原版订阅") {
            VStack(alignment: .leading, spacing: 12) {
                TextField("订阅 URL / 相对路径基准", text: $address).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled().textFieldStyle(.roundedBorder)
                TextEditor(text: $content).frame(height: 100).font(.system(.footnote, design: .monospaced)).accessibilityLabel("订阅配置内容")
                Toggle("记住订阅地址（仅 URL，存入本机钥匙串）", isOn: $rememberURL)
                    .onChange(of: rememberURL) { _, enabled in
                        if !enabled && !NativeSubscriptionURLStore().clear() {
                            // A failed delete must not silently imply that a secret was erased.
                            rememberURL = true
                            error = "钥匙串删除失败，订阅地址仍可能保留。请稍后重试。"
                        }
                    }
                Button("清除保存的订阅地址") {
                    if NativeSubscriptionURLStore().clear() {
                        rememberURL = false
                        address = ""
                    } else {
                        error = "钥匙串删除失败，订阅地址仍可能保留。请稍后重试。"
                    }
                }.buttonStyle(.bordered).accessibilityIdentifier("clear-saved-subscription-url")
                Text("粘贴的配置正文不会保存；只有开启记住且使用订阅 URL 成功加载后，才保存地址。")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button("加载订阅") { load() }.buttonStyle(.borderedProminent).disabled(busy)
                    if busy { Button("取消") { pending?.cancel(); generation = UUID(); busy = false } }
                }
                if let error { Text(error).font(.caption).foregroundStyle(.red) }
                if let actionResult { actionView(actionResult) }
                if let document { documentView(document) }
                if let page { pageView(page) }
                if !crossSiteFailures.isEmpty {
                    Text("以下站点未完成搜索：" + crossSiteFailures.joined(separator: "、"))
                        .font(.caption).foregroundStyle(.orange)
                    Button("重试失败站点（\(crossSiteFailedKeys.count)）") { retryFailedSites() }
                        .buttonStyle(.bordered)
                        .disabled(busy || crossSiteFailedKeys.isEmpty)
                        .accessibilityIdentifier("retry-failed-cross-site-search")
                }
                ForEach(crossSiteWarnings, id: \.self) {
                    Text($0).font(.caption).foregroundStyle(.secondary)
                        .accessibilityIdentifier("cross-site-warning")
                }
                if crossSiteCompleted, let message = NativeCrossSiteSearch.emptyState(
                    resultCount: crossSiteResults.count,
                    failedCount: crossSiteFailedKeys.count,
                    selectedCount: crossSiteSourceOrder.count
                ) {
                    Text(message).font(.caption).foregroundStyle(.secondary)
                        .accessibilityIdentifier("cross-site-empty-state")
                }
                if !crossSiteResults.isEmpty {
                    LazyVStack(alignment: .leading) {
                        Text("跨站搜索结果").font(.headline)
                        TextField("筛选已加载的跨站结果", text: $crossSiteResultQuery)
                            .textFieldStyle(.roundedBorder)
                            .accessibilityIdentifier("cross-site-result-filter")
                        Picker("结果站点", selection: $crossSiteSelectedProvider) {
                            Text("全部站点").tag("")
                            ForEach(crossSiteSourceOrder, id: \.self) { key in
                                Text((crossSiteSourceNames[key] ?? key) + " · " + key).tag(key)
                            }
                        }.accessibilityIdentifier("cross-site-provider-filter")
                        let visibleHits = NativeCrossSiteResultFilter.visible(
                            filteredCrossSiteResults, selectedKey: crossSiteSelectedProvider,
                            searchedKeys: crossSiteSourceOrder
                        )
                        Text("显示 \(visibleHits.count) / \(crossSiteResults.count) 条").font(.caption).foregroundStyle(.secondary)
                        ForEach(visibleHits.indices, id: \.self) { index in
                            let hit = visibleHits[index]
                            Button(hit.item.name + " · " + (crossSiteSourceNames[hit.siteKey] ?? hit.siteKey)) {
                                inspect(hit.item, from: hit.siteKey)
                            }.disabled(busy).padding(.vertical, 4)
                        }
                    }
                }
                if let detail { detailView(detail) }
            }
        }
        .onAppear {
            if address.isEmpty, let stored = NativeSubscriptionURLStore().read() {
                address = stored
                rememberURL = true
            }
        }
        .sheet(item: $actionBrowser) { browser in
            NativeActionBrowser(url: browser.url)
                .ignoresSafeArea()
        }
        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)) { event in
            guard autoAdvance, !busy, let finished = event.object as? AVPlayerItem,
                  NativeEpisodeNavigation.ownsPlayback(ownedPlaybackGeneration, current: activePlaybackGeneration()),
                  finished === activePlayerItem(),
                  let detail, detail.lines.indices.contains(line) else { return }
            let playable = detail.lines[line].episodes.map(\.playable)
            if let next = NativeEpisodeNavigation.adjacent(to: lastPlayedEpisode, playable: playable, direction: 1, reversed: episodeOrder.reversePlayback) {
                // Invalidate before the asynchronous request to avoid duplicate EOF events.
                ownedPlaybackGeneration = nil
                play(next)
            }
        }
        .onDisappear { pending?.cancel(); ownedPlaybackGeneration = nil; actionResult = nil; actionBrowser = nil; retryAction = nil; clearCrossSiteSearch() }
        .onChange(of:serverURL) { _,_ in autoLineFallback=false;pending?.cancel();generation=UUID();busy=false;ownedPlaybackGeneration=nil;lastPlayedEpisode=nil;document=nil;page=nil;detail=nil;lastPlayedEpisode=nil;actionResult=nil;actionBrowser=nil;retryAction=nil;filterCatalog=[:];filters=[:];appliedFilters=[:];category=nil;siteKey="";searchTargetKey=NativeSearchTarget.all;appliedSearchQuery=nil;clearCrossSiteSearch() }
        .onChange(of:session?.token) { _,_ in pending?.cancel();generation=UUID();busy=false;ownedPlaybackGeneration=nil;lastPlayedEpisode=nil;actionResult=nil;actionBrowser=nil;retryAction=nil;clearCrossSiteSearch() }
    }
    private func run(_ operation: @escaping (TVNextAPI, UUID) async throws -> Void) {
        pending?.cancel()
        let id = UUID(); generation = id; busy = true; error = nil; actionResult = nil; retryAction = nil; lineFallbackNotice = nil
        pending = Task { @MainActor in
            do {
                guard let url = URL(string: serverURL) else { throw APIError.invalidServer }
                try await operation(TVNextAPI(server: url,token:session?.token),id)
            } catch { if generation == id && !Task.isCancelled { self.error = error.localizedDescription } }
            if generation == id { busy = false }
        }
    }
    private var filteredCrossSiteResults: [NativeSearchHit<NativeMediaItem>] {
        NativeCrossSiteResultFilter.apply(crossSiteResults, query: crossSiteResultQuery, names: crossSiteSourceNames)
    }
    private func clearCrossSiteSearch() {
        clearAlternateSearch()
        crossSiteResultQuery = ""
        crossSiteResults = []; crossSiteFailures = []; crossSiteFailedKeys = []
        crossSiteSelectedProvider = ""; crossSiteSearchKeyword = nil; crossSiteSourceOrder = []; crossSiteSourceNames = [:]; crossSiteWarnings = []; crossSiteWarningState = .empty; crossSiteCompleted = false
    }
    private func switchDetailSite(_ key: String) {
        var scope = NativeSiteBrowsingContext(
            siteKey: siteKey, category: category, mode: mode,
            filterCatalog: filterCatalog, filters: filters, appliedFilters: appliedFilters
        )
        if scope.switchToDetailSite(key) {
            siteKey = scope.siteKey; category = scope.category; mode = scope.mode
            filterCatalog = scope.filterCatalog; filters = scope.filters
            appliedFilters = scope.appliedFilters; page = nil
        }
    }
    private func load(_ url: String? = nil) {
        autoLineFallback = false
        clearAlternateSearch()
        let targetURL = url ?? address
        let inlineContent = url == nil ? content : ""
        let shouldSaveURL = rememberURL && inlineContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        run { api, id in
            let result: NativeSubscription = try await api.request("subscriptions/load", body: NativeSubscriptionRequest(content: inlineContent, url: targetURL))
            guard generation == id, !Task.isCancelled else { return }
            document = result; searchTargetKey = NativeSearchTarget.all; page = nil; detail = nil; actionResult = nil; retryAction = nil; lastPlayedEpisode = nil; ownedPlaybackGeneration = nil; siteKey = "";filterCatalog=[:];filters=[:];appliedFilters=[:];category=nil;appliedSearchQuery=nil;clearCrossSiteSearch()
            // URL is only saved after a successful, current-generation remote load.
            // Never save pasted configurations or a URL on a failed/canceled request.
            if shouldSaveURL && rememberURL && !NativeSubscriptionURLStore().save(targetURL) {
                error = "订阅已加载，但无法安全保存地址。请检查 URL 和钥匙串权限。"
            }
        }
    }
    private func request(_ key: String? = nil) -> NativeSiteRequest {
        var r = NativeSiteRequest(); r.content = document?.content ?? ""; r.url = document?.url ?? ""
        r.siteKey = key ?? siteKey; r.categoryId = category; r.query = query;r.filters=appliedFilters
        return r
    }
    private func browse(_ key: String, operation: String = "home", number: Int = 1, type: String? = nil, selectedFilters: [String:String]? = nil,bypassCache: Bool=false,reuseSearchQuery: Bool=false) {
        let same=key==siteKey
        let wasSameCategory = same && (type ?? category)==category && mode=="category"
        let nextCategory=type ?? category
        let choices=operation != "category" ? [:] : selectedFilters ?? (same && nextCategory==category && mode=="category" ? appliedFilters : NativeSiteFilter.defaults((same ? filterCatalog:[:])[nextCategory ?? ""] ?? []))
        var r = request(key); r.page = number; r.categoryId = nextCategory;r.filters=choices;r.bypassCache=bypassCache
        // Paging and refresh must use the submitted search, not later edits to the text field.
        if operation == "search" {
            let snapshot = NativeSearchQuerySnapshot.resolve(draft: query, committed: appliedSearchQuery, reuseCommitted: reuseSearchQuery && same && mode == "search")
            guard let keyword = NativeFongMiSearchInput.validated(snapshot) else { return }
            r.query = keyword
        }
        run { api, id in
            let result: NativeMediaPage = try await api.request("subscriptions/" + operation, body: r)
            guard generation == id, !Task.isCancelled else { return }
            page = result; pageJump = String(result.page); detail = nil; actionResult = nil; retryAction = nil; ownedPlaybackGeneration = nil; siteKey = key; mode = operation; category = operation=="home" ? nil:r.categoryId;clearCrossSiteSearch()
            appliedSearchQuery = operation == "search" ? r.query : nil
            filterCatalog=same ? filterCatalog.merging(result.filters ?? [:],uniquingKeysWith:{ _,new in new }):result.filters ?? [:]
            appliedFilters=operation=="category" ? choices:[:]
            // Keep unsaved Picker edits local; paging uses only the last applied values.
            if operation != "category" || number == 1 || !wasSameCategory {
                filters=operation=="category" ? choices:[:]
            }
        }
    }
    private func searchAll() {
        guard let document else { return }
        guard let keyword = NativeFongMiSearchInput.validated(query) else {
            error = "搜索词不能为空、包含控制字符或超过 256 个字符。"
            return
        }
        let sources = document.sites.filter { $0.searchable && !$0.hidden && $0.supported && ($0.type != 3 || session != nil) }
            .map { NativeSearchSource(key: $0.key, name: $0.name) }
        let scopedSources = NativeSearchTarget.resolve(sources, selectedKey: searchTargetKey)
        clearCrossSiteSearch(); page = nil; detail = nil
        guard !scopedSources.isEmpty else {
            crossSiteWarnings = ["当前订阅没有可搜索的已授权站点。"]
            return
        }
        crossSiteSearchKeyword = keyword
        let selected = NativeCrossSiteSearch.selectedSources(scopedSources)
        crossSiteSourceOrder = selected.map(\.key)
        // Bind displayed provenance to the actual eligible providers, not
        // an earlier hidden/unsupported duplicate in the raw subscription.
        crossSiteSourceNames = NativeCrossSiteSearch.selectedSourceNames(selected)
        run { api, id in
            let result = try await NativeCrossSiteSearch.search(sources: scopedSources, concurrency: document.sites.contains { $0.type == 3 && $0.supported } ? 2 : 4, fetch: { source, number in
                var r = NativeSiteRequest()
                r.content = document.content; r.url = document.url
                r.siteKey = source.key; r.query = keyword; r.page = number
                let response: NativeMediaPage = try await api.request("subscriptions/search", body: r)
                return NativeSearchPage(items: response.items, hasMore: response.hasMore)
            }, identity: { $0.id })
            guard generation == id, !Task.isCancelled else { return }
            crossSiteResults = result.items
            crossSiteFailures = result.failed
            crossSiteFailedKeys = result.failedKeys
            crossSiteWarningState = result.warningState
            crossSiteWarnings = result.warnings
            crossSiteCompleted = true
        }
    }

    private func clearAlternateSearch() {
        alternateSearchID = UUID()
        alternateSearch?.cancel()
        alternateSearch = nil
        alternateResult = nil
        alternateNames = [:]
        alternateError = false
    }

    private func findAlternateSources(_ title: String) {
        guard let document, let url = URL(string: serverURL),
              NativeFongMiSearchInput.validated(title) != nil,
              document.sites.first(where: { $0.key == siteKey && !$0.hidden })?.changeable != false else { return }
        clearAlternateSearch()
        let id = alternateSearchID
        let candidates = NativeAlternateSubscriptionSearch.candidates(document.sites, excluding: siteKey,
                                                                      signedIn: session != nil)
        let sources = candidates.map { NativeSearchSource(key: $0.key, name: $0.name) }
        alternateNames = NativeCrossSiteSearch.selectedSourceNames(sources)
        let api = TVNextAPI(server: url, token: session?.token)
        alternateSearch = Task { @MainActor in
            defer { if alternateSearchID == id { alternateSearch = nil } }
            do {
                let result = try await NativeCrossSiteSearch.search(sources: sources,
                    concurrency: candidates.contains { $0.type == 3 } ? 2 : 4, fetch: { source, page in
                        var request = NativeSiteRequest()
                        request.content = document.content; request.url = document.url
                        request.siteKey = source.key; request.query = title; request.page = page
                        let response: NativeMediaPage = try await api.request("subscriptions/search", body: request)
                        return NativeSearchPage(items: NativeAlternateSubscriptionSearch.matches(response.items, title: title),
                                                hasMore: response.hasMore)
                    }, identity: { $0.id })
                guard alternateSearchID == id, !Task.isCancelled else { return }
                alternateResult = result
            } catch {
                if alternateSearchID == id, !Task.isCancelled { alternateError = true }
            }
        }
    }

    /// Retry only failed provider keys, using the original submitted keyword
    /// even if the text field has since changed. Never reuse a display name
    /// for routing: multiple providers may share the same visible name.
    private func retryFailedSites() {
        guard let document, let keyword = crossSiteSearchKeyword,
              !crossSiteFailedKeys.isEmpty else { return }
        let eligible = document.sites.filter {
            $0.searchable && !$0.hidden && $0.supported && ($0.type != 3 || session != nil)
        }.map { NativeSearchSource(key: $0.key, name: $0.name) }
        let sources = NativeCrossSiteSearch.failedOnlySources(
            eligible, failedKeys: crossSiteFailedKeys, searchedKeys: crossSiteSourceOrder
        )
        guard !sources.isEmpty else { return }
        let sourceOrder = crossSiteSourceOrder
        run { api, id in
            let retry = try await NativeCrossSiteSearch.search(
                sources: sources,
                concurrency: sources.contains { key in document.sites.contains { $0.key == key.key && $0.type == 3 } } ? 2 : 4,
                fetch: { source, number in
                    var r = NativeSiteRequest()
                    r.content = document.content; r.url = document.url
                    r.siteKey = source.key; r.query = keyword; r.page = number
                    let response: NativeMediaPage = try await api.request("subscriptions/search", body: r)
                    return NativeSearchPage(items: response.items, hasMore: response.hasMore)
                },
                identity: { $0.id }
            )
            guard generation == id, !Task.isCancelled else { return }
            let recovered = Set(sources.map(\.key)).subtracting(retry.failedKeys)
            crossSiteResults = NativeCrossSiteSearch.mergeRetry(
                previous: crossSiteResults, refreshed: retry.items,
                recoveredKeys: recovered, sourceOrder: sourceOrder,
                identity: { $0.id }
            )
            crossSiteFailures = retry.failed
            crossSiteFailedKeys = retry.failedKeys
            crossSiteCompleted = true
            crossSiteWarningState = crossSiteWarningState.replacingRecoveredProviders(
                with: retry.warningState, recoveredKeys: recovered
            )
            crossSiteWarnings = crossSiteWarningState.messages
        }
    }
    private func loadLive(_ index: Int) {
        guard let document else { return }
        run { api, id in
            let result: NativeLiveResponse = try await api.request("subscriptions/live",body:NativeLiveRequest(content:document.content,url:document.url,liveIndex:index))
            guard generation == id, !Task.isCancelled else { return }
            onImport?(result.channels, result.epgSuggestion, result.epgTimeZoneSuggestion)
            if !result.warnings.isEmpty { error = result.warnings.joined(separator: " · ") }
        }
    }
    private func inspect(_ item: NativeMediaItem, from key: String? = nil) {
        clearAlternateSearch()
        let targetKey = key ?? siteKey
        if item.folder == true { browse(targetKey,operation:"category",type:item.id); return }
        if let action = item.action, !action.isEmpty {
            performAction(site: targetKey, action: action)
            return
        }
        var r = request(targetKey); r.vodId = item.id
        run { api, id in
            let result: NativeMediaDetail = try await api.request("subscriptions/detail",body:r)
            guard generation == id, !Task.isCancelled else { return }
            switchDetailSite(targetKey)
            detail = result; lastPlayedEpisode = nil; ownedPlaybackGeneration = nil; episodeQuery = ""
            let orderTitle = NativePlaybackSpeedTitle(subscription: r.content.isEmpty ? r.url : r.content,
                                                      site: targetKey, title: result.item.id)
            episodeOrderTitle = orderTitle
            episodeOrder = episodeOrderStore.order(for: orderTitle)
            line = NativeSubscriptionLineMemory.restoredLine(lines: result.lines, digest: episodeOrder.lastLineDigest) ?? 0
            rememberedEpisode = nil
            if result.lines.indices.contains(line),
               let index = NativeSubscriptionLineMemory.restoredEpisode(
                   episodes: result.lines[line].episodes, title: orderTitle,
                   line: NativeSubscriptionLineMemory.rememberedDigest(lines: result.lines, index: line),
                   digest: episodeOrder.lastEpisodeDigest) {
                rememberedEpisode = (line: line, index: index)
            }
            retryAction = nil
            actionResult = nil
        }
    }
    private func episodeOrderBinding(_ field: WritableKeyPath<NativeEpisodeOrder, Bool>) -> Binding<Bool> {
        Binding(get: { episodeOrder[keyPath: field] }, set: { value in
            guard !busy, detail != nil else { return }
            var next = episodeOrder
            next[keyPath: field] = value
            episodeOrder = next
            episodeOrderStore.save(next, for: episodeOrderTitle)
        })
    }

    private func performAction(site: String, action: String, fallback: NativeSubscriptionAction? = nil) {
        guard let document else { return }
        let context = NativeActionRetryContext(
            siteKey: site, action: action, subscriptionContent: document.content,
            subscriptionURL: document.url
        )
        var r = request(site); r.action = action
        run { api, id in
            do {
                let result: NativeSubscriptionAction = try await api.request("subscriptions/action", body: r)
                guard generation == id, !Task.isCancelled else { return }
                switchDetailSite(site)
                detail = nil
                ownedPlaybackGeneration = nil
                actionResult = result
                retryAction = result.link != nil ? context : nil
            } catch {
                if generation == id, !Task.isCancelled,
                   let context, let fallback, fallback.link != nil, let current = self.document,
                   context.matches(siteKey: siteKey, subscriptionContent: current.content,
                                   subscriptionURL: current.url) {
                    actionResult = fallback
                    retryAction = context
                }
                throw error
            }
        }
    }
    private func retryBrowserAction() {
        guard !busy, let context = retryAction, let fallback = actionResult,
              fallback.link != nil, let document,
              context.matches(siteKey: siteKey, subscriptionContent: document.content,
                              subscriptionURL: document.url) else {
            retryAction = nil
            return
        }
        performAction(site: context.siteKey, action: context.action, fallback: fallback)
    }
    private func selectLine(_ index: Int, in detail: NativeMediaDetail) {
        guard !busy, index != line, detail.lines.indices.contains(index) else { return }
        var matchingEpisode: Int?
        let lineOwner = ownedPlaybackGeneration
        if NativeEpisodeNavigation.ownsPlayback(lineOwner, current: activePlaybackGeneration()),
           let current = lastPlayedEpisode,
           detail.lines.indices.contains(line), detail.lines[line].episodes.indices.contains(current) {
            let title = detail.lines[line].episodes[current].name
            let candidates = detail.lines[index].episodes.map { (name: $0.name, playable: $0.playable) }
            matchingEpisode = NativeEpisodeNavigation.matchingEpisode(named: title, in: candidates)
        }
        line = index
        lastPlayedEpisode = nil
        ownedPlaybackGeneration = nil
        episodeQuery = ""
        if let matchingEpisode, let lineOwner { play(matchingEpisode, lineOwner: lineOwner) }
    }

    private func play(_ index: Int, quality: NativePlaybackQuality? = nil, lineOwner: Int? = nil, restart: Bool = false) {
        if restart, lineOwner == nil || lineOwner != ownedPlaybackGeneration { return }
        if let lineOwner, lineOwner != activePlaybackGeneration() { return }
        let qualityOwner = quality == nil ? nil : ownedPlaybackGeneration
        if let quality {
            guard !busy, let qualityOwner, qualityOwner == activePlaybackGeneration(),
                  lastPlayedEpisode == index, (restart ? quality.index == selectedQualityIndex : quality.index != selectedQualityIndex),
                  qualityChoices.contains(quality) else { return }
        }
        guard let detail, detail.lines.indices.contains(line),
              detail.lines[line].episodes.indices.contains(index),
              detail.lines[line].episodes[index].playable else { return }
        let selectedLine = line
        let selectedEpisode = detail.lines[selectedLine].episodes[index]
        let startingGeneration = activePlaybackGeneration()
        var r = request(); r.vodId = detail.item.id; r.lineIndex = selectedLine; r.episodeIndex = index; r.quality = quality
        let search = NativeDanmakuSearchRequest.forEpisode(
            siteAllowsSearch: document?.sites.first(where: { $0.key == r.siteKey })?.danmakuSearch,
            name: detail.item.name, episode: selectedEpisode.name, approvedProviderId: document?.danmakuProviderId)
        run { api, id in
            let result: NativeMediaPlayback
            var destination = (line: selectedLine, episode: index)
            do {
                result = try await api.request("subscriptions/play", body: r)
            } catch {
                guard quality == nil, generation == id, !Task.isCancelled, line == selectedLine,
                      startingGeneration == activePlaybackGeneration(), autoLineFallback,
                      document?.sites.first(where: { $0.key == r.siteKey })?.changeable != false,
                      (error as? NativeRequestError)?.retryablePlaybackResolverFailure == true,
                      let fallback = NativeEpisodeNavigation.nextLine(after: selectedLine, matching: selectedEpisode.name,
                        in: detail.lines.map { $0.episodes.map { (name: $0.name, playable: $0.playable) } })
                else { throw error }
                var retry = r
                retry.lineIndex = fallback.line
                retry.episodeIndex = fallback.episode
                result = try await api.request("subscriptions/play", body: retry)
                destination = fallback
            }
            guard generation == id, !Task.isCancelled, line == selectedLine else { return }
            if destination.line != selectedLine, startingGeneration != activePlaybackGeneration() { return }
            // Resolution may finish after a different media selection.
            if let lineOwner, lineOwner != activePlaybackGeneration() { return }
            if let quality, let qualityOwner {
                guard qualityOwner == activePlaybackGeneration(), qualityOwner == ownedPlaybackGeneration else { return }
                guard result.selectedQualityIndex == quality.index else {
                    throw NativeRequestError.message("站点未返回所选清晰度。")
                }
            }
            let speedTitle = NativePlaybackSpeedTitle(subscription: r.content.isEmpty ? r.url : r.content,
                                                     site: r.siteKey, title: detail.item.id)
            let chosen = detail.lines[destination.line].episodes[destination.episode]
            let playbackTitle = NativeFongMiEpisodeTitle.compose(series: detail.item.name, episode: chosen.name)
            guard let committed = onPlay(result, playbackTitle, search, speedTitle, qualityOwner ?? lineOwner, restart) else { return }
            let rememberedLine = NativeSubscriptionLineMemory.rememberedDigest(lines: detail.lines, index: destination.line)
            let episodeDigest = NativeSubscriptionLineMemory.rememberedEpisode(
                episodes: detail.lines[destination.line].episodes, index: destination.episode,
                title: speedTitle, line: rememberedLine)
            if episodeOrder.lastLineDigest != rememberedLine || episodeOrder.lastEpisodeDigest != episodeDigest {
                episodeOrder.lastLineDigest = rememberedLine
                episodeOrder.lastEpisodeDigest = episodeDigest
                episodeOrderStore.save(episodeOrder, for: speedTitle)
            }
            rememberedEpisode = episodeDigest == nil ? nil : (line: destination.line, index: destination.episode)
            if destination.line != selectedLine {
                line = destination.line
                lineFallbackNotice = "原线路解析失败，已切换到：" + detail.lines[destination.line].name
            }
            lastPlayedEpisode = destination.episode
            ownedPlaybackGeneration = committed
            qualityChoices = NativePlaybackQuality.usable(result.qualities)
            selectedQualityIndex = result.selectedQualityIndex
        }
    }
    @ViewBuilder private func actionView(_ result: NativeSubscriptionAction) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let message = result.message { Text(message).font(.callout) }
            if let link = result.link {
                if let safeURL = NativeActionBrowserPolicy.approvedURL(link) {
                    Button("在应用内打开站点登录/操作页面") {
                        actionBrowser = NativeActionBrowserPage(url: safeURL)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("open-native-action-browser")
                }
                if let qrURL = result.qrURL {
                    SubscriptionActionQRView(action: result, url: qrURL).id(qrURL)
                }
                Link("在外部浏览器打开站点网页", destination: link)
                    .accessibilityHint("会离开当前应用，不会自动登录或同步 Cookie")
                if retryAction != nil {
                    Button("完成网页操作后重新请求") { retryBrowserAction() }
                        .buttonStyle(.bordered).disabled(busy)
                        .accessibilityIdentifier("retry-subscription-web-action")
                    Text("仅在返回应用后手动重试当前操作；不会读取浏览器 Cookie 或自动提交登录信息。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if result.limitedBrowserFeatures {
                Text("站点网页支持手动操作，登录状态不会同步到应用。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if result.unsupported {
                Text("站点返回了未支持的操作指令或不安全的网址，未执行。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.accessibilityElement(children: .contain)
    }
    @ViewBuilder private func documentView(_ doc: NativeSubscription) -> some View {
        ForEach(0..<min(doc.liveCount,50),id: \.self) { index in
            Button("导入直播源 \(index + 1)") { loadLive(index) }.disabled(busy)
        }
        ForEach(doc.warnings, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
        ForEach(doc.depots) { depot in Button(depot.name) { load(depot.url) }.disabled(busy) }
        ScrollView(.horizontal) {
            HStack { ForEach(doc.sites.filter { !$0.hidden }) { site in
                Button(site.name + (site.supported ? (site.type == 3 && session == nil ? " · 请先登录" : "") : " · 需 Spider 适配")) { browse(site.key) }
                    .buttonStyle(.bordered).disabled(busy || !site.supported || (site.type == 3 && session == nil))
            } }
        }
        let eligibleSearchSites = NativeSearchTarget.eligible(doc.sites.filter {
            $0.searchable && !$0.hidden && $0.supported && ($0.type != 3 || session != nil)
        }.map { NativeSearchSource(key: $0.key, name: $0.name) })
        Picker("跨站搜索范围", selection: $searchTargetKey) {
            Text("全部可用站点（最多 16 个）").tag(NativeSearchTarget.all)
            ForEach(eligibleSearchSites, id: \.key) { source in
                let label = NativeCrossSiteSearch.displayName(source)
                Text(label == source.key ? label : label + " · " + source.key).tag(source.key)
            }
        }.disabled(busy)
        HStack {
            TextField("搜索当前站点",text:$query).textFieldStyle(.roundedBorder)
            Button("搜索") { browse(siteKey,operation:"search",number:1) }.disabled(busy || siteKey.isEmpty || NativeFongMiSearchInput.validated(query) == nil)
            Button("跨站搜索") { searchAll() }.disabled(busy || NativeFongMiSearchInput.validated(query) == nil)
        }
    }
    @ViewBuilder private func pageView(_ page: NativeMediaPage) -> some View {
        ScrollView(.horizontal) { HStack { ForEach(page.categories) { type in
            Button(type.name) { browse(siteKey,operation:"category",type:type.id) }.buttonStyle(.bordered).disabled(busy)
        } } }
        if mode=="category",let category,let entries=filterCatalog[category],!entries.isEmpty {
            VStack(alignment:.leading) {
                ForEach(entries) { filter in
                    Picker(filter.name.isEmpty ? filter.key:filter.name,selection:Binding(get:{ filters[filter.key] ?? filter.initial ?? "" },set:{ filters[filter.key]=$0 })) {
                        if !filter.value.contains(where:{ $0.v==(filters[filter.key] ?? filter.initial ?? "") }) { Text("默认").tag(filters[filter.key] ?? filter.initial ?? "") }
                        ForEach(filter.value,id:\.v) { value in Text(value.n.isEmpty ? (value.v.isEmpty ? "全部":value.v):value.n).tag(value.v) }
                    }.disabled(busy)
                }
                if entries.contains(where: { (filters[$0.key] ?? $0.initial ?? "") != (appliedFilters[$0.key] ?? $0.initial ?? "") }) {
                    Text("筛选尚未应用，翻页仍使用已应用条件").font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Button("应用筛选") { browse(siteKey,operation:"category",number:1,type:category,selectedFilters:NativeSiteFilter.defaults(entries).merging(filters,uniquingKeysWith:{ _,new in new })) }
                    Button("重置筛选") { browse(siteKey,operation:"category",number:1,type:category,selectedFilters:NativeSiteFilter.defaults(entries)) }
                }.disabled(busy)
            }
        }
        LazyVStack(alignment: .leading) { ForEach(page.items) { item in
            Button(item.name + (item.remarks.map { " · " + $0 } ?? "")) { inspect(item) }.disabled(busy).padding(.vertical,5)
        } }
        if mode=="search",session != nil { Button("刷新搜索结果") { browse(siteKey,operation:"search",number:page.page,bypassCache:true,reuseSearchQuery:true) }.disabled(busy) }
        pageJumpView(page)
        HStack {
            Button("上一页") { browse(siteKey,operation:mode,number:page.page-1,reuseSearchQuery:true) }.disabled(busy || page.page <= 1)
            Spacer(); Text("第 \(page.page) 页").font(.caption); Spacer()
            Button("下一页") { browse(siteKey,operation:mode,number:page.page+1,reuseSearchQuery:true) }.disabled(busy || !page.hasMore || page.page >= NativeFongMiPageJump.maximumPage)
        }
    }
    @ViewBuilder private func pageJumpView(_ page: NativeMediaPage) -> some View {
        HStack {
            TextField("跳转页码", text: $pageJump)
                .keyboardType(.numberPad)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("fongmi-page-jump-input")
            Button("跳转") {
                guard let target = NativeFongMiPageJump.parse(pageJump), target != page.page else { return }
                browse(siteKey, operation: mode, number: target, reuseSearchQuery: true)
            }
            .disabled(busy || NativeFongMiPageJump.parse(pageJump) == nil || NativeFongMiPageJump.parse(pageJump) == page.page)
            .accessibilityIdentifier("fongmi-page-jump-submit")
        }
    }
    @ViewBuilder private func alternateSourcesView(_ title: String) -> some View {
        if document?.sites.first(where: { $0.key == siteKey && !$0.hidden })?.changeable != false {
            Button("查找其他同名站源") { findAlternateSources(title) }
                .buttonStyle(.bordered)
                .disabled(busy || alternateSearch != nil || NativeFongMiSearchInput.validated(title) == nil)
                .accessibilityIdentifier("subscription-find-alternates")
            if alternateSearch != nil {
                ProgressView("正在查找其他同名站源…")
                Button("取消查找站源") { clearAlternateSearch() }.buttonStyle(.bordered)
            }
            if alternateError { Text("未能查找其他站源，可重新查找。").font(.caption) }
            if let result = alternateResult {
                if !result.failed.isEmpty {
                    Text("以下站点未完整返回结果：" + result.failed.joined(separator: "、"))
                        .font(.caption).foregroundStyle(.orange)
                }
                ForEach(result.warnings, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
                if result.items.isEmpty {
                    Text(alternateNames.isEmpty ? "没有可切换的已授权站点。" : "未找到其他同名站源。")
                        .font(.caption).accessibilityIdentifier("subscription-alternate-empty")
                } else {
                    LazyVStack(alignment: .leading) {
                        Text("其他同名站源").font(.headline)
                        ForEach(result.items.indices, id: \.self) { index in
                            let hit = result.items[index]
                            Button(hit.item.name + " · " + (alternateNames[hit.siteKey] ?? hit.siteKey)) {
                                inspect(hit.item, from: hit.siteKey)
                            }.disabled(busy)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private func detailView(_ detail: NativeMediaDetail) -> some View {
        Text(detail.item.name).font(.headline)
        if let text = detail.description { Text(text).font(.caption) }
        alternateSourcesView(detail.item.name)
        if detail.lines.count > 1, document?.sites.first(where: { $0.key == siteKey })?.changeable != false {
            Button {
                autoLineFallback.toggle()
            } label: {
                Label(autoLineFallback ? "解析失败时尝试下一条线路：开启" : "解析失败时尝试下一条线路：关闭",
                      systemImage: autoLineFallback ? "checkmark.square" : "square")
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.bordered)
            .disabled(busy)
            .accessibilityLabel("解析失败时尝试下一条线路")
            .accessibilityValue(autoLineFallback ? Text("开启") : Text("关闭"))
            .accessibilityIdentifier("subscription-auto-line-fallback")
        }
        if let lineFallbackNotice {
            Text(lineFallbackNotice).font(.caption).accessibilityIdentifier("subscription-line-fallback-notice")
        }
        ScrollView(.horizontal) { HStack { ForEach(detail.lines.indices,id:\.self) { i in
            Button(detail.lines[i].name) { selectLine(i, in: detail) }.buttonStyle(.bordered).disabled(busy)
        } } }
        if detail.lines.indices.contains(line) {
            let playable = detail.lines[line].episodes.map(\.playable)
            Toggle("播放结束自动下一集", isOn: $autoAdvance)
                .accessibilityIdentifier("subscription-auto-next")
            HStack {
                Button("从本线路第一集播放") {
                    if let index = NativeEpisodeNavigation.firstPlayable(playable) { play(index) }
                }
                .disabled(busy || NativeEpisodeNavigation.firstPlayable(playable) == nil)
                .accessibilityIdentifier("restart-subscription-line")
                let replay = NativeEpisodeNavigation.ownedReplayIndex(lastPlayedEpisode, playable: playable,
                    owner: ownedPlaybackGeneration, active: activePlaybackGeneration())
                Button("从头重播当前集") {
                    if let replay, let owner = ownedPlaybackGeneration {
                        let quality = qualityChoices.first { $0.index == selectedQualityIndex }
                        play(replay, quality: quality, lineOwner: owner, restart: true)
                    }
                }
                .disabled(busy || replay == nil)
                .accessibilityIdentifier("replay-subscription-episode")
            }
            HStack {
                Button("上一集") {
                    if let index = NativeEpisodeNavigation.adjacent(to: lastPlayedEpisode, playable: playable, direction: -1, reversed: episodeOrder.reversePlayback) { play(index) }
                }
                .disabled(busy || NativeEpisodeNavigation.adjacent(to: lastPlayedEpisode, playable: playable, direction: -1, reversed: episodeOrder.reversePlayback) == nil)
                .accessibilityIdentifier("previous-subscription-episode")
                if let lastPlayedEpisode { Text("已播放第 \(lastPlayedEpisode + 1) 集").font(.caption) }
                Button("下一集") {
                    if let index = NativeEpisodeNavigation.adjacent(to: lastPlayedEpisode, playable: playable, direction: 1, reversed: episodeOrder.reversePlayback) { play(index) }
                }
                .disabled(busy || NativeEpisodeNavigation.adjacent(to: lastPlayedEpisode, playable: playable, direction: 1, reversed: episodeOrder.reversePlayback) == nil)
                .accessibilityIdentifier("next-subscription-episode")
            }
            if let episode = lastPlayedEpisode, !qualityChoices.isEmpty,
               NativeEpisodeNavigation.ownsPlayback(ownedPlaybackGeneration, current: activePlaybackGeneration()) {
                Text("站点清晰度：" + (qualityChoices.first { $0.index == selectedQualityIndex }?.name ?? "站点默认"))
                    .accessibilityIdentifier("subscription-selected-quality")
                ScrollView(.horizontal) {
                    HStack {
                        ForEach(qualityChoices) { quality in
                            Button(quality.name) { play(episode, quality: quality) }
                                .buttonStyle(.bordered)
                                .disabled(busy || quality.index == selectedQualityIndex)
                                .accessibilityIdentifier("subscription-quality-\(quality.index)")
                        }
                    }
                }
            }
            let episodes = detail.lines[line].episodes
            if lastPlayedEpisode == nil, let rememberedEpisode, rememberedEpisode.line == line,
               episodes.indices.contains(rememberedEpisode.index), episodes[rememberedEpisode.index].playable {
                Button("打开上次选集：" + episodes[rememberedEpisode.index].name) {
                    play(rememberedEpisode.index)
                }
                .disabled(busy)
                .accessibilityIdentifier("resume-subscription-episode")
            }
            TextField("筛选当前线路的剧集", text: $episodeQuery)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("fongmi-episode-filter")
            if episodes.count > 1 {
                Toggle("倒序显示剧集", isOn: episodeOrderBinding(\.reverseList))
                    .disabled(busy)
                    .accessibilityIdentifier("fongmi-episode-list-reverse")
                Toggle("按倒序播放剧集", isOn: episodeOrderBinding(\.reversePlayback))
                    .disabled(busy)
                    .accessibilityIdentifier("fongmi-episode-playback-reverse")
            }
            let matching = NativeEpisodeFilter.indices(
                names: episodes.map(\.name), query: episodeQuery, reversed: episodeOrder.reverseList)
            Text("显示 \(matching.count) / \(episodes.count) 集")
                .font(.caption).foregroundStyle(.secondary)
            if matching.isEmpty {
                Text("当前线路没有匹配的剧集").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(matching, id: \.self) { i in
                let episode = episodes[i]
                Button(episode.name) { play(i) }.disabled(busy || !episode.playable)
            }
        }
    }
}


/// Local-only view filtering. Provider keys and original hit identity are unchanged.
enum NativeCrossSiteResultFilter {
    static func apply(_ hits: [NativeSearchHit<NativeMediaItem>], query: String, names: [String: String]) -> [NativeSearchHit<NativeMediaItem>] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return hits }
        return hits.filter { hit in
            hit.item.name.localizedStandardContains(needle) ||
            (names[hit.siteKey] ?? hit.siteKey).localizedStandardContains(needle)
        }
    }
}

enum NativeEpisodeFilter {
    /// Sort only the visible rows; playback continues to use provider indices.
    static func indices(names: [String], query: String, reversed: Bool = false) -> [Int] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = names.indices.filter {
            needle.isEmpty || names[$0].range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
        return reversed ? Array(matches.reversed()) : matches
    }
}


private struct SubscriptionActionQRView: View {
    let action: NativeSubscriptionAction
    let url: URL
    @State private var visible = false
    @State private var image: CGImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(visible ? "隐藏站点操作二维码" : "显示站点操作二维码") {
                if visible {
                    image = nil
                } else {
                    image = NativeSubscriptionActionQR.image(for: action)
                }
                visible.toggle()
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("toggle-subscription-action-qr")
            if visible {
                if let image {
                    Text("扫码前请确认站点：\(NativeSubscriptionActionQR.destination(for: url))")
                        .font(.caption)
                    Image(image, scale: 1, label: Text("站点操作二维码"))
                        .interpolation(.none)
                        .resizable().scaledToFit()
                        .frame(maxWidth: 240)
                        .accessibilityIdentifier("subscription-action-qr")
                    Text("二维码只包含网页地址，不会同步登录状态。")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("无法生成二维码，请手动打开网页。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}
