import SwiftUI
import UniformTypeIdentifiers

struct EpgSection: View {
    let serverURL: String
    let session: NativeHomeSession?
    let channels: [TVChannel]
    var playbackGeneration=0
    var suggestion: String? = nil
    var timeZoneSuggestion: String? = nil
    let onPlay: (TVChannel)->Void
    @State private var xml=""
    @State private var sourceTimeZone=""
    @State private var sourceZoneFromSuggestion=false
    @State private var name=""
    @State private var url=""
    @State private var interval=360
    @State private var feeds: [NativeEpgFeed]=[]
    @State private var guide: NativeEpgGuide?
    @State private var snapshot: [TVChannel]=[]
    @State private var showingFile=false
    @State private var busy=false
    @State private var loadingGuide=false
    @State private var error: String?
    @State private var task: Task<Void,Never>?
    @State private var generation=UUID()
    @State private var replayCoordinator=NativeReplayRequestCoordinator()
    var body: some View {
        GroupBox("直播节目表 · XMLTV") {
            VStack(alignment:.leading,spacing:12) {
                Text("先导入 M3U。按 tvg-id 优先匹配，最多 300 个频道；点击后播放所对应的频道。")
                    .font(.caption).foregroundStyle(.secondary)
                TextField("节目表来源时区（可选）", text: sourceZoneInput, prompt: Text("Asia/Shanghai 或 +08:00"))
                    .textInputAutocapitalization(.never).autocorrectionDisabled().textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("epg-source-timezone")
                    .disabled(busy && !loadingGuide)
                if let timeZoneSuggestion {
                    Button("填入直播源声明的时区："+timeZoneSuggestion) {
                        sourceZoneFromSuggestion=true;sourceTimeZone=timeZoneSuggestion
                    }.disabled(busy && !loadingGuide)
                }
                Text("仅解释没有时区标记的时间。留空按 UTC 解析，不改变显示时区。")
                    .font(.caption).foregroundStyle(.secondary)
                TextEditor(text:$xml).frame(height:90).border(.secondary).accessibilityLabel("XMLTV 内容")
                HStack {
                    Button("选择 XMLTV 文件") { showingFile=true }
                    Button("解析节目表") { loadGuide(nil) }.disabled(busy || channels.isEmpty || xml.isEmpty)
                }.buttonStyle(.bordered)
                if session != nil { subscriptionControls }
                else { Text("登录家庭服务器后可保存节目表订阅并定时刷新。").font(.caption) }
                if busy { ProgressView() }
                if let error { Text(error).foregroundStyle(.red).font(.caption) }
                guideResults
            }
        }
        .fileImporter(isPresented:$showingFile,allowedContentTypes:[.xml,.plainText],allowsMultipleSelection:false) { result in
            do {
                guard let file=try result.get().first else { return }
                let access=file.startAccessingSecurityScopedResource();defer { if access { file.stopAccessingSecurityScopedResource() } }
                let handle=try FileHandle(forReadingFrom:file);defer { try? handle.close() }
                let data=try handle.read(upToCount:2_097_153) ?? Data()
                guard !data.isEmpty,data.count<=2_097_152,let text=String(data:data,encoding:.utf8) else { throw NativeRequestError.message("XMLTV 必须是 1 B 至 2 MiB 的 UTF-8 文件") }
                invalidate();xml=text
            } catch { self.error=error.localizedDescription }
        }
        .onChange(of:channels) { _,_ in invalidate();clearSuggestedSourceZone() }
        .onChange(of:timeZoneSuggestion) { _,_ in clearSuggestedSourceZone() }
        .onChange(of:serverURL) { _,_ in invalidate();url="" }
        .onChange(of:session?.token) { _,_ in invalidate();feeds=[];url="" }
        .onChange(of:suggestion) { previous,_ in
            if let previous, url == previous { url = "" }
        }
        .onChange(of:sourceTimeZone) { _,_ in invalidate();error=nil }
        .onChange(of:xml) { _,_ in invalidate() }
        .onDisappear { task?.cancel();generation=UUID();replayCoordinator.invalidate() }
    }
    private var sourceZoneInput: Binding<String> {
        Binding(get: { sourceTimeZone }, set: { sourceZoneFromSuggestion=false;sourceTimeZone=$0 })
    }
    private func clearSuggestedSourceZone() {
        if sourceZoneFromSuggestion {
            sourceZoneFromSuggestion=false;sourceTimeZone=""
        }
    }
    private var subscriptionControls: some View {
        VStack(alignment:.leading,spacing:10) {
            TextField("节目表名称",text:$name).textFieldStyle(.roundedBorder)
            if let suggestion {
                Button("填入播放列表声明的节目表网址") { url = suggestion }
                    .disabled(busy)
            }
            TextField("XMLTV / XMLTV.gz 订阅网址",text:$url).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled().textFieldStyle(.roundedBorder)
            Picker("刷新间隔",selection:$interval) {
                Text("15 分钟").tag(15);Text("1 小时").tag(60);Text("6 小时").tag(360);Text("24 小时").tag(1440)
            }
            HStack {
                Button("保存订阅") {
                    let payload=NativeEpgFeedWrite(name:name,url:url,intervalMinutes:interval)
                    run { api in let _: NativeEpgFeed=try await api.request("home/epg/feeds",body:payload);return try await api.get("home/epg/feeds") } receive: { (value:[NativeEpgFeed]) in feeds=value;name="";url="" }
                }.disabled(busy || name.isEmpty || url.isEmpty)
                Button("读取订阅") { reload() }.disabled(busy)
            }.buttonStyle(.bordered)
            ForEach(feeds) { feed in
                VStack(alignment:.leading) {
                    Text(feed.name).font(.headline)
                    Text(feed.updatedAt>0 ? "缓存于 "+Date(timeIntervalSince1970:Double(feed.updatedAt)/1000).formatted() : "尚未下载").font(.caption)
                    if let issue=feed.lastError { Text(issue).font(.caption).foregroundStyle(.orange) }
                    HStack {
                        Button("立即刷新") { mutate(feed,"refresh") }
                        Button("显示节目表") { loadGuide(feed) }.disabled(!feed.available || channels.isEmpty)
                        Button("删除订阅") { mutate(feed,"remove") }
                    }.disabled(busy).buttonStyle(.bordered)
                }
            }
        }
    }
    @ViewBuilder private var guideResults: some View {
        if let guide {
            Text("已匹配 \(guide.matchedChannels) / \(guide.totalChannels)")
            ForEach(Array(guide.channels.enumerated()),id:\.offset) { index,channel in
                VStack(alignment:.leading,spacing:6) {
                    HStack {
                        Text(channel.name).font(.headline)
                        if snapshot.indices.contains(index) { Button("播放频道") { replayCoordinator.invalidate();onPlay(snapshot[index]) } }
                    }
                    if let current=channel.current { Text("正在播："+current.title+" · "+current.range) }
                    ForEach(Array((channel.previous ?? []).enumerated()),id:\.offset) { _,program in
                        VStack(alignment:.leading) {
                            Text(program.start+" · "+program.title).font(.caption)
                            if snapshot.indices.contains(index),snapshot[index].catchup != nil {
                                NativeLiveReplayControls(channel:snapshot[index],serverURL:serverURL,session:session,onPlay:onPlay,programme:program,playbackGeneration:playbackGeneration,coordinator:replayCoordinator)
                            }
                        }
                    }
                    ForEach(Array(channel.upcoming.enumerated()),id:\.offset) { _,program in
                        Text(program.range+" · "+program.title).font(.caption)
                    }
                }.padding(.vertical,6)
            }
            ForEach(Array(guide.warnings.enumerated()),id:\.offset) { _,warning in Text(warning).font(.caption) }
        }
    }
    private func invalidate() { replayCoordinator.invalidate();task?.cancel();generation=UUID();busy=false;loadingGuide=false;guide=nil;snapshot=[] }
    private func reload() {
        run { api in try await api.get("home/epg/feeds") } receive: { (value:[NativeEpgFeed]) in feeds=value }
    }
    private func mutate(_ feed: NativeEpgFeed,_ action: String) {
        run { api in
            if action=="refresh" { let _: NativeEpgFeed=try await api.request("home/epg/feeds/"+feed.id+"/refresh",body:EmptyHomeRequest()) }
            else { let _: [String:Bool]=try await api.request("home/epg/feeds/"+feed.id+"/remove",body:EmptyHomeRequest()) }
            return try await api.get("home/epg/feeds")
        } receive: { (value:[NativeEpgFeed]) in feeds=value;guide=nil;snapshot=[] }
    }
    private func loadGuide(_ feed: NativeEpgFeed?) {
        let entries=Array(channels.prefix(300))
        guard feed != nil || (!xml.isEmpty && xml.utf8.count<=2_097_152) else { error="XMLTV 内容超过 2 MiB";return }
        let zone = NativeEpgRequest.normalizedSourceTimeZone(sourceTimeZone)
        guard (zone?.utf16.count ?? 0) <= 64 else { error="来源时区不能超过 64 个字符";return }
        let payload=NativeEpgRequest(xml:feed==nil ? xml:nil,channels:entries.map { NativeEpgChannelRequest(id:$0.tvgId,name:$0.name,tvgName:$0.tvgName) },sourceTimeZone:zone)
        guide=nil;snapshot=[]
        run(isGuide: true) { api in try await api.request(feed.map { "home/epg/feeds/"+$0.id+"/guide" } ?? "epg/guide",body:payload) } receive: { (value:NativeEpgGuide) in guide=value;snapshot=entries }
    }
    private func run<T>(isGuide: Bool = false, _ operation: @escaping (TVNextAPI) async throws -> T,receive: @escaping (T)->Void) {
        task?.cancel();let id=UUID();generation=id;busy=true;loadingGuide=isGuide;error=nil
        task=Task { @MainActor in
            defer { if generation==id { busy=false;loadingGuide=false } }
            do {
                guard let server=URL(string:serverURL) else { throw APIError.invalidServer }
                let value=try await operation(TVNextAPI(server:server,token:session?.token))
                try Task.checkCancellation();guard generation==id else { return };receive(value)
            } catch { if generation==id && !Task.isCancelled { self.error=error.localizedDescription } }
        }
    }
}
