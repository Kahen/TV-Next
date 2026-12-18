import CoreGraphics
import SwiftUI
import AVKit
import UniformTypeIdentifiers
import UIKit

private enum LibraryView: String, CaseIterable, Identifiable {
    case channels = "全部频道"
    case favorites = "收藏"
    case recent = "最近播放"

    var id: String { rawValue }
}

private struct ExternalCaptionPlacement: Hashable {
    let anchor: CaptionAlignment
    let position: CaptionPosition?

    init(_ line: CaptionDisplayLine) {
        anchor = line.alignment ?? .bottomCenter
        position = line.position
    }
}

/// Positions an ASS stack on the video image, not in any letterbox area.
private struct ExternalCaptionPositionLayout: Layout {
    let point: CaptionPosition
    let anchor: CaptionAlignment
    let fit: CaptionVideoFit
    let presentationSize: CGSize

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let stack = subviews.first else { return }
        let video = fit.videoRect(in: bounds, presentationSize: presentationSize)
        let x = CGFloat(point.x)
        let widthFraction: CGFloat = [1 - x, 2 * min(x, 1 - x), x][anchor.column]
        let horizontal: CGFloat = [0, 0.5, 1][anchor.column]
        let vertical: CGFloat = [1, 0.5, 0][anchor.row]
        stack.place(at: point.projected(in: video),
                    anchor: UnitPoint(x: horizontal, y: vertical),
                    proposal: ProposedViewSize(width: max(1, widthFraction * video.width), height: nil))
    }
}

struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var showingFullscreen = false
    @State private var scrollDestination: String?
    @State private var navigationRequest = UUID()
    @StateObject private var library = MediaLibraryStore()
    @StateObject private var offline = NativeOfflineDownloads()
    @StateObject private var remoteCaptions = NativeRemoteCaptionLoader()
    @StateObject private var remoteDanmakuLoader = NativeRemoteDanmakuLoader()
    @StateObject private var remote = NativeRemoteControl()
    @AppStorage("tv-next-api-url") private var serverURL = "http://localhost:8080"
    @AppStorage("tv-next-native-picture-fit-v1") private var pictureFit: NativePictureFit = .fit
    @AppStorage("tv-next-native-live-across-groups-v1") private var liveAcrossGroups = false
    @State private var homeSession: NativeHomeSession?
    @State private var danmaku: [DanmakuComment] = []
    @State private var danmakuOptions = DanmakuOptionsStore.load()
    @State private var remoteResourceKey: String?
    @State private var remoteDanmaku: [NativePlaybackResource] = []
    @State private var remoteSubtitles: [NativePlaybackResource] = []
    @State private var remoteResourceGeneration: Int?
    @AppStorage("tv-next-native-provider-danmaku-auto-v1") private var providerDanmakuAuto = false
    @AppStorage("tv-next-native-provider-danmaku-search-auto-v1") private var providerDanmakuSearch = false
    @AppStorage("tv-next-native-provider-danmaku-with-attached-v1")
    private var attachedDanmakuPolicy: NativeAttachedDanmakuPolicy = .onlyAttached
    @AppStorage("tv-next-native-danmaku-use-approved-provider-v1")
    private var useApprovedDanmakuProvider = false
    @State private var episodeDanmakuQuery: NativeDanmakuSearchRequest?
    @State private var choosingDanmaku = false
    @State private var manualURL = ""
    @State private var quickPlayError: String?
    @State private var playlistText = ""
    @State private var search = ""
    @State private var selection: LibraryView = .channels
    @State private var useRemoteParser = false
    @State private var isShowingFilePicker = false
    private struct MediaPickerRequest: Identifiable {
        let id = UUID()
        var folderPlayback: Int? = nil
    }

    @State private var mediaPickerRequest: MediaPickerRequest?
    @State private var mediaFolder: LocalMediaFolder?
    @State private var mediaFolderPlayback: Int?
    @State private var folderScanTask: Task<Void, Never>?
    @State private var folderGeneration = UUID()
    @State private var isShowingCaptionPicker = false
    @State private var isLoadingMedia = false
    @State private var mediaImportTask: Task<Void, Never>?
    @State private var captionImportTask: Task<Void, Never>?
    @State private var isLoadingCaption = false
    @State private var stagedMediaBytes: Int64 = 0
    @State private var stagedMediaTotal: Int64?
    @State private var localCaptionChoices: [URL] = []
    @State private var localCaptionDirectory: URL?
    @State private var localCaptionGeneration: Int?
    @State private var captionFileName: String?
    @State private var captionImportEncoding: CaptionTextEncoding = .unicode
    @AppStorage("tv-next-native-external-caption-size-v1") private var captionSizePercent = NativeCaptionAppearance.defaultPercent
    @ScaledMetric(relativeTo: .headline) private var captionBaseFontSize: CGFloat = 17
    @State private var captionOffsetSeconds: Double = 0
    @State private var isShowingExporter = false
    @State private var exportDocument: M3UExportDocument?
    @State private var isShowingClearConfirmation = false
    @State private var errorMessage: String?
    @State private var isLoading = false
    @State private var importGeneration = UUID()
    @State private var mediaGeneration = UUID()
    @State private var captionImportGeneration = UUID()

    private func visibleChannels(_ playlist: [NativeNumberedChannel]) -> [NativeNumberedChannel] {
        let entries: [NativeNumberedChannel]
        switch selection {
        case .channels:
            entries = playlist
        case .favorites:
            let available = playlist + recentChannelEntries(offset: playlist.count)
            entries = library.favorites.compactMap { favorite in
                available.first(where: { $0.channel.url == favorite })
            }
        case .recent:
            entries = recentChannelEntries(offset: 0)
        }
        let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return entries.filter { entry in
            term.isEmpty ||
            entry.channel.name.localizedCaseInsensitiveContains(term) ||
            entry.channel.group.localizedCaseInsensitiveContains(term) ||
            entry.number == term
        }
    }

    private func recentChannelEntries(offset: Int) -> [NativeNumberedChannel] {
        library.recent.enumerated().map { index, channel in
            NativeNumberedChannel(id: offset + index, channel: channel, number: channel.declaredChannelNumber)
        }
    }

    private func playLibraryChannel(_ channel: TVChannel) {
        errorMessage = nil
        captionFileName = nil
        if selection == .recent { library.play(channel) }
        else { library.playLibraryChannel(channel) }
    }

    private func moveLiveChannel(forward: Bool, generation: Int) {
        guard library.playbackGeneration == generation else { return }
        errorMessage = nil
        captionFileName = nil
        library.moveLiveChannel(forward: forward, generation: generation, acrossGroups: liveAcrossGroups)
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    header
                    playerSection.id("player")
                    quickPlaySection.id("quick-play")
                    localMediaSection(scroll: proxy).id("local-media")
                    NativeOfflineSection(downloads: offline, library: library).id("offline")
                    importSection.id("import")
                    HomeServerSection(serverURL:$serverURL,library:library,onSessionChange:{ homeSession=$0;remote.configure($0,server:$1);library.configureRelay(server:$1,session:$0) },remoteState:remote.state).id("home-server")
                    EpgSection(serverURL:serverURL,session:homeSession,channels:library.channels,playbackGeneration:library.playbackGeneration,
                               suggestion:library.playlistGuideSuggestion, timeZoneSuggestion:library.playlistTimeZoneSuggestion) { library.play($0) }
                        .id(serverURL+"|"+(homeSession?.token ?? ""))
                    ConfigPreviewSection().id("config")
                    CloudSection(serverURL: serverURL) { library.play($0) }.id("cloud")
                    NativeWebDAVSection(onPlay: { library.play($0) }, onDisconnect: { library.revokeWebDAV(root: $0) },
                                        playingMedia: library.current?.group == "WebDAV" ? library.current?.url : nil,
                                        canLoadCaption: library.player.currentItem != nil,
                                        captionName: captionFileName, captions: remoteCaptions,
                                        onCaption: loadWebDAVCaption).id("webdav")
                    NativeDLNASection(library: library, navigationRequest: navigationRequest,
                                      navigationDestination: scrollDestination).id("dlna")
                    SubscriptionSection(serverURL: serverURL, session:homeSession, onPlay: { playback, title, danmakuQuery, speedTitle, handoffOwner, restart in
                        let previousGeneration = library.playbackGeneration
                        if let handoffOwner, handoffOwner != previousGeneration { return nil }
                        let playbackHandoff: MediaLibraryStore.PlaybackHandoff?
                        if restart {
                            guard handoffOwner != nil else { return nil }
                            playbackHandoff = .restart
                        } else {
                            playbackHandoff = handoffOwner != nil && library.player.currentItem != nil
                                ? library.capturePlaybackHandoff() : nil
                        }
                        library.play(TVChannel(name: title.isEmpty ? "订阅剧集" : title, url: playback.url, group: playback.lineName, logo: nil, tvgId: nil, headers:playback.headers, timeshift:playback.timeshift), providerSkipSegments: playback.skipSegments?.values ?? [], speedTitle: speedTitle, playbackHandoff: playbackHandoff)
                        guard library.playbackGeneration != previousGeneration else { return nil }
                        remoteResourceKey = playback.url
                        remoteDanmaku = playback.danmaku
                        episodeDanmakuQuery = playback.timeshift == nil ? danmakuQuery : nil
                        remoteSubtitles = playback.subtitles
                        remoteResourceGeneration = library.playbackGeneration
                        return library.playbackGeneration
                    }, activePlaybackGeneration: { library.playbackGeneration },
                       activePlayerItem: { library.player.currentItem },
                       onImport: { channels, suggestion, zone in library.importChannels(channels, epgSuggestion: suggestion, epgTimeZoneSuggestion: zone) }).id("subscription")
                    MediaCatalogSection { channel in
                        errorMessage = nil
                        captionFileName = nil
                        library.play(channel)
                    }
                    danmakuSection.id("danmaku")
                    librarySection.id("library")

                    Text("本地媒体库保存在这台设备；登录家庭服务器后可主动同步。不内置媒体源。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: 850)
                .frame(maxWidth: .infinity)
                .padding()
            }
            .task(id: navigationRequest) {
                guard let destination = scrollDestination else { return }
                // Defer scrolling until the toolbar Menu has dismissed its presentation.
                try? await Task.sleep(for: .milliseconds(200))
                guard !Task.isCancelled else { return }
                proxy.scrollTo(destination, anchor: .top)
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("TV-Next")
            .toolbar {
                // A dedicated library shortcut keeps all Menu actions reachable on
                // compact iPhones: the 14th Menu item was not exposed by XCUI.
                ToolbarItem(placement: .topBarTrailing) {
                    Button { navigate(to: "library") } label: {
                        Label("媒体库", systemImage: "square.stack")
                    }
                    .accessibilityIdentifier("library-navigation")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("播放器") { navigate(to: "player") }
                        Button("快速播放") { navigate(to: "quick-play") }
                        Button("本机文件与字幕") { navigate(to: "local-media") }
                        Button("离线媒体") { navigate(to: "offline") }
                        Button("导入播放列表") { navigate(to: "import") }
                        Button("JSON 配置") { navigate(to: "config") }
                        Button("TVBox 订阅") { navigate(to: "subscription") }
                        Button("网盘文件") { navigate(to: "cloud") }
                        Button("WebDAV 文件") { navigate(to: "webdav") }
                        Button("DLNA 投屏") { navigate(to: "dlna") }
                        Button("直播节目表") { navigate(to: serverURL+"|"+(homeSession?.token ?? "")) }
                        Button("家庭服务器") { navigate(to: "home-server") }
                        Button("弹幕设置") { navigate(to: "danmaku") }
                    } label: { Label("功能导航", systemImage: "line.3.horizontal") }
                    .accessibilityIdentifier("section-navigation")
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("收起键盘") { dismissKeyboard() }
                }
            }
            .fullScreenCover(isPresented: $showingFullscreen) {
                ZStack(alignment: .topTrailing) {
                    Color.black.ignoresSafeArea()
                    playbackSurface
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    Button { showingFullscreen = false } label: {
                        Label("退出全屏", systemImage: "xmark.circle.fill")
                            .padding().background(.ultraThinMaterial, in: Capsule())
                    }
                    .padding()
                    .accessibilityIdentifier("exit-fullscreen")
                }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .inactive { library.savePosition() }
                if phase == .background {
                    offline.cancel()
                    remoteCaptions.cancel()
                    remoteDanmakuLoader.cancel()
                    cancelMediaImport()
                    clearMediaFolder()
                    cancelCaptionImport()
                    library.setApplicationBackground(true)
                    remote.configure(nil, server: serverURL)
                } else if phase == .active {
                    library.setApplicationBackground(false)
                    remote.configure(homeSession, server: serverURL)
                }
            }
            .onAppear {
                remote.receive = { packet in
                    switch packet.type {
                    case "LOAD":
                        guard let url=packet.url,MediaAddress.valid(url) else { throw NativeRequestError.message("媒体地址无效") }
                        library.play(TVChannel(name:"远程媒体",url:url,group:"Remote",logo:nil,tvgId:nil))
                    case "PLAY":
                        guard library.player.currentItem != nil else { throw NativeRequestError.message("尚未选择媒体") }
                        library.player.playImmediately(atRate:library.playbackSpeed)
                    case "PAUSE": library.player.pause()
                    case "SEEK":
                        guard let position=packet.position,position.isFinite,position>=0,let duration=library.player.currentItem?.duration.seconds,duration.isFinite,position<=duration else { throw NativeRequestError.message("媒体无法跳转到该位置") }
                        library.player.seek(to:CMTime(seconds:position,preferredTimescale:600))
                    default: throw NativeRequestError.message("未知遥控操作")
                    }
                }
            }
            // Present from the stable root, not from a scrolled library section.
            .sheet(item: $mediaPickerRequest) { request in
                NativeMediaDocumentPicker(
                    choosesFolder: request.folderPlayback != nil,
                    onPick: { result in
                        guard mediaPickerRequest?.id == request.id else { return }
                        mediaPickerRequest = nil
                        if let playback = request.folderPlayback {
                            if playback == library.playbackGeneration { beginFolderScan(result, playback: playback) }
                        } else {
                            beginMediaImport(result)
                        }
                    },
                    onCancel: {
                        if mediaPickerRequest?.id == request.id { mediaPickerRequest = nil }
                    }
                )
                .presentationDetents([.large])
            }
            .fileImporter(
                isPresented: $isShowingFilePicker,
                allowedContentTypes: [.plainText, UTType(filenameExtension: "m3u") ?? .plainText],
                allowsMultipleSelection: false
            ) { result in
                importFile(result)
            }
            .fileImporter(
                isPresented: $isShowingCaptionPicker,
                allowedContentTypes: [.item],
                allowsMultipleSelection: false
            ) { result in
                beginCaptionImport(result)
            }
            .fileExporter(
                isPresented: $isShowingExporter,
                document: exportDocument,
                contentType: .m3uPlaylist,
                defaultFilename: "tv-next-playlist"
            ) { result in
                if case .failure(let issue) = result {
                    errorMessage = issue.localizedDescription
                }
            }
            .alert("删除本地媒体库？", isPresented: $isShowingClearConfirmation) {
                Button("删除本地媒体库", role: .destructive) {
                    isShowingClearConfirmation = false
                    importGeneration = UUID()
                    cancelMediaImport()
                    clearMediaFolder()
                    cancelCaptionImport()
                    isLoading = false
                    library.clear()
                    playlistText = ""
                    search = ""
                }
                Button("取消", role: .cancel) { }
            } message: {
                Text("确定删除本机保存的播放列表、收藏和观看进度吗？")
            }
            .fileImporter(isPresented: $choosingDanmaku, allowedContentTypes: [.xml, .json], allowsMultipleSelection: false) { result in
                do {
                    guard let file = try result.get().first else { return }
                    remoteDanmakuLoader.cancel()
                    let access = file.startAccessingSecurityScopedResource()
                    defer { if access { file.stopAccessingSecurityScopedResource() } }
                    let handle = try FileHandle(forReadingFrom: file)
                    defer { try? handle.close() }
                    let data = try handle.read(upToCount: 2_097_153) ?? Data()
                    guard data.count <= 2_097_152, let text = String(data: data, encoding: .utf8) else { throw DanmakuError.invalid }
                    danmaku = try DanmakuParser.parse(text)
                } catch { errorMessage = error.localizedDescription }
            }
            .onChange(of: library.playbackGeneration) { _, generation in
                clearMediaFolder()
                if generation != localCaptionGeneration {
                    localCaptionChoices = []
                    localCaptionDirectory = nil
                    localCaptionGeneration = nil
                }
                cancelCaptionImport()
                remoteCaptions.cancel()
                remoteDanmakuLoader.cancel()
                captionFileName = nil
                captionOffsetSeconds = 0
                danmaku = []
                let search = episodeDanmakuQuery
                episodeDanmakuQuery = nil
                if generation != remoteResourceGeneration {
                    remoteDanmaku = []
                    remoteSubtitles = []
                    remoteResourceKey = nil
                    remoteResourceGeneration = nil
                } else {
                    autoLoadProviderDanmaku(generation: generation, search: search)
                }
            }
            .onChange(of: serverURL) { _, _ in
                remoteCaptions.cancel()
                remoteDanmakuLoader.cancel()
                remoteSubtitles = []
                remoteDanmaku = []
                episodeDanmakuQuery = nil
                remoteResourceKey = nil
                remoteResourceGeneration = nil
            }
            .onChange(of: providerDanmakuAuto) { _, enabled in
                if !enabled { remoteDanmakuLoader.stopAutomatic(.attached) }
            }
            .onChange(of: providerDanmakuSearch) { _, enabled in
                if !enabled { remoteDanmakuLoader.stopAutomatic(.search) }
            }
            .onChange(of: useApprovedDanmakuProvider) { _, _ in
                remoteDanmakuLoader.stopAutomatic(.search)
            }
            .onChange(of: attachedDanmakuPolicy) { _, _ in
                remoteDanmakuLoader.stopAutomatic(.combined)
            }
            .onDisappear {
                // Presenting fullscreen keeps the same selected item and overlay state.
                guard !showingFullscreen else { return }
                remote.configure(nil,server:serverURL)
                clearMediaFolder()
                cancelCaptionImport()
                library.suspendPlayback()
                remoteCaptions.cancel()
                remoteDanmakuLoader.cancel()
            }
            }
        }
    }

    private func navigate(to destination: String) {
        dismissKeyboard()
        scrollDestination = destination
        navigationRequest = UUID()
    }

    private func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private var danmakuSection: some View {
        GroupBox("弹幕 · \(danmaku.count) 条") {
            VStack(alignment: .leading) {
                Button("导入 XML / JSON 弹幕") {
                    remoteDanmakuLoader.cancel()
                    choosingDanmaku = true
                }.buttonStyle(.bordered)
                ForEach(remoteDanmaku) { resource in
                    Button("加载 " + resource.name) { loadProviderDanmaku(resource) }
                }
                HStack {
                    Toggle("显示弹幕", isOn: $danmakuOptions.enabled)
                        .fixedSize(horizontal: true, vertical: false)
                        .accessibilityIdentifier("danmaku-enabled-toggle")
                    Spacer(minLength: 8)
                    // A separate, explicit action remains usable when a large
                    // iPad accessibility row does not hit-test the switch thumb.
                    Button(danmakuOptions.enabled ? "关闭弹幕" : "开启弹幕") {
                        danmakuOptions.enabled.toggle()
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("danmaku-enabled-action")
                }
                // Stable, user-visible state feedback; XCUI switch.value differs by iOS locale.
                Text(danmakuOptions.enabled ? "弹幕已开启" : "弹幕已关闭")
                    .font(.caption2).foregroundStyle(.secondary)
                    .accessibilityIdentifier("danmaku-enabled-status")
                DisclosureGroup("弹幕类型") {
                    ForEach(NativeDanmakuMode.allCases) { mode in
                        Toggle(mode.label, isOn: Binding(
                            get: { danmakuOptions.shows(mode) },
                            set: { danmakuOptions.setVisible($0, for: mode) }
                        ))
                        .accessibilityIdentifier("danmaku-mode-\(mode.rawValue)")
                    }
                }
                Toggle("自动加载站点附带弹幕", isOn: $providerDanmakuAuto)
                    .accessibilityIdentifier("provider-danmaku-auto-toggle")
                Text("下次选集时，通过服务器加载该集附带的第一个弹幕源。")
                    .font(.caption2).foregroundStyle(.secondary)
                Toggle("无附带弹幕时自动搜索", isOn: $providerDanmakuSearch)
                    .accessibilityIdentifier("provider-danmaku-search-auto-toggle")
                Toggle("优先使用获准的订阅弹幕接口", isOn: $useApprovedDanmakuProvider)
                    .disabled(!providerDanmakuSearch)
                    .accessibilityIdentifier("use-approved-danmaku-provider")
                Text("开启后，下次自动搜索会把片名和集数发给管理员批准的订阅接口；没有获准接口时仍使用服务器默认接口。")
                    .font(.caption2).foregroundStyle(.secondary)
                Picker("已有站点弹幕时", selection: $attachedDanmakuPolicy) {
                    ForEach(NativeAttachedDanmakuPolicy.allCases) { policy in
                        Text(policy.label).tag(policy)
                    }
                }
                .disabled(!providerDanmakuSearch)
                .accessibilityIdentifier("provider-danmaku-with-attached")
                Text("自动搜索会把片名和集数发送到服务器配置的弹幕接口。默认只搜索没有附带弹幕的剧集。")
                    .font(.caption2).foregroundStyle(.secondary)
                if library.current != nil || library.localFileName != nil {
                    danmakuSearchPanel
                }
                if let message = remoteDanmakuLoader.automaticError {
                    Text(message).font(.caption).foregroundStyle(.secondary)
                }
                if !danmaku.isEmpty, library.current != nil || library.localFileName != nil,
                   library.current?.replay == nil, library.current?.timeshift == nil {
                    let generation = library.playbackGeneration
                    NativeDanmakuTranscriptView(comments: danmaku, options: danmakuOptions) { position in
                        library.seekFromPlaybackText(to: position, generation: generation)
                    }
                    .id(generation)
                }
                HStack { Text("透明度"); Slider(value: $danmakuOptions.opacity, in: 0.1...1) }
                HStack { Text("字号"); Slider(value: $danmakuOptions.fontSize, in: 12...40, step: 1) }
                HStack { Text("显示区域"); Slider(value: $danmakuOptions.area, in: 0.25...1, step: 0.25) }
                HStack { Text("滚动弹幕时长"); Slider(value: $danmakuOptions.duration, in: 3...15, step: 1) }
                HStack {
                    Text("固定弹幕时长：\(Int(danmakuOptions.effectiveFixedDuration)) 秒")
                    Slider(value: Binding(get: { danmakuOptions.effectiveFixedDuration },
                                          set: { danmakuOptions.fixedDuration = $0 }),
                           in: DanmakuOptions.fixedDurationRange, step: 1)
                        .accessibilityLabel("固定弹幕时长")
                }
                HStack {
                    Text("同屏弹幕上限：\(danmakuOptions.effectiveMaxOnScreen)")
                    Slider(value: Binding(get: { Double(danmakuOptions.effectiveMaxOnScreen) },
                                          set: { danmakuOptions.maxOnScreen = Int($0) }),
                           in: Double(DanmakuOptions.onScreenRange.lowerBound)...Double(DanmakuOptions.onScreenRange.upperBound), step: 1)
                        .accessibilityLabel("同屏弹幕上限")
                }
                ForEach(NativeDanmakuLaneGroup.allCases) { group in
                    Picker(group.label, selection: Binding(
                        get: { danmakuOptions.laneLimit(group) },
                        set: { danmakuOptions.setLaneLimit($0, for: group) }
                    )) {
                        Text("自动").tag(0)
                        ForEach(1...group.maximum, id: \.self) { limit in
                            Text("\(limit)").tag(limit)
                        }
                    }
                    .pickerStyle(.menu)
                    .accessibilityIdentifier("danmaku-lane-limit-\(group.rawValue)")
                }
                HStack { Text("偏移 \(Int(danmakuOptions.offset)) 秒"); Slider(value: $danmakuOptions.offset, in: -120...120, step: 1) }
                TextField("屏蔽词，逗号分隔", text: Binding(
                    get: { danmakuOptions.blocked },
                    set: { danmakuOptions.blocked = DanmakuOptionsStore.boundedBlocked($0) }
                )).textFieldStyle(.roundedBorder)
                Text("显示设置仅保存在本机，不保存弹幕内容或媒体地址。")
                    .font(.caption2).foregroundStyle(.secondary)
                Button("清空弹幕") {
                    remoteDanmakuLoader.cancel()
                    danmaku = []
                }
            }
        }
        .onChange(of: danmakuOptions) { _, options in
            DanmakuOptionsStore.save(options)
            if !options.enabled { remoteDanmakuLoader.stopAutomatic() }
        }
    }

    @MainActor
    private func autoLoadProviderDanmaku(generation: Int, search: NativeDanmakuSearchRequest?) {
        let address = serverURL
        guard let server = NativeDanmakuSearch.httpURL(address) else { return }
        let preferApproved = useApprovedDanmakuProvider
        let routed = search?.preferringApprovedProvider(preferApproved)
        if remoteDanmaku.isEmpty {
            remoteDanmakuLoader.searchIfMissing(routed, attached: remoteDanmaku, enabled: providerDanmakuSearch,
                                              visible: danmakuOptions.enabled, api: TVNextAPI(server: server),
                                              isCurrent: {
                library.playbackGeneration == generation && remoteResourceGeneration == generation
                    && serverURL == address && providerDanmakuSearch && danmakuOptions.enabled
                    && useApprovedDanmakuProvider == preferApproved
            }) { danmaku = $0 }
            return
        }
        if providerDanmakuSearch, let routed, attachedDanmakuPolicy != .onlyAttached {
            let policy = attachedDanmakuPolicy
            let loadsAttached = providerDanmakuAuto
            remoteDanmakuLoader.searchWithAttached(routed, attached: remoteDanmaku, loadAttached: loadsAttached,
                                                   policy: policy, visible: danmakuOptions.enabled,
                                                   api: TVNextAPI(server: server), isCurrent: {
                library.playbackGeneration == generation && remoteResourceGeneration == generation
                    && serverURL == address && providerDanmakuSearch && danmakuOptions.enabled
                    && attachedDanmakuPolicy == policy && providerDanmakuAuto == loadsAttached
                    && useApprovedDanmakuProvider == preferApproved
            }) { danmaku = $0 }
            return
        }
        remoteDanmakuLoader.loadFirst(remoteDanmaku, enabled: providerDanmakuAuto, visible: danmakuOptions.enabled,
                                     api: TVNextAPI(server: server), isCurrent: {
            library.playbackGeneration == generation && remoteResourceGeneration == generation
                && serverURL == address && providerDanmakuAuto && danmakuOptions.enabled
        }) { danmaku = $0 }
    }

    @MainActor
    private var danmakuSearchPanel: some View {
        let context = NativeDanmakuSearchContext(generation: library.playbackGeneration, server: serverURL)
        return NativeDanmakuSearchPanel(context: context, isCurrent: {
            library.playbackGeneration == context.generation && serverURL == context.server
                && library.player.currentItem != nil
        }, onSelect: { resource in
            loadRemoteDanmaku(resource, generation: context.generation, address: context.server)
        }).id(context)
    }

    @MainActor
    private func loadProviderDanmaku(_ source: NativePlaybackResource) {
        let generation = library.playbackGeneration
        guard generation == remoteResourceGeneration else { return }
        loadRemoteDanmaku(source, generation: generation, address: serverURL)
    }

    @MainActor
    private func loadRemoteDanmaku(_ source: NativePlaybackResource, generation: Int, address: String) {
        guard library.playbackGeneration == generation, serverURL == address,
              let server = URL(string: address) else { return }
        remoteDanmakuLoader.load(source, api: TVNextAPI(server: server), isCurrent: {
            library.playbackGeneration == generation && serverURL == address
        }, onFailure: {
            errorMessage = "弹幕加载失败，请重试或选择其他来源。"
        }) { danmaku = $0 }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("PERSONAL MEDIA").font(.caption2).tracking(3).foregroundStyle(.secondary)
            Text("你的媒体，随处播放。").font(.largeTitle).fontWeight(.bold)
            Text("iPhone / iPad · M3U · 收藏 · 点播断点续播")
                .font(.subheadline).foregroundStyle(.secondary)
        }
    }

    private var playbackSurface: some View {
        NativePlayerView(library: library, pictureFit: pictureFit) { showingFullscreen = false; navigate(to: "player") }
                    .background(Color.black)
                    .overlay { externalCaptionOverlay }
                    .overlay { DanmakuOverlay(player: library.player, comments: danmaku, options: danmakuOptions).padding(.bottom, 44) }
                    .clipShape(RoundedRectangle(cornerRadius: 12))

    }

    @ViewBuilder private var externalCaptionOverlay: some View {
        let active = library.captionLines
        let groups = Dictionary(grouping: active, by: ExternalCaptionPlacement.init)
        if !groups.isEmpty {
            let placements = orderedCaptionPlacements(active)
            ZStack {
                ForEach(placements, id: \.self) { placement in
                    if let lines = groups[placement] {
                        if let position = placement.position {
                            ExternalCaptionPositionLayout(point: position, anchor: placement.anchor,
                                                          fit: pictureFit.captionFit,
                                                          presentationSize: library.videoPresentationSize) {
                                captionStack(lines, anchor: placement.anchor)
                            }
                        } else {
                            defaultCaptionStack(lines, anchor: placement.anchor)
                        }
                    }
                }
            }
            .allowsHitTesting(false)
        }
    }

    private func orderedCaptionPlacements(_ lines: [CaptionDisplayLine]) -> [ExternalCaptionPlacement] {
        var seen = Set<ExternalCaptionPlacement>()
        return lines.map(ExternalCaptionPlacement.init).filter { seen.insert($0).inserted }
    }

    private func defaultCaptionStack(_ lines: [CaptionDisplayLine], anchor: CaptionAlignment) -> some View {
        let horizontal: HorizontalAlignment = [.leading, .center, .trailing][anchor.column]
        let vertical: VerticalAlignment = [.bottom, .center, .top][anchor.row]
        return captionStack(lines, anchor: anchor)
            .padding(.horizontal, 12)
            .padding(.top, anchor.row == 2 ? 12 : 0)
            .padding(.bottom, anchor.row == 0 ? 32 : 0)
            .frame(maxWidth: .infinity, maxHeight: .infinity,
                   alignment: Alignment(horizontal: horizontal, vertical: vertical))
    }

    private func captionStack(_ lines: [CaptionDisplayLine], anchor: CaptionAlignment) -> some View {
        let horizontal: HorizontalAlignment = [.leading, .center, .trailing][anchor.column]
        let textAlignment: TextAlignment = [.leading, .center, .trailing][anchor.column]
        return VStack(alignment: horizontal, spacing: 0) {
            ForEach(lines.indices, id: \.self) { index in
                lines[index].runs.reduce(Text(verbatim: "")) { text, run in
                    let styled = Text(verbatim: run.text)
                        .bold(run.style.bold)
                        .italic(run.style.italic)
                        .underline(run.style.underline)
                    guard let fg = run.style.foreground else { return text + styled }
                    return text + styled.foregroundColor(Color(.sRGB, red: Double(fg.red) / 255,
                        green: Double(fg.green) / 255, blue: Double(fg.blue) / 255,
                        opacity: Double(fg.opacity) / 255))
                }
            }
        }
        .font(captionSizePercent == NativeCaptionAppearance.defaultPercent ? .headline :
            .system(size: captionBaseFontSize * CGFloat(NativeCaptionAppearance.fontScale(captionSizePercent)), weight: .semibold))
        .multilineTextAlignment(textAlignment)
        .foregroundStyle(.white)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: lines.map(\.text).joined(separator: "\n")))
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 6))
    }

    private var playerSection: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                playbackSurface
                    .frame(minHeight: 215)
                    .aspectRatio(16.0 / 9.0, contentMode: .fit)
                Button("全屏播放", systemImage: "arrow.up.left.and.arrow.down.right") {
                    dismissKeyboard()
                    showingFullscreen = true
                }
                .disabled(library.player.currentItem == nil)
                .accessibilityIdentifier("enter-fullscreen")
                Button("画面比例：" + pictureFit.title, systemImage: "aspectratio") {
                    pictureFit = pictureFit.next
                }
                .buttonStyle(.bordered)
                .accessibilityHint("依次切换适应、拉伸、裁切")
                .accessibilityIdentifier("native-picture-fit")
                HStack(spacing: 8) {
                    Text("AirPlay 输出").font(.subheadline)
                    NativeAirPlayRoutePicker()
                        .frame(width: 44, height: 44)
                }
                Text(AVPictureInPictureController.isPictureInPictureSupported()
                     ? "画中画：播放后使用系统播放器的画中画按钮。"
                     : "此设备不支持系统画中画。")
                    .font(.caption).foregroundStyle(.secondary)
                    .accessibilityIdentifier("picture-in-picture-status")
                HStack {
                    Text("后台继续播放音频").frame(maxWidth:.infinity,alignment:.leading)
                    Toggle("后台继续播放音频",isOn:Binding(get:{library.backgroundPlaybackEnabled},set:{library.setBackgroundPlaybackEnabled($0)}))
                        .labelsHidden().fixedSize().frame(minHeight:44)
                        .accessibilityIdentifier("background-playback-toggle")
                }
                Text("开启后，已开始播放的媒体可在锁屏或切换应用时继续输出音频；系统中断和耳机断开仍会暂停。")
                    .font(.caption).foregroundStyle(.secondary)

                HStack {
                    Text(library.localFileName ?? library.current?.name ?? "尚未选择媒体")
                        .font(.headline)
                        .accessibilityIdentifier("current-media")
                    .accessibilityLabel("正在播放：" + (library.localFileName ?? library.current?.name ?? "尚未选择媒体"))
                    Spacer()
                    if let channel = library.current {
                        Button {
                            library.toggleFavorite(channel)
                        } label: {
                            Label(
                                library.isFavorite(channel) ? "取消收藏" : "收藏",
                                systemImage: library.isFavorite(channel) ? "star.fill" : "star"
                            )
                        }
                        .buttonStyle(.bordered)
                    }
                }
                if let neighbors = library.liveChannelNeighbors(acrossGroups: liveAcrossGroups) {
                    let generation = library.playbackGeneration
                    HStack {
                        Button("上一频道") { moveLiveChannel(forward: false, generation: generation) }
                            .disabled(neighbors.previous == nil)
                            .accessibilityIdentifier("previous-live-channel")
                        Button("下一频道") { moveLiveChannel(forward: true, generation: generation) }
                            .disabled(neighbors.next == nil)
                            .accessibilityIdentifier("next-live-channel")
                    }
                    .buttonStyle(.bordered)
                }
                if library.canStepLiveChannel {
                    HStack {
                        Text("跨分组切台")
                            .accessibilityHidden(true)
                        Spacer(minLength: 12)
                        Toggle("跨分组切台", isOn: $liveAcrossGroups)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .fixedSize()
                            .accessibilityIdentifier("live-across-groups")
                    }
                }
                if let lines = library.liveLineSelection {
                    let generation = library.playbackGeneration
                    HStack {
                        Text("直播线路 \(lines.index + 1)/\(lines.channels.count)")
                            .accessibilityIdentifier("live-line-position")
                        Button("下一线路") {
                            guard library.playbackGeneration == generation else { return }
                            errorMessage = nil
                            captionFileName = nil
                            library.nextLiveLine(generation: generation)
                        }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("next-live-line")
                    }
                }
                if let issue = library.playbackError {
                    Text(issue).font(.caption).foregroundStyle(.red)
                        .accessibilityIdentifier("playback-error")
                    Button("重试播放") { library.retryPlayback() }
                        .accessibilityIdentifier("retry-playback")
                }
                if let channel = library.current {
                    NativeLiveReplayControls(channel:channel,serverURL:serverURL,session:homeSession,onPlay:{ library.play($0) },playbackGeneration:library.playbackGeneration)
                }
                HStack(spacing: 12) {
                    Picker("播放速度", selection: Binding(get:{library.playbackSpeed},set:{library.setPlaybackSpeed($0)})) {
                        Text("0.75×").tag(Float(0.75))
                        Text("1×").tag(Float(1))
                        Text("1.25×").tag(Float(1.25))
                        Text("1.5×").tag(Float(1.5))
                        Text("2×").tag(Float(2))
                    }
                    .pickerStyle(.menu)
                    .accessibilityIdentifier("playback-speed")
                    NativeHoldPlaybackSpeed(library: library)
                }
                NativeSeekControls(library: library)
                NativeProviderSkipControls(library: library)
                NativeIntroOutroControls(library: library)
                NativePlaybackDiagnosticsView(library: library)
                ForEach(remoteSubtitles) { source in
                    Button("加载订阅字幕：" + source.name) { loadRemoteCaption(source) }
                        .disabled(library.current?.url != remoteResourceKey)
                        .accessibilityIdentifier("subscription-subtitle-" + source.name)
                }
                if remoteCaptions.busy { ProgressView("加载外部字幕…") }
                if let error = remoteCaptions.error { Text(error).font(.caption).foregroundStyle(.red) }
                if !library.audioTracks.isEmpty {
                    Menu {
                        ForEach(library.audioTracks) { track in
                            Button {
                                _ = library.selectAudioTrack(track.id)
                            } label: {
                                if library.selectedAudioTrack == track.id {
                                    Label(track.title, systemImage: "checkmark")
                                } else {
                                    Text(track.title)
                                }
                            }
                        }
                        if library.hasSavedAudioPreferenceForCurrentMedia {
                            Divider()
                            Button("忘记本片音轨记忆（下次播放）") {
                                _ = library.forgetCurrentAudioPreference()
                            }
                            .accessibilityIdentifier("forget-audio-track-preference")
                        }
                    } label: {
                        Label("音轨：" + (library.audioTracks.first(where: {
                            $0.id == library.selectedAudioTrack
                        })?.title ?? "系统默认"), systemImage: "waveform")
                    }
                    .accessibilityIdentifier("audio-track-menu")
                }
                if !library.subtitleTracks.isEmpty {
                    Menu {
                        if library.canDisableEmbeddedSubtitles {
                            Button {
                                _ = library.selectSubtitleTrack(nil)
                            } label: {
                                if library.selectedSubtitleTrack == nil {
                                    Label("关闭内嵌字幕", systemImage: "checkmark")
                                } else {
                                    Text("关闭内嵌字幕")
                                }
                            }
                        }
                        ForEach(library.subtitleTracks) { track in
                            Button {
                                _ = library.selectSubtitleTrack(track.id)
                            } label: {
                                if library.selectedSubtitleTrack == track.id {
                                    Label(track.title, systemImage: "checkmark")
                                } else {
                                    Text(track.title)
                                }
                            }
                        }
                        if library.hasSavedSubtitlePreferenceForCurrentMedia {
                            Divider()
                            Button("忘记本片字幕记忆（下次播放）") {
                                _ = library.forgetCurrentSubtitlePreference()
                            }
                            .accessibilityIdentifier("forget-subtitle-track-preference")
                        }
                    } label: {
                        Label("内嵌字幕：" + (library.subtitleTracks.first(where: {
                            $0.id == library.selectedSubtitleTrack
                        })?.title ?? "系统默认或关闭"), systemImage: "captions.bubble")
                    }
                    .accessibilityIdentifier("embedded-subtitle-menu")
                }

                if let channel = library.current,
                   let seconds = library.positions[channel.url] {
                    Text("已记住播放进度：" + String(Int(seconds / 60)) + " 分钟")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var quickPlaySection: some View {
        GroupBox("快速播放") {
            VStack(alignment: .leading, spacing: 10) {
                TextField("https://example.org/movie.m3u8", text: $manualURL)
                    .accessibilityLabel("媒体地址")
                    .accessibilityIdentifier("manual-url")
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .textFieldStyle(.roundedBorder)
                Button("清空地址") { manualURL = ""; quickPlayError = nil }
                    .disabled(manualURL.isEmpty)
                    .accessibilityIdentifier("clear-manual-url")
                Button("播放") {
                    dismissKeyboard()
                    let url = manualURL.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard MediaAddress.valid(url) else {
                        quickPlayError = "请输入有效的 HTTP(S) 媒体地址。"
                        return
                    }
                    quickPlayError = nil
                    errorMessage = nil
                    captionFileName = nil
                    library.play(TVChannel(name: "自定义播放地址", url: url,
                                           group: "Manual", logo: nil, tvgId: nil))
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("play-url")
                if let quickPlayError {
                    Text(quickPlayError).foregroundStyle(.red)
                        .accessibilityIdentifier("quick-play-error")
                }
            }
            .padding(.top, 8)
        }
    }

    private func localMediaSection(scroll: ScrollViewProxy) -> some View {
        GroupBox("本机文件与字幕") {
            VStack(alignment: .leading, spacing: 12) {
                Text("本机视频仅保存在临时缓存，不上传、不加入历史。支持 MP4/MOV/M4V 及常见音频，最大 2 GiB；编解码能力取决于设备。")
                    .font(.footnote).foregroundStyle(.secondary)
                Button {
                    clearMediaFolder()
                    mediaPickerRequest = MediaPickerRequest()
                } label: {
                    Label(isLoadingMedia ? "正在导入…" : "打开本地视频 / 音频", systemImage: "film")
                }
                .buttonStyle(.bordered)
                .disabled(isLoadingMedia)
                Button {
                    clearMediaFolder()
                    mediaPickerRequest = MediaPickerRequest()
                } label: {
                    Label(isLoadingMedia ? "正在导入…" : "从文件 App / SMB 共享选择媒体", systemImage: "externaldrive")
                }
                .buttonStyle(.bordered)
                .disabled(isLoadingMedia)
                .accessibilityIdentifier("smb-files-import")
                Button {
                    clearMediaFolder()
                    mediaPickerRequest = MediaPickerRequest(folderPlayback: library.playbackGeneration)
                } label: {
                    Label("从文件夹选媒体并查找字幕", systemImage: "folder")
                }
                .buttonStyle(.bordered)
                .disabled(isLoadingMedia)
                .accessibilityIdentifier("local-folder-picker")
                if folderScanTask != nil {
                    ProgressView("正在读取文件夹…")
                    Button("取消读取文件夹") { clearMediaFolder() }
                }
                if let folder = mediaFolder {
                    Menu("选择文件夹中的媒体") {
                        ForEach(folder.media, id: \.self) { file in
                            Button(file.lastPathComponent) {
                                guard mediaFolderPlayback == library.playbackGeneration,
                                      let files = try? folder.selection(for: file) else { return }
                                clearMediaFolder()
                                beginMediaImport(.success([files.media] + files.captions), directory: folder.directory)
                            }
                        }
                    }
                    .accessibilityIdentifier("local-folder-media")
                    Button("关闭文件夹") { clearMediaFolder() }
                }
                if isLoadingMedia {
                    VStack(alignment: .leading, spacing: 6) {
                        if let total = stagedMediaTotal, total > 0 {
                            ProgressView(value: Double(min(stagedMediaBytes, total)), total: Double(total))
                        } else {
                            ProgressView()
                        }
                        Text("已复制 " + ByteCountFormatter.string(fromByteCount: stagedMediaBytes, countStyle: .file))
                            .font(.caption)
                            .accessibilityIdentifier("smb-import-progress")
                        Button("取消媒体导入") { cancelMediaImport() }
                            .buttonStyle(.bordered)
                            .accessibilityIdentifier("cancel-smb-import")
                    }
                }
                Text("可同时选择一个媒体和多份字幕，再按文件名选用字幕。使用 SMB 时，先在「文件」App 中连接共享。")
                    .font(.caption).foregroundStyle(.secondary)
                if localCaptionGeneration == library.playbackGeneration, !localCaptionChoices.isEmpty {
                    Menu("选择随片字幕") {
                        ForEach(localCaptionChoices, id: \.self) { file in
                            Button(file.lastPathComponent) {
                                guard localCaptionGeneration == library.playbackGeneration,
                                      localCaptionChoices.contains(file) else { return }
                                beginCaptionImport(.success([file]), directory: localCaptionDirectory)
                            }
                        }
                    }
                    .accessibilityIdentifier("local-sidecar-captions")
                }
                HStack {
                    Button {
                        isShowingCaptionPicker = true
                    } label: {
                        Label("导入 SRT / VTT / ASS / SSA / TTML 字幕", systemImage: "captions.bubble")
                    }
                    .buttonStyle(.bordered)
                    .disabled(isLoadingCaption)
                    .accessibilityIdentifier("caption-files-import")
                    if captionFileName != nil {
                        Button("移除字幕") {
                            cancelCaptionImport()
                            remoteCaptions.cancel()
                            library.clearCaptions()
                            captionFileName = nil
                            captionOffsetSeconds = 0
                        }.buttonStyle(.bordered)
                    }
                }
                Text("字幕编码：" + (captionImportEncoding == .gb18030 ? "GB18030（手动）" : "Unicode（默认）"))
                    .font(.caption).foregroundStyle(.secondary)
                    .accessibilityIdentifier("caption-encoding-mode")
                Button(captionImportEncoding == .unicode ? "改用 GB18030（手动）" : "恢复 Unicode（默认）") {
                    captionImportEncoding = captionImportEncoding == .unicode ? .gb18030 : .unicode
                }
                .buttonStyle(.bordered)
                .disabled(isLoadingCaption)
                .accessibilityIdentifier("caption-import-encoding")
                Text("仅在确定字幕使用 GBK/GB18030 时手动选择；不会自动猜测或保存编码。")
                    .font(.caption).foregroundStyle(.secondary)
                if isLoadingCaption {
                    ProgressView("正在从文件 App 读取字幕…")
                        .accessibilityIdentifier("caption-import-progress")
                    Button("取消字幕导入") { cancelCaptionImport() }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("cancel-caption-import")
                }
                Text("文件 App 的 SMB 字幕会在后台协调读取；最大 1 MiB，不保存共享凭据。")
                    .font(.caption).foregroundStyle(.secondary)
                externalCaptionSizeControls
                if let captionFileName {
                    Text("字幕：" + captionFileName)
                        .font(.caption).foregroundStyle(.secondary)
                    Slider(value: $captionOffsetSeconds, in: -10...10, step: 0.5) {
                        Text("字幕偏移")
                    }
                    .onChange(of: captionOffsetSeconds) { _, offset in
                        library.setCaptionOffset(offset)
                    }
                    Text("字幕偏移：" + String(format: "%.1f", captionOffsetSeconds) + " 秒（正值延后）")
                        .font(.caption).foregroundStyle(.secondary)
                    if !library.captionTranscript.isEmpty {
                        let transcriptID = library.captionTranscriptID
                        let generation = library.playbackGeneration
                        NativeCaptionTranscriptView(cues: library.captionTranscript, offset: library.captionOffset,
                            transcriptID: transcriptID,
                            seek: { index in
                                library.seekToCaption(at: index, transcriptID: transcriptID, generation: generation)
                            }, locate: {
                                library.currentCaptionIndex(transcriptID: transcriptID, generation: generation)
                            }, scrollToCue: { index in
                                scroll.scrollTo(NativeCaptionRowID(transcript: transcriptID, index: index), anchor: .center)
                            })
                        .id(transcriptID)
                    }
                }
            }
            .padding(.top, 8)
        }
    }

    private var externalCaptionSizeControls: some View {
        let percent = NativeCaptionAppearance.boundedPercent(captionSizePercent)
        let range = NativeCaptionAppearance.range
        return VStack(alignment: .leading, spacing: 6) {
            Text("外挂字幕大小：\(percent)%")
                .accessibilityIdentifier("external-caption-size-value")
            Slider(value: Binding(get: { Double(NativeCaptionAppearance.boundedPercent(captionSizePercent)) },
                                  set: { captionSizePercent = NativeCaptionAppearance.boundedPercent(Int($0)) }),
                   in: Double(range.lowerBound)...Double(range.upperBound),
                   step: Double(NativeCaptionAppearance.step)) {
                Text("外挂字幕大小")
            }
            .accessibilityValue(Text("\(percent)%"))
            .accessibilityIdentifier("external-caption-size")
            Button("恢复字幕默认大小") {
                captionSizePercent = NativeCaptionAppearance.defaultPercent
            }
            .buttonStyle(.bordered)
            .disabled(captionSizePercent == NativeCaptionAppearance.defaultPercent)
            .accessibilityIdentifier("reset-external-caption-size")
        }
    }

    @MainActor
    private func loadWebDAVCaption(_ entry: NativeWebDAVItem, connection: NativeWebDAVConnection,
                                   encoding: CaptionTextEncoding) {
        guard let item = library.player.currentItem else { return }
        cancelCaptionImport()
        let generation = library.playbackGeneration
        remoteCaptions.load(name: entry.name, isCurrent: {
            library.playbackGeneration == generation && library.player.currentItem === item
        }, read: {
            try await NativeWebDAVCaptionReader.load(entry, connection: connection, encoding: encoding)
        }) { cues, name in
            library.setCaptions(cues)
            captionFileName = name
            captionOffsetSeconds = 0
        }
    }

    @MainActor
    private func loadRemoteCaption(_ source: NativePlaybackResource) {
        guard let server = URL(string: serverURL), library.current?.url == remoteResourceKey else { return }
        // A newer subscription choice supersedes an in-flight Files/SMB read.
        cancelCaptionImport()
        let generation = library.playbackGeneration
        let mediaURL = library.current?.url
        remoteCaptions.load(source, api: TVNextAPI(server: server), isCurrent: {
            library.playbackGeneration == generation && library.current?.url == mediaURL
        }) { cues, name in
            library.setCaptions(cues)
            captionFileName = name
            captionOffsetSeconds = 0
        }
    }

    private var importSection: some View {
        GroupBox("导入 M3U / TXT 播放列表") {
            VStack(alignment: .leading, spacing: 12) {
                Text("默认在本机解析 M3U 和无需请求头的 TXT 直播源。导入会替换当前频道，但保留收藏和观看记录。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)

                Button {
                    isShowingFilePicker = true
                } label: {
                    Label("选择本地 M3U / TXT 文件", systemImage: "doc.text")
                }
                .buttonStyle(.bordered)

                TextEditor(text: $playlistText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.system(.footnote, design: .monospaced))
                    .frame(height: 120)
                    .accessibilityLabel("M3U 内容")
                    .accessibilityIdentifier("playlist-input")
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(.gray.opacity(0.3)).allowsHitTesting(false))

                Button("清空输入") {
                    importGeneration = UUID()
                    isLoading = false
                    playlistText = ""
                    errorMessage = nil
                }
                .disabled(playlistText.isEmpty)
                .accessibilityIdentifier("clear-playlist-input")
                Toggle("使用自建 API 解析 M3U", isOn: $useRemoteParser)
                    .font(.subheadline)

                if useRemoteParser {
                    TextField("API 地址", text: $serverURL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .textFieldStyle(.roundedBorder)
                    Text("真机使用可访问的 HTTPS 服务。")
                        .font(.caption).foregroundStyle(.secondary)
                }

                if !library.channels.isEmpty {
                    Button {
                        exportDocument = M3UExportDocument(channels: library.channels)
                        isShowingExporter = true
                    } label: {
                        Label("导出当前播放列表 (.m3u)", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(.bordered)
                }

                Button(isLoading ? "解析中…" : "导入频道") {
                    dismissKeyboard()
                    Task { await importPlaylist() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isLoading)
                .accessibilityIdentifier("import-playlist")
                if let errorMessage {
                    Text(errorMessage)
                        .foregroundStyle(.red)
                        .font(.footnote)
                        .accessibilityIdentifier("import-error")
                        .accessibilityAddTraits(.updatesFrequently)
                }
            }
            .padding(.top, 8)
        }
    }

    private var librarySection: some View {
        let playlist = NativeNumberedChannel.playlist(library.channels)
        let visible = visibleChannels(playlist)
        let target = selection == .channels ? NativeNumberedChannel.uniqueMatch(playlist, query: search) : nil
        return GroupBox {
            VStack(alignment: .leading, spacing: 14) {
                Picker("媒体库", selection: $selection) {
                    ForEach(LibraryView.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("library-collection")

                TextField("按名称、分组或频道号搜索", text: $search)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("library-search")
                Button("清空搜索") { search = "" }
                    .disabled(search.isEmpty)
                    .accessibilityIdentifier("clear-library-search")

                if let target {
                    Button("播放此频道号") { playLibraryChannel(target) }
                        .accessibilityIdentifier("play-library-channel-number")
                }

                if visible.isEmpty {
                    Text(!search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "没有匹配的频道，请调整搜索。" :
                            selection == .favorites ? "还没有收藏的频道。" :
                            selection == .recent ? "还没有播放记录。" : "请先导入播放列表。")
                        .font(.subheadline).foregroundStyle(.secondary)
                }

                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(visible) { entry in
                        let channel = entry.channel
                        HStack(spacing: 12) {
                            Button {
                                playLibraryChannel(channel)
                            } label: {
                                HStack {
                                    Image(systemName: "play.circle")
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(channel.name)
                                            .font(.subheadline)
                                            .fontWeight(.semibold)
                                        Text(entry.number.map { "频道 \($0) · " + channel.group } ?? channel.group)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("播放 " + channel.name)
                            .accessibilityIdentifier("channel-" + channel.name)
                            .accessibilityAddTraits(library.current?.url == channel.url ? .isSelected : [])

                            Button {
                                library.toggleFavorite(channel)
                            } label: {
                                Image(systemName: library.isFavorite(channel) ? "star.fill" : "star")
                                    .foregroundStyle(.yellow)
                            }
                            .frame(minWidth: 44, minHeight: 44)
                            .accessibilityIdentifier("favorite-" + channel.name)
                            .accessibilityLabel(library.isFavorite(channel) ?
                                "取消收藏 " + channel.name : "收藏 " + channel.name)
                            .buttonStyle(.plain)
                        }
                        Divider()
                    }
                }

                if !library.channels.isEmpty || !library.recent.isEmpty {
                    Button("清空本地媒体库", role: .destructive) {
                        isShowingClearConfirmation = true
                    }
                    .font(.footnote)
                    .accessibilityIdentifier("clear-library")
                }
            }
            .padding(.top, 8)
        }
    }

    @MainActor
    private func importPlaylist() async {
        let generation = UUID()
        importGeneration = generation
        isLoading = true
        defer { if importGeneration == generation { isLoading = false } }
        do {
            let parsed: TVPlaylistResponse
            if useRemoteParser {
                guard let server = URL(string: serverURL) else {
                    throw APIError.invalidServer
                }
                parsed = try await TVNextAPI(server: server).parsePlaylist(playlistText)
            } else {
                parsed = try M3UParser.parseImport(playlistText)
            }
            guard importGeneration == generation else { return }
            guard library.importChannels(parsed.channels, epgSuggestion: parsed.epgSuggestion) else {
                errorMessage = "未找到可播放的 HTTP(S) 频道，已保留原有媒体库。"
                return
            }
            selection = .channels
            search = ""
            errorMessage = nil
        } catch {
            if importGeneration == generation { errorMessage = error.localizedDescription }
        }
    }

    @MainActor
    private func clearMediaFolder() {
        if mediaPickerRequest?.folderPlayback != nil { mediaPickerRequest = nil }
        folderGeneration = UUID()
        folderScanTask?.cancel()
        folderScanTask = nil
        mediaFolder = nil
        mediaFolderPlayback = nil
    }

    @MainActor
    private func beginFolderScan(_ result: Result<[URL], Error>, playback: Int) {
        clearMediaFolder()
        let generation = folderGeneration
        folderScanTask = Task {
            defer { if folderGeneration == generation { folderScanTask = nil } }
            do {
                guard let folder = try result.get().first else { return }
                let scanned = try await LocalMediaFolder.load(folder)
                guard !Task.isCancelled, folderGeneration == generation,
                      library.playbackGeneration == playback else { return }
                mediaFolder = scanned
                mediaFolderPlayback = playback
                errorMessage = nil
            } catch {
                guard !Task.isCancelled, folderGeneration == generation,
                      library.playbackGeneration == playback,
                      !LocalCaptionReader.isUserCancellation(error) else { return }
                errorMessage = error.localizedDescription
            }
        }
    }

    @MainActor
    private func cancelMediaImport() {
        // Invalidate queued progress/completion before cancelling the detached
        // coordinator/copy worker. It may finish after the UI has moved on.
        mediaGeneration = UUID()
        mediaImportTask?.cancel()
        mediaImportTask = nil
        isLoadingMedia = false
        stagedMediaBytes = 0
        stagedMediaTotal = nil
    }

    @MainActor
    private func beginMediaImport(_ result: Result<[URL], Error>, directory: URL? = nil) {
        cancelMediaImport()
        let generation = UUID()
        mediaGeneration = generation
        isLoadingMedia = true
        let playback = library.playbackGeneration
        mediaImportTask = Task { await importLocalMedia(result, directory: directory, generation: generation, playback: playback) }
    }

    @MainActor
    private func importLocalMedia(_ result: Result<[URL], Error>, directory: URL?, generation: UUID, playback: Int) async {
        defer {
            if mediaGeneration == generation {
                isLoadingMedia = false
                mediaImportTask = nil
            }
        }
        do {
            let urls = try result.get()
            guard !urls.isEmpty else { return }
            let selection = try LocalPlaybackFiles(urls)
            // Child URLs may depend on their parent grant. Open it only for this read.
            let scoped = directory?.startAccessingSecurityScopedResource() == true
            defer { if scoped { directory?.stopAccessingSecurityScopedResource() } }
            let localFile = try await LocalMediaStager.stage(selection.media) { copied, total in
                Task { @MainActor in
                    guard mediaGeneration == generation, isLoadingMedia else { return }
                    stagedMediaBytes = copied
                    stagedMediaTotal = total
                }
            }
            guard mediaGeneration == generation, library.playbackGeneration == playback, !Task.isCancelled else {
                LocalMediaStager.discard(localFile)
                return
            }
            library.playLocalFile(localFile, name: selection.media.lastPathComponent)
            localCaptionGeneration = library.playbackGeneration
            localCaptionChoices = selection.captions
            localCaptionDirectory = selection.captions.isEmpty ? nil : directory
            captionFileName = nil
            errorMessage = nil
        } catch is CancellationError {
            // User cancellation is not a playback error.
        } catch {
            if mediaGeneration == generation, library.playbackGeneration == playback { errorMessage = error.localizedDescription }
        }
    }

    @MainActor
    private func cancelCaptionImport() {
        // Invalidate completion before cancelling a potentially blocked
        // File Provider coordinator. Previous subtitles remain unchanged.
        captionImportGeneration = UUID()
        captionImportTask?.cancel()
        captionImportTask = nil
        isLoadingCaption = false
    }

    @MainActor
    private func beginCaptionImport(_ result: Result<[URL], Error>, directory: URL? = nil) {
        // Only a genuine user dismissal is silent. Provider errors must be
        // shown rather than mistaken for a cancelled picker.
        let source: URL
        switch result {
        case .success(let urls):
            guard let selected = urls.first else { return }
            source = selected
        case .failure(let error):
            if !LocalCaptionReader.isUserCancellation(error) {
                errorMessage = error.localizedDescription
            }
            return
        }
        cancelCaptionImport()
        // A confirmed Files choice supersedes pending network captions now,
        // even if the coordinated local read later fails or is cancelled.
        remoteCaptions.cancel()
        let generation = UUID()
        captionImportGeneration = generation
        isLoadingCaption = true
        let encoding = captionImportEncoding
        let playback = library.playbackGeneration
        captionImportTask = Task { await importCaption(source, directory: directory, encoding: encoding, generation: generation, playback: playback) }
    }

    @MainActor
    private func importCaption(_ source: URL, directory: URL?, encoding: CaptionTextEncoding, generation: UUID, playback: Int) async {
        defer {
            if captionImportGeneration == generation {
                isLoadingCaption = false
                captionImportTask = nil
            }
        }
        do {
            let scoped = directory?.startAccessingSecurityScopedResource() == true
            defer { if scoped { directory?.stopAccessingSecurityScopedResource() } }
            let cues = try await LocalCaptionReader.load(source, encoding: encoding)
            guard !Task.isCancelled, captionImportGeneration == generation, library.playbackGeneration == playback else { return }
            remoteCaptions.cancel()
            library.setCaptions(cues)
            captionOffsetSeconds = 0
            captionFileName = source.lastPathComponent
            errorMessage = nil
        } catch is CancellationError {
            // A cancelled or superseded read must not replace existing cues.
        } catch {
            if captionImportGeneration == generation, library.playbackGeneration == playback { errorMessage = error.localizedDescription }
        }
    }

    private func importFile(_ result: Result<[URL], Error>) {
        do {
            let urls = try result.get()
            guard let url = urls.first else { return }
            let canAccess = url.startAccessingSecurityScopedResource()
            defer { if canAccess { url.stopAccessingSecurityScopedResource() } }
            let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
            if let size = attrs[.size] as? NSNumber, size.intValue > 1_048_576 {
                throw PlaylistError.tooLarge
            }
            playlistText = try String(contentsOf: url, encoding: .utf8)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}


private struct NativeDanmakuTranscriptView: View {
    let comments: [DanmakuComment]
    let options: DanmakuOptions
    let seek: (Double) -> Bool
    @State private var open = false
    @State private var query = ""
    @State private var page = 0
    @State private var seekRejected = false

    var body: some View {
        DisclosureGroup("弹幕文本", isExpanded: $open) {
            if open {
                let rows = options.transcriptRows(comments, query: query)
                let pageSize = 50
                let lastPage = max(0, (rows.count - 1) / pageSize)
                let currentPage = min(page, lastPage)
                VStack(alignment: .leading, spacing: 6) {
                    TextField("搜索已加载弹幕", text: Binding(get: { query }, set: {
                        query = String($0.prefix(120))
                        page = 0
                        seekRejected = false
                    }))
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("danmaku-transcript-query")
                    Text(rows.isEmpty ? "没有匹配的弹幕。" : "匹配 \(rows.count) 条弹幕").font(.caption)
                    ForEach(Array(rows.indices.dropFirst(currentPage * pageSize).prefix(pageSize)), id: \.self) { index in
                        Button {
                            seekRejected = !seek(rows[index].position)
                        } label: {
                            HStack(alignment: .firstTextBaseline) {
                                Text(String(format: "%.1f 秒", rows[index].position)).monospacedDigit()
                                Text(rows[index].text).lineLimit(3)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }.buttonStyle(.bordered)
                    }
                    if seekRejected {
                        Text("当前播放无法跳转到该弹幕时间。").font(.caption).foregroundStyle(.secondary)
                    }
                    if lastPage > 0 {
                        HStack {
                            Button("上一页弹幕") { page = currentPage - 1; seekRejected = false }.disabled(currentPage == 0)
                            Button("下一页弹幕") { page = currentPage + 1; seekRejected = false }.disabled(currentPage == lastPage)
                        }.buttonStyle(.bordered)
                    }
                }
            }
        }
        .accessibilityIdentifier("danmaku-transcript")
    }
}

private struct NativeCaptionRowID: Hashable {
    let transcript: UUID
    let index: Int
}

private struct NativeCaptionTranscriptView: View {
    private struct LocateRequest: Equatable {
        let id = UUID()
        let index: Int
    }

    let cues: [CaptionCue]
    let offset: TimeInterval
    let transcriptID: UUID
    let seek: (Int) -> Bool
    let locate: () -> Int?
    let scrollToCue: (Int) -> Void
    @State private var locateRequest: LocateRequest?
    @State private var locateMissed = false
    @FocusState private var searchFocused: Bool
    @AccessibilityFocusState private var focusedCue: Int?
    @State private var expanded = false
    @State private var query = ""
    @State private var page = 0
    @State private var seekRejected = false
    @State private var follow = false
    @State private var active: Int?
    @Environment(\.scenePhase) private var scenePhase

    private var isFollowing: Bool { expanded && follow && scenePhase == .active }

    var body: some View {
        DisclosureGroup("外挂字幕文本", isExpanded: $expanded) {
            if expanded {
                let results = CaptionTranscript.matchingIndices(in: cues, query: query)
                let pageSize = CaptionTranscript.pageSize
                VStack(alignment: .leading, spacing: 6) {
                    TextField("搜索字幕", text: Binding(get: { query }, set: { text in
                        follow = false
                        query = String(text.prefix(120))
                        page = 0
                        seekRejected = false
                        locateMissed = false
                        locateRequest = nil
                    }))
                    .textFieldStyle(.roundedBorder)
                    .focused($searchFocused)
                    .accessibilityIdentifier("caption-transcript-query")
                    Button("定位当前字幕") {
                        follow = false
                        guard let index = locate() else {
                            locateMissed = true
                            return
                        }
                        locateMissed = false
                        seekRejected = false
                        searchFocused = false
                        query = ""
                        page = index / pageSize
                        locateRequest = LocateRequest(index: index)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("locate-current-caption")
                    Button(follow ? "停止跟随当前字幕" : "跟随当前字幕") {
                        follow.toggle()
                        if follow {
                            searchFocused = false
                            query = ""
                            locateMissed = false
                            seekRejected = false
                            updateFollowPosition()
                        }
                    }
                    .buttonStyle(.bordered)
                    .accessibilityValue(follow ? "开启" : "关闭")
                    .accessibilityIdentifier("follow-current-caption")
                    if locateMissed {
                        Text("当前播放时间没有外挂字幕。").font(.caption).foregroundStyle(.secondary)
                    }
                    if results.isEmpty {
                        Text("没有匹配的字幕").font(.caption)
                    }
                    let indices = Array(results.dropFirst(page * pageSize).prefix(pageSize))
                    if follow {
                        ScrollViewReader { proxy in
                            ScrollView {
                                VStack(alignment: .leading, spacing: 6) { cueRows(indices) }
                            }
                            .frame(height: 220)
                            .onChange(of: active, initial: true) { _, index in
                                guard let index else { return }
                                proxy.scrollTo(NativeCaptionRowID(transcript: transcriptID, index: index), anchor: .center)
                            }
                        }
                    } else {
                        cueRows(indices)
                    }
                    if seekRejected {
                        Text("当前播放无法跳转到该字幕时间。").font(.caption).foregroundStyle(.secondary)
                    }
                    if results.count > pageSize {
                        HStack {
                            Button("上一页") { follow = false; page -= 1 }.disabled(page == 0)
                            Button("下一页") { follow = false; page += 1 }.disabled((page + 1) * pageSize >= results.count)
                        }.buttonStyle(.bordered)
                    }
                }
            }
        }
        .accessibilityIdentifier("caption-transcript")
        .onChange(of: expanded) { _, open in
            if !open { follow = false; active = nil }
        }
        .task(id: isFollowing) { @MainActor in
            guard isFollowing else { return }
            while !Task.isCancelled {
                updateFollowPosition()
                do { try await Task.sleep(for: .milliseconds(300)) }
                catch { return }
            }
        }
        .onChange(of: locateRequest) { _, request in
            guard expanded, let request else { return }
            scrollToCue(request.index)
            focusedCue = request.index
        }
    }

    private func updateFollowPosition() {
        let index = locate()
        if active != index { active = index }
        if let index {
            let visiblePage = index / CaptionTranscript.pageSize
            if page != visiblePage { page = visiblePage }
        }
    }

    private func cueRows(_ indices: [Int]) -> some View {
        ForEach(indices, id: \.self) { index in
            Button {
                follow = false
                seekRejected = !seek(index)
            } label: {
                HStack(alignment: .firstTextBaseline) {
                    Text(String(format: "%.1f 秒", cues[index].start + offset)).monospacedDigit()
                    Text(cues[index].text).lineLimit(3)
                    if follow && active == index {
                        Text("当前字幕").font(.caption).foregroundStyle(.secondary)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.bordered)
            .id(NativeCaptionRowID(transcript: transcriptID, index: index))
            .accessibilityFocused($focusedCue, equals: index)
        }
    }

}

private struct NativeMediaDocumentPicker: UIViewControllerRepresentable {
    let choosesFolder: Bool
    let onPick: (Result<[URL], Error>) -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIViewController(context: Context) -> UIViewController {
        // Open in place so LocalMediaStager can coordinate a bounded local copy.
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: choosesFolder ? [.folder] : [.item], asCopy: false)
        picker.allowsMultipleSelection = !choosesFolder
        picker.delegate = context.coordinator

        let container = UIViewController()
        container.view.backgroundColor = .systemBackground

        let title = UILabel()
        title.text = choosesFolder ? "选择本地文件夹" : "选择本地媒体"
        title.font = .preferredFont(forTextStyle: .headline)
        title.adjustsFontForContentSizeCategory = true
        title.numberOfLines = 0
        title.isAccessibilityElement = true
        title.accessibilityTraits.insert(.header)

        let close = UIButton(type: .system)
        close.setTitle("关闭", for: .normal)
        close.titleLabel?.font = .preferredFont(forTextStyle: .body)
        close.titleLabel?.adjustsFontForContentSizeCategory = true
        close.accessibilityLabel = "关闭文件选择器"
        close.accessibilityIdentifier = choosesFolder ? "folder-picker-dismiss" : "smb-picker-dismiss"
        close.addAction(UIAction { [weak coordinator = context.coordinator] _ in
            coordinator?.parent.onCancel()
        }, for: .touchUpInside)
        close.setContentCompressionResistancePriority(.required, for: .horizontal)
        close.setContentHuggingPriority(.required, for: .horizontal)

        let header = UIStackView(arrangedSubviews: [title, close])
        header.alignment = .center
        header.spacing = 12
        header.isLayoutMarginsRelativeArrangement = true
        header.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 8, leading: 20, bottom: 4, trailing: 20)
        header.backgroundColor = .systemBackground

        // Constrain and clip the remote Files child in a separate UIKit view.
        // The header is its sibling, so Files cannot occupy its hit-test region.
        let surface = UIView()
        surface.clipsToBounds = true
        container.addChild(picker)
        for child in [surface, header] {
            child.translatesAutoresizingMaskIntoConstraints = false
            container.view.addSubview(child)
        }
        let pickerView = picker.view!
        pickerView.translatesAutoresizingMaskIntoConstraints = false
        surface.addSubview(pickerView)

        let safe = container.view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            close.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
            close.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            header.topAnchor.constraint(equalTo: safe.topAnchor),
            header.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            surface.topAnchor.constraint(equalTo: header.bottomAnchor),
            surface.leadingAnchor.constraint(equalTo: container.view.leadingAnchor),
            surface.trailingAnchor.constraint(equalTo: container.view.trailingAnchor),
            surface.bottomAnchor.constraint(equalTo: container.view.bottomAnchor),
            pickerView.topAnchor.constraint(equalTo: surface.topAnchor),
            pickerView.leadingAnchor.constraint(equalTo: surface.leadingAnchor),
            pickerView.trailingAnchor.constraint(equalTo: surface.trailingAnchor),
            pickerView.bottomAnchor.constraint(equalTo: surface.bottomAnchor)
        ])
        picker.didMove(toParent: container)
        return container
    }

    func updateUIViewController(_ controller: UIViewController, context: Context) {
        context.coordinator.parent = self
    }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        var parent: NativeMediaDocumentPicker

        init(parent: NativeMediaDocumentPicker) { self.parent = parent }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            parent.onPick(.success(urls))
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            parent.onCancel()
        }
    }
}

#Preview {
    ContentView()
}
