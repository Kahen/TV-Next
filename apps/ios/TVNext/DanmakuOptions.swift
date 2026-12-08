import Foundation

enum NativeDanmakuMode: Int, CaseIterable, Identifiable {
    case scrolling = 1
    case fixedTop = 5
    case fixedBottom = 4
    case reverse = 6

    static let allMask: UInt8 = 15
    var id: Int { rawValue }

    var bit: UInt8 {
        switch self {
        case .scrolling: 1
        case .fixedTop: 2
        case .fixedBottom: 4
        case .reverse: 8
        }
    }

    var label: String {
        switch self {
        case .scrolling: "普通滚动弹幕"
        case .fixedTop: "顶部固定弹幕"
        case .fixedBottom: "底部固定弹幕"
        case .reverse: "反向滚动弹幕"
        }
    }
}

enum NativeDanmakuLaneGroup: String, CaseIterable, Hashable, Identifiable {
    case scroll, top, bottom
    var id: Self { self }
    var maximum: Int { self == .scroll ? 20 : 10 }
    var label: String {
        switch self {
        case .scroll: "滚动弹幕行数上限"
        case .top: "顶部弹幕行数上限"
        case .bottom: "底部弹幕行数上限"
        }
    }
}

/// Device-local presentation preferences; never stores media URLs or comment payloads.
struct DanmakuOptions: Equatable, Codable {
    var enabled = true
    var opacity = 0.8
    var fontSize = 22.0
    var area = 0.5
    var duration = 8.0
    var offset = 0.0
    var blocked = ""
    // The option is absent in existing snapshots. Keep their previous all-visible behavior.
    var modeMask: UInt8? = nil
    var fixedDuration: Double? = nil
    var maxOnScreen: Int? = nil
    var scrollLaneLimit: Int? = nil
    var topLaneLimit: Int? = nil
    var bottomLaneLimit: Int? = nil

    static let fixedDurationRange = 2.0...10.0
    static let onScreenRange = 10...500
    var effectiveFixedDuration: Double { fixedDuration ?? 5 }
    var effectiveMaxOnScreen: Int { maxOnScreen ?? 150 }

    func laneLimit(_ group: NativeDanmakuLaneGroup) -> Int {
        switch group {
        case .scroll: scrollLaneLimit ?? 0
        case .top: topLaneLimit ?? 0
        case .bottom: bottomLaneLimit ?? 0
        }
    }

    func availableLanes(_ lanes: Int, for group: NativeDanmakuLaneGroup) -> Int {
        let limit = laneLimit(group)
        return limit > 0 ? min(lanes, limit) : lanes
    }

    mutating func setLaneLimit(_ value: Int, for group: NativeDanmakuLaneGroup) {
        let bounded: Int? = value <= 0 ? nil : min(value, group.maximum)
        switch group {
        case .scroll: scrollLaneLimit = bounded
        case .top: topLaneLimit = bounded
        case .bottom: bottomLaneLimit = bounded
        }
    }

    var visibleModeMask: UInt8 { modeMask ?? NativeDanmakuMode.allMask }

    func shows(_ mode: NativeDanmakuMode) -> Bool {
        (visibleModeMask & mode.bit) != 0
    }

    mutating func setVisible(_ visible: Bool, for mode: NativeDanmakuMode) {
        let updated = visible ? (visibleModeMask | mode.bit) : (visibleModeMask & ~mode.bit)
        modeMask = updated == NativeDanmakuMode.allMask ? nil : updated
    }
}

enum DanmakuOptionsStore {
    static let key = "tv-next-native-danmaku-options-v1"
    private static let maximumBytes = 8_192

    private static func valid(_ options: DanmakuOptions) -> Bool {
        options.opacity.isFinite && (0.1...1).contains(options.opacity) &&
        options.fontSize.isFinite && (12...40).contains(options.fontSize) &&
        options.area.isFinite && (0.25...1).contains(options.area) &&
        options.duration.isFinite && (3...15).contains(options.duration) &&
        DanmakuOptions.fixedDurationRange.contains(options.effectiveFixedDuration) &&
        DanmakuOptions.onScreenRange.contains(options.effectiveMaxOnScreen) &&
        NativeDanmakuLaneGroup.allCases.allSatisfy { (0...$0.maximum).contains(options.laneLimit($0)) } &&
        options.offset.isFinite && (-120...120).contains(options.offset) &&
        options.blocked.utf8.count <= 4_096 && options.visibleModeMask <= NativeDanmakuMode.allMask
    }

    /// Limit editable blocked words at extended grapheme-cluster boundaries.
    /// Never persist a partial emoji sequence or a detached combining mark.
    static func boundedBlocked(_ raw: String) -> String {
        guard raw.utf8.count > 4_096 else { return raw }
        var remaining = 4_096
        var result = String()
        for character in raw {
            let bytes = String(character).utf8.count
            if bytes > remaining { break }
            result.append(character)
            remaining -= bytes
        }
        return result
    }

    static func load(from defaults: UserDefaults = .standard) -> DanmakuOptions {
        guard let data = defaults.data(forKey: key), data.count <= maximumBytes,
              let value = try? JSONDecoder().decode(DanmakuOptions.self, from: data),
              valid(value) else { return DanmakuOptions() }
        return value
    }

    @discardableResult
    static func save(_ options: DanmakuOptions, to defaults: UserDefaults = .standard) -> Bool {
        guard valid(options), let data = try? JSONEncoder().encode(options),
              data.count <= maximumBytes else { return false }
        defaults.set(data, forKey: key)
        return true
    }

    static func clear(from defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: key)
    }
}
