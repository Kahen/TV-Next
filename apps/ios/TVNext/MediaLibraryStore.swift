import CoreGraphics
import AVFoundation
import Combine
import CryptoKit
import Foundation

private struct SavedLibrary: Codable {
    let version: Int
    let channels: [TVChannel]
    let favorites: [String]
    let recent: [TVChannel]
    let positions: [String: Double]
    let recentTimes: [String:Double]?
}

/// A hashed subscription title key for local preferences, independent of episode, line, or playback URL.
struct NativePlaybackSpeedTitle {
    let digest: String

    init?(subscription: String, site: String, title: String) {
        guard !subscription.isEmpty, !site.isEmpty, !title.isEmpty,
              let bytes = try? JSONEncoder().encode([subscription, site, title]) else { return nil }
        digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }
}

private struct NativePlaybackSpeedChoice: Codable {
    let digest: String
    let speed: Float
}

private struct NativeAudioPreference: Codable {
    let urlDigest: String
    let displayName: String
    let languageTag: String?
}

private struct NativeAudioPreferenceSnapshot: Codable {
    let version: Int
    let entries: [NativeAudioPreference]
}

private struct NativeSubtitlePreference: Codable {
    let urlDigest: String
    let displayName: String?
    let languageTag: String?
    let isOff: Bool
}

private struct NativeSubtitlePreferenceSnapshot: Codable {
    let version: Int
    let entries: [NativeSubtitlePreference]
}

struct NativeAudioTrack: Identifiable, Equatable {
    let id: Int
    let title: String
}

struct NativeSubtitleTrack: Identifiable, Equatable {
    let id: Int
    let title: String
}

@MainActor
final class MediaLibraryStore: ObservableObject {
    @Published private(set) var playbackGeneration=0
    @Published private var providerSkipData: [NativeProviderSkipSegment] = []
    private var providerSkipGeneration = -1
    private var providerSkipURL: String?
    @Published private(set) var automaticProviderSkipEnabled = false
    @Published private(set) var automaticProviderSkipCount = 0
    private var automaticProviderSkipState = NativeAutomaticProviderSkipState()
    private var playbackSeekInFlight = false
    private var playbackSeekID = UUID()

    private func resetProviderSkipContext() {
        providerSkipData = []
        providerSkipGeneration = -1
        providerSkipURL = nil
        automaticProviderSkipEnabled = false
        automaticProviderSkipCount = 0
        automaticProviderSkipState = NativeAutomaticProviderSkipState()
        playbackSeekInFlight = false
        playbackSeekID = UUID()
        pendingSharedOpening = nil
    }

    var providerSkipSegments: [NativeProviderSkipSegment] {
        guard providerSkipGeneration == playbackGeneration,
              let channel = current, channel.url == providerSkipURL,
              requestedChannel?.url == channel.url, currentLocalFile == nil,
              channel.replay == nil, channel.timeshift == nil else { return [] }
        return providerSkipData
    }

    var activeProviderSkipSegment: NativeProviderSkipSegment? {
        guard let item = player.currentItem, item.status == .readyToPlay else { return nil }
        return providerSkipSegments.first {
            $0.target(current: player.currentTime().seconds, duration: item.duration.seconds) != nil
        }
    }

    @discardableResult
    func skipProviderSegment(_ segment: NativeProviderSkipSegment, generation: Int) -> Bool {
        guard generation == playbackGeneration, providerSkipSegments.contains(segment),
              let item = player.currentItem, item.status == .readyToPlay,
              let target = segment.target(current: player.currentTime().seconds, duration: item.duration.seconds) else { return false }
        return handleSystemPlaybackCommand(.seek(target))
    }

    @discardableResult
    func setAutomaticProviderSkipEnabled(_ enabled: Bool, generation: Int) -> Bool {
        guard generation == playbackGeneration, !providerSkipSegments.isEmpty else { return false }
        if automaticProviderSkipEnabled != enabled, let item = player.currentItem {
            automaticProviderSkipState.rebaseClock(to: player.currentTime().seconds,
                duration: item.duration.seconds)
        }
        automaticProviderSkipEnabled = enabled
        // Do not re-arm consumed ranges on an off/on toggle within one playback.
        return true
    }

    private func tickAutomaticProviderSkip() {
        guard automaticProviderSkipEnabled, !playbackSeekInFlight,
              let item = player.currentItem, item.status == .readyToPlay else { return }
        let segments = providerSkipSegments
        guard !segments.isEmpty,
              let target = automaticProviderSkipState.target(segments: segments,
                  current: player.currentTime().seconds, duration: item.duration.seconds,
                  playing: player.timeControlStatus == .playing) else { return }
        let generation = playbackGeneration
        _ = seekPlayback(to: target, automaticProvider: true) { [weak self] in
            guard let self, self.playbackGeneration == generation else { return }
            self.automaticProviderSkipCount += 1
        }
    }
    @Published private(set) var channels: [TVChannel] = []
    // One imported guide address, only in memory and never part of a snapshot.
    @Published private(set) var playlistGuideSuggestion: String?
    @Published private(set) var playlistTimeZoneSuggestion: String?
    @Published private(set) var favorites: [String] = []
    @Published private(set) var recent: [TVChannel] = []
    @Published private(set) var positions: [String: Double] = [:]
    @Published private(set) var current: TVChannel?
    @Published private(set) var localFileName: String?
    @Published private(set) var playbackError: String?
    @Published private(set) var pictureInPictureActive = false
    @Published private(set) var backgroundPlaybackEnabled = false
    @Published private(set) var applicationInBackground = false
    private let backgroundStorageKey = "tv-next-background-audio-v1"
    private var mediaControls: NativeMediaControls?
    private var rateObservation: NSKeyValueObservation?
    private var mediaTimeObserver: Any?
    private var playbackObservers: [NSObjectProtocol] = []
    @Published private(set) var captionLines: [CaptionDisplayLine] = []
    @Published private(set) var videoPresentationSize: CGSize = .zero
    @Published private(set) var captionOffset: TimeInterval = 0

    private var recentTimes: [String:Double] = [:]
    private var currentLocalFile: URL?
    private var captionCues: [CaptionCue] = []
    @Published private(set) var captionTranscriptID = UUID()
    private var captionObserver: Any?

    let player = AVPlayer()
    @Published private(set) var audioTracks: [NativeAudioTrack] = []
    @Published private(set) var selectedAudioTrack: Int?
    private var audioTrackTask: Task<Void, Never>?
    private var audioTrackItem: AVPlayerItem?
    private var audioTrackGroup: AVMediaSelectionGroup?
    private let audioPreferenceStorageKey = "tv-next-native-audio-preferences-v1"
    private var audioPreferences: [NativeAudioPreference] = []

    private func mediaPreferenceKey() -> String? {
        guard let channel = current, channel.replay == nil, currentLocalFile == nil,
              MediaAddress.valid(channel.url) else { return nil }
        return SHA256.hash(data: Data(channel.url.utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    private func restoreAudioPreferences() {
        guard let data = defaults.data(forKey: audioPreferenceStorageKey), data.count <= 64_000,
              let snapshot = try? JSONDecoder().decode(NativeAudioPreferenceSnapshot.self, from: data),
              snapshot.version == 1 || snapshot.version == 2 else { return }
        var seen = Set<String>()
        audioPreferences = Array(snapshot.entries.reversed().filter { entry in
            entry.urlDigest.count == 64 && entry.urlDigest.allSatisfy(\.isHexDigit) &&
            Self.isValidStoredAudioDisplayName(entry.displayName, version: snapshot.version) &&
            (entry.languageTag?.count ?? 0) <= 64 &&
            seen.insert(entry.urlDigest).inserted
        }.prefix(100).reversed())
    }

    /// The menu may abbreviate labels, but the saved identity must be complete.
    /// Truncated names could otherwise select a different provider rendition.
    static func persistableAudioDisplayName(_ name: String) -> String? {
        guard !name.isEmpty, name.count <= 80 else { return nil }
        return name
    }

    /// V1 stored a truncated 80-character prefix. Such entries cannot be
    /// distinguished from a legitimate 80-character name, so drop them when
    /// migrating; V2 stores only complete identities.
    static func isValidStoredAudioDisplayName(_ name: String, version: Int) -> Bool {
        guard persistableAudioDisplayName(name) != nil else { return false }
        return version == 2 || (version == 1 && name.count < 80)
    }

    /// Match full AVFoundation identities, never menu labels or stale indices.
    /// Duplicate name/language pairs are ambiguous and must not auto-select.
    static func uniqueAudioPreferenceIndex(
        in options: [(name: String, languageTag: String?)],
        name: String, languageTag: String?
    ) -> Int? {
        guard persistableAudioDisplayName(name) != nil else { return nil }
        return NativeTrackPreferencePolicy.uniqueVisibleIndex(
            in: options, name: name, languageTag: languageTag)
    }

    private func rememberAudioPreference(_ option: AVMediaSelectionOption) {
        guard let key = mediaPreferenceKey() else { return }
        let name = Self.persistableAudioDisplayName(option.displayName)
        let languageTag = option.extendedLanguageTag
        // An unpersistable explicit choice must also invalidate any previous
        // choice for this title, rather than restoring a now-stale track later.
        let saved: [NativeAudioPreference]
        if let name, (languageTag?.count ?? 0) <= 64 {
            saved = [NativeAudioPreference(urlDigest: key, displayName: name, languageTag: languageTag)]
        } else {
            saved = []
        }
        let updated = Array((audioPreferences.filter { $0.urlDigest != key } + saved).suffix(100))
        let snapshot = NativeAudioPreferenceSnapshot(version: 2, entries: updated)
        guard let data = try? JSONEncoder().encode(snapshot), data.count <= 64_000 else { return }
        defaults.set(data, forKey: audioPreferenceStorageKey)
        audioPreferences = updated
    }
    /// A saved selection belongs to this exact remote VOD URL digest only.
    /// Forgetting it changes the next playback, not the installed AVPlayerItem.
    var hasSavedAudioPreferenceForCurrentMedia: Bool {
        guard let key = mediaPreferenceKey() else { return false }
        return audioPreferences.contains { $0.urlDigest == key }
    }

    @discardableResult
    func forgetCurrentAudioPreference() -> Bool {
        guard let key = mediaPreferenceKey(),
              audioPreferences.contains(where: { $0.urlDigest == key }) else { return false }
        let updated = audioPreferences.filter { $0.urlDigest != key }
        let snapshot = NativeAudioPreferenceSnapshot(version: 2, entries: updated)
        guard let data = try? JSONEncoder().encode(snapshot), data.count <= 64_000 else { return false }
        objectWillChange.send()
        defaults.set(data, forKey: audioPreferenceStorageKey)
        audioPreferences = updated
        return true
    }

    @Published private(set) var subtitleTracks: [NativeSubtitleTrack] = []
    @Published private(set) var selectedSubtitleTrack: Int?
    @Published private(set) var canDisableEmbeddedSubtitles = false
    private var subtitleTrackTask: Task<Void, Never>?
    private var subtitleTrackItem: AVPlayerItem?
    private var subtitleTrackGroup: AVMediaSelectionGroup?
    private let subtitlePreferenceStorageKey = "tv-next-native-subtitle-preferences-v1"
    private var subtitlePreferences: [NativeSubtitlePreference] = []

    private func restoreSubtitlePreferences() {
        guard let data = defaults.data(forKey: subtitlePreferenceStorageKey),
              data.count <= 64_000,
              let snapshot = try? JSONDecoder().decode(NativeSubtitlePreferenceSnapshot.self, from: data),
              snapshot.version == 1 else { return }
        var seen = Set<String>()
        subtitlePreferences = Array(snapshot.entries.reversed().filter { entry in
            let validChoice = NativeSubtitlePreferencePolicy.normalizedChoice(
                displayName: entry.displayName, languageTag: entry.languageTag,
                isOff: entry.isOff) != nil
            return entry.urlDigest.count == 64 && entry.urlDigest.allSatisfy(\.isHexDigit)
                && validChoice && seen.insert(entry.urlDigest).inserted
        }.prefix(100).reversed())
    }

    /// Display labels may be shortened for the menu, but a persisted identity
    /// must never be shortened: two provider renditions can share the same prefix.
    static func persistableSubtitleDisplayName(_ name: String) -> String? {
        guard !name.isEmpty, name.count <= 80 else { return nil }
        return name
    }

    /// Match the entire group for ambiguity, not just the 16 visible menu rows.
    static func uniqueSubtitlePreferenceIndex(
        in options: [(name: String, languageTag: String?)],
        name: String, languageTag: String?
    ) -> Int? {
        guard persistableSubtitleDisplayName(name) != nil else { return nil }
        return NativeTrackPreferencePolicy.uniqueVisibleIndex(
            in: options, name: name, languageTag: languageTag)
    }

    private func rememberSubtitlePreference(_ option: AVMediaSelectionOption?) {
        rememberSubtitlePreferenceIdentity(displayName: option?.displayName,
            languageTag: option?.extendedLanguageTag, isOff: option == nil)
    }

    /// Called only after an explicit selection. If its full identity cannot be
    /// persisted, remove the previous per-title choice instead of restoring a
    /// stale track on the next playback. The current AVPlayer selection stays.
    func rememberSubtitlePreferenceIdentity(displayName: String?, languageTag: String?, isOff: Bool) {
        guard let key = mediaPreferenceKey() else { return }
        let identity = NativeSubtitlePreferencePolicy.normalizedChoice(
            displayName: displayName, languageTag: languageTag, isOff: isOff)
        let saved: [NativeSubtitlePreference] = identity.map {
            [NativeSubtitlePreference(urlDigest: key, displayName: $0.displayName,
                languageTag: $0.languageTag, isOff: $0.isOff)]
        } ?? []
        let updated = Array((subtitlePreferences.filter { $0.urlDigest != key } + saved).suffix(100))
        let snapshot = NativeSubtitlePreferenceSnapshot(version: 1, entries: updated)
        guard let data = try? JSONEncoder().encode(snapshot), data.count <= 64_000 else { return }
        defaults.set(data, forKey: subtitlePreferenceStorageKey)
        subtitlePreferences = updated
    }

    var hasSavedSubtitlePreferenceForCurrentMedia: Bool {
        guard let key = mediaPreferenceKey() else { return false }
        return subtitlePreferences.contains { $0.urlDigest == key }
    }

    /// Forget a saved track or explicit Off for this title only. Neither
    /// current AVPlayer selection nor any other title's preference changes.
    @discardableResult
    func forgetCurrentSubtitlePreference() -> Bool {
        guard let key = mediaPreferenceKey(),
              subtitlePreferences.contains(where: { $0.urlDigest == key }) else { return false }
        let updated = subtitlePreferences.filter { $0.urlDigest != key }
        let snapshot = NativeSubtitlePreferenceSnapshot(version: 1, entries: updated)
        guard let data = try? JSONEncoder().encode(snapshot), data.count <= 64_000 else { return false }
        objectWillChange.send()
        defaults.set(data, forKey: subtitlePreferenceStorageKey)
        subtitlePreferences = updated
        return true
    }

    /// Only the installed item may receive a legible-track selection.
    /// nil explicitly disables subtitles when the media group permits it.
    func selectSubtitleTrack(_ index: Int?) -> Bool {
        guard let item = subtitleTrackItem, player.currentItem === item,
              let group = subtitleTrackGroup else { return false }
        if let index {
            guard index >= 0, index < subtitleTracks.count,
                  index < group.options.count else { return false }
            player.appliesMediaSelectionCriteriaAutomatically = false
            item.select(group.options[index], in: group)
            selectedSubtitleTrack = index
            rememberSubtitlePreference(group.options[index])
        } else {
            guard group.allowsEmptySelection else { return false }
            player.appliesMediaSelectionCriteriaAutomatically = false
            item.select(nil, in: group)
            selectedSubtitleTrack = nil
            rememberSubtitlePreference(nil)
        }
        return true
    }

    private func discoverEmbeddedSubtitles(for item: AVPlayerItem) {
        subtitleTrackTask?.cancel()
        subtitleTrackTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                guard let group = try await item.asset.loadMediaSelectionGroup(for: .legible),
                      !Task.isCancelled, self.player.currentItem === item else { return }
                self.subtitleTrackItem = item
                self.subtitleTrackGroup = group
                self.canDisableEmbeddedSubtitles = group.allowsEmptySelection
                self.subtitleTracks = Array(group.options.prefix(16).enumerated().map { index, option in
                    let label = String(option.displayName.prefix(80))
                    return NativeSubtitleTrack(id: index,
                        title: "字幕 \(index + 1) · " + (label.isEmpty ? "未命名" : label))
                })
                if let selected = item.currentMediaSelection.selectedMediaOption(in: group) {
                    self.selectedSubtitleTrack = self.subtitleTracks.first(where: {
                        group.options[$0.id] === selected
                    })?.id
                } else {
                    self.selectedSubtitleTrack = nil
                }
                // Restore only an exact, unique identity on the currently installed item.
                if let key = self.mediaPreferenceKey(),
                   let preference = self.subtitlePreferences.first(where: { $0.urlDigest == key }) {
                    if preference.isOff {
                        if group.allowsEmptySelection {
                            self.player.appliesMediaSelectionCriteriaAutomatically = false
                            item.select(nil, in: group)
                            self.selectedSubtitleTrack = nil
                        }
                    } else {
                        let options = group.options
                        if let name = preference.displayName,
                           let index = Self.uniqueSubtitlePreferenceIndex(
                            in: options.map { (name: $0.displayName, languageTag: $0.extendedLanguageTag) },
                            name: name, languageTag: preference.languageTag) {
                            self.player.appliesMediaSelectionCriteriaAutomatically = false
                            item.select(options[index], in: group)
                            self.selectedSubtitleTrack = index
                        }
                    }
                }
            } catch {
                // No selectable legible group: retain native playback and external caption support.
            }
        }
    }

    /// Media selection is ephemeral and scoped to the installed AVPlayerItem.
    func selectAudioTrack(_ index: Int) -> Bool {
        guard let item = audioTrackItem, player.currentItem === item,
              let group = audioTrackGroup,
              index >= 0, index < audioTracks.count, index < group.options.count else { return false }
        player.appliesMediaSelectionCriteriaAutomatically = false
        item.select(group.options[index], in: group)
        selectedAudioTrack = index
        rememberAudioPreference(group.options[index])
        return true
    }

    private func resetMediaSelections() {
        endPlaybackSpeedHold()
        presentationSizeObservation?.invalidate()
        presentationSizeObservation = nil
        if videoPresentationSize != .zero { videoPresentationSize = .zero }
        subtitleTrackTask?.cancel()
        subtitleTrackTask = nil
        subtitleTrackItem = nil
        subtitleTrackGroup = nil
        subtitleTracks = []
        selectedSubtitleTrack = nil
        canDisableEmbeddedSubtitles = false
        player.appliesMediaSelectionCriteriaAutomatically = true
        audioTrackTask?.cancel()
        audioTrackTask = nil
        audioTrackItem = nil
        audioTrackGroup = nil
        audioTracks = []
        selectedAudioTrack = nil
    }

    private func discoverAudioTracks(for item: AVPlayerItem) {
        audioTrackTask?.cancel()
        audioTrackTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                guard let group = try await item.asset.loadMediaSelectionGroup(for: .audible),
                      !Task.isCancelled, self.player.currentItem === item else { return }
                self.audioTrackItem = item
                self.audioTrackGroup = group
                self.audioTracks = Array(group.options.prefix(16).enumerated().map { index, option in
                    let label = String(option.displayName.prefix(80))
                    return NativeAudioTrack(id: index, title: "音轨 \(index + 1) · " + (label.isEmpty ? "未命名" : label))
                })
                if let selected = item.currentMediaSelection.selectedMediaOption(in: group) {
                    self.selectedAudioTrack = self.audioTracks.first(where: {
                        group.options[$0.id] === selected
                    })?.id
                } else {
                    self.selectedAudioTrack = nil
                }
                // Reapply only a unique, exact match. Never use a stale numeric index.
                if let key = self.mediaPreferenceKey(),
                   let preference = self.audioPreferences.first(where: { $0.urlDigest == key }) {
                    // All options participate in identity matching. An
                    // invisible 17th rendition may duplicate a visible one.
                    let options = group.options
                    if let index = Self.uniqueAudioPreferenceIndex(
                        in: options.map { (name: $0.displayName, languageTag: $0.extendedLanguageTag) },
                        name: preference.displayName, languageTag: preference.languageTag
                    ) {
                        self.player.appliesMediaSelectionCriteriaAutomatically = false
                        item.select(options[index], in: group)
                        self.selectedAudioTrack = index
                    }
                }
            } catch {
                // Some codecs/containers expose no AVFoundation media-selection group.
                // Keep system playback working rather than presenting an unusable menu.
            }
        }
    }

    @Published private(set) var playbackSpeed: Float = 1.0
    private let playbackSpeedStorageKey = "tv-next-native-playback-speed-v1"
    private var playbackSpeedTitle: NativePlaybackSpeedTitle?
    @Published private var temporaryPlaybackSpeed: (item: AVPlayerItem, priorRate: Float)?
    var isPlaybackSpeedHeld: Bool { temporaryPlaybackSpeed != nil }

    @discardableResult
    func beginPlaybackSpeedHold() -> Bool {
        guard temporaryPlaybackSpeed == nil, !applicationInBackground,
              let item = player.currentItem, item.status == .readyToPlay,
              player.timeControlStatus == .playing, player.rate > 0, player.rate < 2 else { return false }
        temporaryPlaybackSpeed = (item, player.rate)
        // Unlike a manual speed choice, this must not update the default or preferences.
        player.rate = 2
        updateSystemMetadata()
        return true
    }

    func endPlaybackSpeedHold() {
        guard let hold = temporaryPlaybackSpeed else { return }
        temporaryPlaybackSpeed = nil
        // An old gesture must not change a replacement item or resume paused playback.
        if player.currentItem === hold.item, player.rate == 2, player.timeControlStatus != .paused {
            player.rate = hold.priorRate
        }
        updateSystemMetadata()
    }

    private func savedPlaybackSpeeds() -> [NativePlaybackSpeedChoice] {
        guard let data = defaults.data(forKey: playbackSpeedStorageKey), data.count <= 16_384,
              let entries = try? JSONDecoder().decode([NativePlaybackSpeedChoice].self, from: data)
        else { return [] }
        return entries.suffix(100).filter {
            $0.digest.utf8.count == 64 && $0.digest.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) } &&
            $0.speed != 1 && NativePlaybackCommand.acceptsRemoteRate($0.speed)
        }
    }

    private func applyPlaybackSpeed(_ speed: Float) {
        endPlaybackSpeedHold()
        playbackSpeed = speed
        player.defaultRate = speed
        if player.timeControlStatus == .playing { player.rate = speed }
    }

    private func beginPlaybackSpeedScope(_ title: NativePlaybackSpeedTitle?) {
        playbackSpeedTitle = title
        subscriptionOpening = title.flatMap { titleOpeningStore.storedOpening(for: $0.digest) }
        subscriptionEndingDistance = title.flatMap { titleEndingStore.storedEndingDistance(for: $0.digest) }
        sharedEndingProgress = NativeSharedEndingProgress()
        let saved = title.flatMap { key in savedPlaybackSpeeds().last { $0.digest == key.digest } }
        applyPlaybackSpeed(saved?.speed ?? 1)
    }

    func setPlaybackSpeed(_ speed: Float) {
        guard speed.isFinite else { return }
        let accepted = min(2, max(0.75, speed))
        applyPlaybackSpeed(accepted)
        if let title = playbackSpeedTitle, NativePlaybackCommand.acceptsRemoteRate(accepted) {
            var choices = savedPlaybackSpeeds().filter { $0.digest != title.digest }
            if accepted != 1 { choices.append(.init(digest: title.digest, speed: accepted)) }
            if choices.isEmpty {
                defaults.removeObject(forKey: playbackSpeedStorageKey)
            } else if let data = try? JSONEncoder().encode(Array(choices.suffix(100))) {
                defaults.set(data, forKey: playbackSpeedStorageKey)
            }
        }
        updateSystemMetadata()
    }
    private let storageKey = "tv-next-library-v1"
    private let defaults: UserDefaults
    private let introOutroStore: NativeIntroOutroMarkerStore
    private let titleOpeningStore: NativeIntroOutroMarkerStore
    @Published private(set) var subscriptionOpening: Double?
    private let titleEndingStore: NativeIntroOutroMarkerStore
    @Published private(set) var subscriptionEndingDistance: Double?
    private var sharedEndingProgress = NativeSharedEndingProgress()
    var canShareSubscriptionMarkers: Bool { playbackSpeedTitle != nil && introOutroContext() != nil }
    @Published private(set) var introOutroMarkers: NativeIntroOutroMarkers?
    private var automaticSkipState = NativeAutomaticSkipState()
    private var preserveIntroGeneration: Int?
    private var timeObserver: Any?
    private var statusObservation: NSKeyValueObservation?
    private var durationObservation: NSKeyValueObservation?
    private var presentationSizeObservation: NSKeyValueObservation?
    private var requestedChannel: TVChannel?
    private var libraryPlaybackGeneration: Int?

    var liveLineSelection: NativeLiveLineSelection? {
        guard libraryPlaybackGeneration == playbackGeneration, let requestedChannel else { return nil }
        return NativeLiveLineSelection(playlist: channels, selected: requestedChannel)
    }

    var canStepLiveChannel: Bool {
        guard libraryPlaybackGeneration == playbackGeneration, let requestedChannel else { return false }
        return channels.contains(requestedChannel) && playableLibraryChannel(requestedChannel)
    }

    func liveChannelNeighbors(acrossGroups: Bool = false) -> NativeLiveChannelNeighbors? {
        guard libraryPlaybackGeneration == playbackGeneration, let requestedChannel else { return nil }
        return NativeLiveChannelNeighbors(playlist: channels, selected: requestedChannel, acrossGroups: acrossGroups)
    }

    func moveLiveChannel(forward: Bool, generation: Int, acrossGroups: Bool = false) {
        guard generation == playbackGeneration, let neighbors = liveChannelNeighbors(acrossGroups: acrossGroups),
              let target = forward ? neighbors.next : neighbors.previous else { return }
        playLibraryChannel(target)
    }

    func playLibraryChannel(_ channel: TVChannel) {
        let belongsToPlaylist = channels.contains(channel) && channel.replay == nil
        let before = playbackGeneration
        play(channel)
        if belongsToPlaylist, playbackGeneration != before {
            libraryPlaybackGeneration = playbackGeneration
        }
    }

    func nextLiveLine(generation: Int) {
        guard generation == playbackGeneration, let selection = liveLineSelection else { return }
        playLibraryChannel(selection.next)
    }

    private let createRelay: @MainActor (TVNextAPI, NativeRelayRequest) async throws -> NativeRelayResponse
    private let resolveReplay: @MainActor (TVNextAPI, NativeReplayRequest) async throws -> NativeReplaySession
    private var relayAPI: TVNextAPI?
    private var relayContext=""
    private var relayTask: Task<Void,Never>?
    private var relayGeneration=UUID()
    private var activeRelay: (TVNextAPI,String)?

    func configureRelay(server: String,session: NativeHomeSession?) {
        let context=server+"|"+(session?.token ?? "")
        guard context != relayContext else { return }
        relayContext=context
        savePosition()
        cancelRelay()
        if let session,let url=URL(string:server),["http","https"].contains(url.scheme?.lowercased() ?? "") {
            relayAPI=TVNextAPI(server:url,token:session.token)
        } else { relayAPI=nil }
    }
    private func release(_ api: TVNextAPI,_ ticket: String) {
        Task { let _: [String:Bool]? = try? await api.request("home/media/"+ticket+"/close",body:EmptyHomeRequest()) }
    }
    private func cancelRelay() {
        relayGeneration=UUID();relayTask?.cancel();relayTask=nil
        if let (api,ticket)=activeRelay {
            player.pause();player.replaceCurrentItem(with:nil);resetMediaSelections();release(api,ticket)
        }
        activeRelay=nil
    }

    init(defaults: UserDefaults = .standard,
         createRelay: @escaping @MainActor (TVNextAPI, NativeRelayRequest) async throws -> NativeRelayResponse = { api, request in
             try await api.request("home/media/sessions", body: request)
         }, resolveReplay: @escaping @MainActor (TVNextAPI, NativeReplayRequest) async throws -> NativeReplaySession = { api, request in
             try await api.request("subscriptions/replay", body: request)
         }) {
        self.defaults = defaults
        self.introOutroStore = NativeIntroOutroMarkerStore(defaults: defaults)
        self.titleOpeningStore = NativeIntroOutroMarkerStore(defaults: defaults, key: "tv-next-subscription-opening-v1")
        self.titleEndingStore = NativeIntroOutroMarkerStore(defaults: defaults, key: "tv-next-subscription-ending-v1")
        self.createRelay = createRelay
        self.resolveReplay = resolveReplay
        player.allowsExternalPlayback = true
        restore()
        restoreAudioPreferences()
        restoreSubtitlePreferences()
        setBackgroundPlaybackEnabled(defaults.bool(forKey: backgroundStorageKey))
        rateObservation = player.observe(\.rate, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.player.rate == 0 && self.player.timeControlStatus == .paused {
                    self.sharedEndingProgress.resetObservation()
                    self.endPlaybackSpeedHold()
                }
                self.updateSystemMetadata()
            }
        }
        mediaTimeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 1, preferredTimescale: 600), queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                // User-created markers take priority. Never submit competing
                // marker/provider seeks on the same observer tick.
                if self?.tickAutomaticSkip() != true, self?.tickSharedEnding() != true {
                    self?.tickAutomaticProviderSkip()
                }
                self?.updateSystemMetadata()
            }
        }
        let center = NotificationCenter.default
        // AVKit's native timeline can seek without going through seekPlayback.
        playbackObservers.append(center.addObserver(forName: AVPlayerItem.timeJumpedNotification,
                                                     object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, let item = note.object as? AVPlayerItem, self.player.currentItem === item else { return }
                self.sharedEndingProgress.resetObservation()
            }
        })
        playbackObservers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  AVAudioSession.InterruptionType(rawValue: raw) == .began else { return }
            Task { @MainActor [weak self] in self?.suspendPlayback(force: true) }
        })
        playbackObservers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable else { return }
            Task { @MainActor [weak self] in self?.suspendPlayback(force: true) }
        })
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 8, preferredTimescale: 600),
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.savePosition() }
        }
        captionObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.2, preferredTimescale: 600),
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.refreshCaptions() }
        }
    }

    deinit {
        for observer in playbackObservers { NotificationCenter.default.removeObserver(observer) }
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        if let captionObserver { player.removeTimeObserver(captionObserver) }
        if let mediaTimeObserver { player.removeTimeObserver(mediaTimeObserver) }
        rateObservation?.invalidate()
        statusObservation?.invalidate()
        durationObservation?.invalidate()
        presentationSizeObservation?.invalidate()
        relayTask?.cancel()
        audioTrackTask?.cancel()
        subtitleTrackTask?.cancel()
        LocalMediaStager.discard(currentLocalFile)
    }

    @discardableResult
    func importChannels(_ input: [TVChannel], epgSuggestion: String? = nil, epgTimeZoneSuggestion: String? = nil) -> Bool {
        // Preserve the original order and remove duplicate stream URLs.
        var seen = Set<String>()
        let replacement = Array(input.filter {
            MediaAddress.valid($0.url) && seen.insert($0.url).inserted
        }.prefix(1500))
        guard !replacement.isEmpty else { return false }
        libraryPlaybackGeneration = nil
        channels = replacement.map(\.normalizingChannelNumber)
        playlistGuideSuggestion = M3UParser.guideSuggestion(epgSuggestion)
        playlistTimeZoneSuggestion = epgTimeZoneSuggestion.flatMap { NativeEpgRequest.normalizedSourceTimeZone($0) }
            .flatMap { $0.utf16.count <= 64 ? $0 : nil }
        persist()
        return true
    }

    func toggleFavorite(_ channel: TVChannel) {
        guard MediaAddress.valid(channel.url) else { return }
        if favorites.contains(channel.url) {
            favorites.removeAll { $0 == channel.url }
        } else {
            favorites.insert(channel.url, at: 0)
            favorites = Array(favorites.prefix(300))
        }
        persist()
    }

    func isFavorite(_ channel: TVChannel) -> Bool {
        favorites.contains(channel.url)
    }

    struct PlaybackHandoff {
        let position: Double?
        let shouldPlay: Bool

        let preservesIntro: Bool

        init(position: Double?, shouldPlay: Bool, preservesIntro: Bool = false) {
            self.position = position
            self.shouldPlay = shouldPlay
            self.preservesIntro = preservesIntro
        }

        static let restart = Self(position: 0, shouldPlay: true, preservesIntro: true)
    }

    func capturePlaybackHandoff() -> PlaybackHandoff {
        let time = player.currentTime().seconds
        let duration = player.currentItem?.duration.seconds
        let position: Double? = duration.map { $0.isFinite && time.isFinite && time >= 0 && time < $0 } == true ? time : nil
        return PlaybackHandoff(position: position, shouldPlay: player.timeControlStatus != .paused)
    }

    func play(_ channel: TVChannel, providerSkipSegments: [NativeProviderSkipSegment] = [],
              speedTitle: NativePlaybackSpeedTitle? = nil, playbackHandoff: PlaybackHandoff? = nil) {
        playbackError = nil
        guard MediaAddress.valid(channel.url), let url = URL(string: channel.url) else { return }
        playbackGeneration += 1
        resetProviderSkipContext()
        providerSkipGeneration = playbackGeneration
        providerSkipURL = channel.url
        providerSkipData = channel.replay == nil && channel.timeshift == nil
            ? NativeProviderSkipSegment.normalized(providerSkipSegments) : []
        if let replay = channel.replay {
            guard let api=relayAPI else { playbackError="请先登录家庭服务器以播放回放。";return }
            requestedChannel=channel
            do {
                let address=try MediaRelayAddress.resolve(replay.path,server:api.server)
                guard replay.expiresAt > Int64(Date().timeIntervalSince1970*1000) else { throw NativeRequestError.message("回放会话已过期，请重新选择时间。") }
                savePosition();cancelRelay()
                activeRelay=(api,address.ticket);requestedChannel=channel
                beginPlaybackSpeedScope(nil)
                playResolved(channel,address.url)
            } catch { playbackError=error.localizedDescription }
            return
        }
        savePosition()
        cancelRelay()
        statusObservation?.invalidate()
        durationObservation?.invalidate()
        player.pause()
        player.replaceCurrentItem(with: nil)
        resetMediaSelections()
        beginPlaybackSpeedScope(channel.timeshift == nil ? speedTitle : nil)
        requestedChannel = channel
        if channel.headersRequired == true {
            playbackError = "媒体库未保存此来源的私密请求头，请重新加载订阅后播放。"
            return
        }
        if !(channel.headers ?? [:]).isEmpty {
            guard let api=relayAPI else { playbackError="请先登录当前家庭服务器，以适配此来源的播放请求头。";return }
            let generation=relayGeneration
            relayTask=Task { @MainActor in
                do {
                    let result: NativeRelayResponse=try await createRelay(api, NativeRelayRequest(url:channel.url,headers:channel.headers ?? [:]))
                    let address=try MediaRelayAddress.resolve(result.path,server:api.server)
                    guard !Task.isCancelled,relayGeneration==generation else { release(api,address.ticket);return }
                    activeRelay=(api,address.ticket)
                    playResolved(channel,address.url, playbackHandoff: playbackHandoff)
                } catch { if !Task.isCancelled,relayGeneration==generation { playbackError=error.localizedDescription } }
            }
            return
        }
        playResolved(channel,url, playbackHandoff: playbackHandoff)
    }
    private func playResolved(_ channel: TVChannel,_ url: URL, playbackHandoff: PlaybackHandoff? = nil) {
        savePosition()
        player.pause()
        player.replaceCurrentItem(with: nil)
        LocalMediaStager.discard(currentLocalFile)
        currentLocalFile = nil
        localFileName = nil
        clearCaptions()
        statusObservation?.invalidate()
        durationObservation?.invalidate()
        current = channel
        introOutroMarkers = nil
        automaticSkipState = NativeAutomaticSkipState()
        recent.removeAll { $0.url == channel.url }
        var history=channel;history.replay=nil
        recent.insert(history, at: 0)
        recent = Array(recent.prefix(100))
        recentTimes[channel.url] = Date().timeIntervalSince1970 * 1000
        recentTimes = recentTimes.filter { key,_ in recent.contains(where: { $0.url == key }) }

        guard prepareAudioSession() else { return }
        let item = AVPlayerItem(url: url)
        let handoff = channel.timeshift == nil && channel.replay == nil ? playbackHandoff : nil
        preserveIntroGeneration = handoff?.preservesIntro == true ? playbackGeneration : nil
        observe(item, resume: channel.replay == nil && handoff == nil ? positions[channel.url] : nil,
                handoffPosition: handoff?.position,
                sharedOpening: handoff == nil && channel.replay == nil && channel.timeshift == nil ? subscriptionOpening : nil)
        player.replaceCurrentItem(with: item)
        if handoff?.shouldPlay != false { player.playImmediately(atRate: playbackSpeed) }
        activateSystemControls()
        persist()
    }

    /// Disconnecting WebDAV must revoke credentials already handed to the player,
    /// including a pending relay request and any reusable in-memory history.
    /// Only channels originating from this WebDAV root are affected.
    func revokeWebDAV(root: URL) {
        func belongs(_ channel: TVChannel) -> Bool {
            guard channel.group == "WebDAV", let url = URL(string: channel.url) else { return false }
            return NativeWebDAV.contains(url, root: root)
        }
        let revokedURLs = Set(
            ([current, requestedChannel].compactMap { $0 } + recent + channels)
                .filter(belongs).map(\.url)
        )
        let ownsPlayback = current.map(belongs) == true || requestedChannel.map(belongs) == true
        if ownsPlayback {
            playbackGeneration += 1
            resetProviderSkipContext()
            savePosition()
            cancelRelay() // Cancels pending creation and closes an active capability.
            player.pause()
            player.replaceCurrentItem(with: nil)
            resetMediaSelections()
            statusObservation?.invalidate()
            durationObservation?.invalidate()
            statusObservation = nil
            current = nil
            requestedChannel = nil
            introOutroMarkers = nil
            localFileName = nil
            clearCaptions()
            mediaControls?.invalidate()
            playbackError = nil
        }
        // A retry or recent-item selection must not reuse the Basic header.
        recent.removeAll(where: belongs)
        let channelCount = channels.count
        channels.removeAll(where: belongs)
        if channels.count != channelCount { playlistTimeZoneSuggestion = nil }
        recentTimes = recentTimes.filter { key, _ in recent.contains(where: { $0.url == key }) }
        positions = positions.filter { !revokedURLs.contains($0.key) }
        favorites.removeAll(where: { revokedURLs.contains($0) })
        persist()
    }

    func playLocalFile(_ file: URL, name: String) {
        playbackGeneration += 1
        resetProviderSkipContext()
        requestedChannel = nil
        savePosition()
        cancelRelay()
        player.pause()
        player.replaceCurrentItem(with: nil)
        LocalMediaStager.discard(currentLocalFile)
        currentLocalFile = file
        beginPlaybackSpeedScope(nil)
        localFileName = name
        current = nil
        introOutroMarkers = nil
        automaticSkipState = NativeAutomaticSkipState()
        clearCaptions()
        statusObservation?.invalidate()
        durationObservation?.invalidate()
        playbackError = nil
        guard prepareAudioSession() else { return }
        let item = AVPlayerItem(url: file)
        observe(item, resume: nil)
        player.replaceCurrentItem(with: item)
        player.playImmediately(atRate: playbackSpeed)
        activateSystemControls()
        // Local sandbox files are intentionally NOT added to persistent library/history.
    }

    /// Deleting an offline copy must first release its active AVPlayerItem.
    func stopLocalFile(_ file: URL) {
        guard currentLocalFile == file else { return }
        playbackGeneration += 1
        player.pause()
        player.replaceCurrentItem(with: nil)
        resetMediaSelections()
        statusObservation?.invalidate()
        durationObservation?.invalidate()
        currentLocalFile = nil
        localFileName = nil
        clearCaptions()
        playbackError = nil
        mediaControls?.invalidate()
    }

    /// An otherwise-ready VOD may not report a finite duration until later.
    struct HandoffResume {
        let item: ObjectIdentifier
        let generation: Int
        private var position: Double?

        init(item: ObjectIdentifier, generation: Int, position: Double) {
            self.item = item
            self.generation = generation
            self.position = position.isFinite && position >= 0 ? position : nil
        }

        mutating func consume(item: ObjectIdentifier, generation: Int, ready: Bool, duration: Double) -> Double? {
            guard item == self.item, generation == self.generation, ready,
                  duration.isFinite, duration > 0, let position else { return nil }
            self.position = nil
            return position < duration ? position : nil
        }
    }

    private var pendingHandoffResume: HandoffResume?

    private func restoreHandoffPosition(for item: AVPlayerItem, generation: Int) {
        guard generation == playbackGeneration, player.currentItem === item,
              let position = pendingHandoffResume?.consume(item: ObjectIdentifier(item), generation: generation,
                                                           ready: item.status == .readyToPlay,
                                                           duration: item.duration.seconds) else { return }
        player.seek(to: CMTime(seconds: position, preferredTimescale: 600),
                    toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private var pendingSharedOpening: NativePendingSharedOpening?

    private func restoreSharedOpening(for item: AVPlayerItem, generation: Int) {
        guard generation == playbackGeneration, player.currentItem === item,
              let start = pendingSharedOpening?.take(item: ObjectIdentifier(item), generation: generation,
                                                      ready: item.status == .readyToPlay,
                                                      duration: item.duration.seconds,
                                                      currentTime: player.currentTime().seconds) else { return }
        _ = seekPlayback(to: start)
    }

    /// Status callbacks may arrive after another selection, clear or relay cancellation.
    /// Only the currently installed item may change UI state or seek the player.
    private func observe(_ item: AVPlayerItem, resume: Double?, handoffPosition: Double? = nil,
                         sharedOpening: Double? = nil) {
        let generation = playbackGeneration
        pendingHandoffResume = handoffPosition.map { HandoffResume(item: ObjectIdentifier(item), generation: generation, position: $0) }
        pendingSharedOpening = sharedOpening.map {
            NativePendingSharedOpening(item: ObjectIdentifier(item), generation: generation, opening: $0, resume: resume)
        }
        resetMediaSelections()
        statusObservation?.invalidate()
        durationObservation?.invalidate()
        statusObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] observed, _ in
            Task { @MainActor [weak self] in
                guard let self, self.playbackGeneration == generation, self.player.currentItem === observed else { return }
                if observed.status == .failed {
                    self.pendingHandoffResume = nil
                    self.pendingSharedOpening = nil
                    self.endPlaybackSpeedHold()
                    self.playbackError = "播放失败：媒体不可访问或编解码不受支持。可重试或选择其他媒体。"
                    self.updateSystemMetadata()
                } else if observed.status == .readyToPlay {
                    self.playbackError = nil
                    self.updateSystemMetadata()
                    self.refreshIntroOutroMarkers(for: observed)
                    self.discoverAudioTracks(for: observed)
                    self.discoverEmbeddedSubtitles(for: observed)
                    self.restoreHandoffPosition(for: observed, generation: generation)
                    if sharedOpening != nil {
                        self.restoreSharedOpening(for: observed, generation: generation)
                    } else if let start = NativeIntroOutroMarkers.subscriptionOpeningStart(opening: nil,
                            resume: resume, duration: observed.duration.seconds) {
                        self.player.seek(to: CMTime(seconds: start, preferredTimescale: 600))
                    }
                }
            }
        }
        presentationSizeObservation = item.observe(\.presentationSize, options: [.initial, .new]) { [weak self] observed, _ in
            Task { @MainActor [weak self] in
                guard let self, self.player.currentItem === observed else { return }
                let size = observed.presentationSize
                let valid = size.width.isFinite && size.height.isFinite && size.width > 0 && size.height > 0
                let nextSize = valid ? size : .zero
                if self.videoPresentationSize != nextSize { self.videoPresentationSize = nextSize }
            }
        }
        durationObservation = item.observe(\.duration, options: [.initial, .new]) { [weak self] observed, _ in
            Task { @MainActor [weak self] in
                guard let self, self.playbackGeneration == generation, self.player.currentItem === observed else { return }
                self.refreshIntroOutroMarkers(for: observed)
                self.restoreHandoffPosition(for: observed, generation: generation)
                self.restoreSharedOpening(for: observed, generation: generation)
            }
        }
    }

    /// AVPlayerItem may become ready while its duration is still indefinite.
    /// A later KVO duration update restores saved markers for this exact item.
    /// Never let a superseded player item update the current title's controls.
    private func refreshIntroOutroMarkers(for item: AVPlayerItem) {
        guard player.currentItem === item, item.status == .readyToPlay else { return }
        refreshIntroOutroMarkers(duration: item.duration.seconds)
    }

    private func refreshIntroOutroMarkers(duration: Double) {
        guard current?.timeshift == nil, let digest = mediaPreferenceKey() else { introOutroMarkers = nil; return }
        introOutroMarkers = introOutroStore.markers(for: digest, duration: duration)
    }

    /// Markers are only available for a ready, finite remote VOD.
    /// They do not attach to local files, live or replay sessions.
    private func introOutroContext() -> (digest: String, duration: Double, time: Double)? {
        guard let digest = mediaPreferenceKey(),
              let item = player.currentItem, item.status == .readyToPlay,
              let channel = current, channel.replay == nil, channel.timeshift == nil else { return nil }
        let duration = item.duration.seconds
        let time = player.currentTime().seconds
        guard duration.isFinite, duration >= 120, duration < 604_800,
              time.isFinite, time >= 0, time <= duration else { return nil }
        return (digest, duration, time)
    }

    @discardableResult
    func markIntroEnd() -> Bool {
        guard let context = introOutroContext(),
              let markers = (introOutroMarkers ?? NativeIntroOutroMarkers())
                .settingIntro(context.time, duration: context.duration),
              introOutroStore.save(markers, digest: context.digest, duration: context.duration) else { return false }
        introOutroMarkers = markers
        return true
    }

    @discardableResult
    func shareMarkedSubscriptionOpening() -> Bool {
        guard let context = introOutroContext(), let title = playbackSpeedTitle,
              let opening = introOutroMarkers?.introEnd,
              titleOpeningStore.save(NativeIntroOutroMarkers(introEnd: opening),
                                     digest: title.digest, duration: context.duration) else { return false }
        subscriptionOpening = opening
        return true
    }

    func clearSharedSubscriptionOpening() {
        guard let title = playbackSpeedTitle else { return }
        titleOpeningStore.remove(digest: title.digest)
        pendingSharedOpening?.cancel()
        subscriptionOpening = nil
    }

    @discardableResult
    func shareMarkedSubscriptionEnding() -> Bool {
        guard let context = introOutroContext(), let title = playbackSpeedTitle,
              let ending = introOutroMarkers?.outroStart else { return false }
        let distance = context.duration - ending
        guard NativeSharedEndingProgress.boundary(secondsFromEnd: distance, duration: context.duration) != nil,
              titleEndingStore.save(NativeIntroOutroMarkers(outroStart: ending),
                                    digest: title.digest, duration: context.duration) else { return false }
        subscriptionEndingDistance = distance
        sharedEndingProgress.resetObservation()
        return true
    }

    func clearSharedSubscriptionEnding() {
        guard let title = playbackSpeedTitle else { return }
        titleEndingStore.remove(digest: title.digest)
        subscriptionEndingDistance = nil
        sharedEndingProgress.resetObservation()
    }

    private func tickSharedEnding() -> Bool {
        // An explicit per-file outro takes precedence over a series-wide default.
        guard !playbackSeekInFlight, introOutroMarkers?.outroStart == nil, let distance = subscriptionEndingDistance,
              let context = introOutroContext() else {
            sharedEndingProgress.resetObservation()
            return false
        }
        guard let target = sharedEndingProgress.target(secondsFromEnd: distance, duration: context.duration,
                clock: context.time, uptime: ProcessInfo.processInfo.systemUptime,
                rate: player.timeControlStatus == .playing ? Double(player.rate) : 0) else { return false }
        // Allow AVPlayer to reach its natural end and use the existing next-episode policy.
        return seekPlayback(to: target)
    }

    @discardableResult
    func markOutroStart() -> Bool {
        guard let context = introOutroContext(),
              let markers = (introOutroMarkers ?? NativeIntroOutroMarkers())
                .settingOutro(context.time, duration: context.duration),
              introOutroStore.save(markers, digest: context.digest, duration: context.duration) else { return false }
        introOutroMarkers = markers
        return true
    }

    @discardableResult
    func skipMarkedIntro() -> Bool {
        guard let context = introOutroContext(),
              let target = introOutroMarkers?.introTarget(current: context.time, duration: context.duration) else { return false }
        return handleSystemPlaybackCommand(.seek(target))
    }

    @discardableResult
    func skipMarkedOutro() -> Bool {
        guard let context = introOutroContext(),
              let target = introOutroMarkers?.outroTarget(current: context.time, duration: context.duration) else { return false }
        return handleSystemPlaybackCommand(.seek(target))
    }

    func clearIntroOutroMarkers() {
        guard let digest = mediaPreferenceKey() else { return }
        introOutroStore.remove(digest: digest)
        introOutroMarkers = nil
        automaticSkipState = NativeAutomaticSkipState()
    }

    func setAutomaticSkipEnabled(_ enabled: Bool) {
        guard let context = introOutroContext(), var markers = introOutroMarkers else { return }
        markers.automatic = enabled
        guard introOutroStore.save(markers, digest: context.digest, duration: context.duration) else { return }
        introOutroMarkers = markers
        automaticSkipState = NativeAutomaticSkipState()
    }

    private func tickAutomaticSkip() -> Bool {
        guard !playbackSeekInFlight,
              let context = introOutroContext(), let markers = introOutroMarkers,
              let target = automaticSkipState.target(markers: markers, current: context.time,
                  duration: context.duration, playing: player.timeControlStatus == .playing,
                  allowIntro: preserveIntroGeneration != playbackGeneration) else { return false }
        return handleSystemPlaybackCommand(.seek(target))
    }

    func retryPlayback() {
        if let requestedChannel, requestedChannel.replay != nil {
            guard let selection=requestedChannel.replaySelection else {
                playbackError="回放会话不可直接重试，请重新选择回放时间。"
                return
            }
            guard let api=relayAPI else {
                playbackError="请先登录家庭服务器后重试回放。"
                return
            }
            // A closed or expired capability is never reusable. Re-resolve the original
            // user-selected time before installing a new AVPlayerItem.
            cancelRelay()
            let generation=relayGeneration
            relayTask=Task { @MainActor in
                do {
                    let request=NativeReplayRequest(channel:requestedChannel,time:selection.time,
                        stop:selection.stop,timezone:selection.timezone)
                    let fresh=try await resolveReplay(api,request)
                    let address=try MediaRelayAddress.resolve(fresh.path,server:api.server)
                    guard !Task.isCancelled,relayGeneration==generation else {
                        release(api,address.ticket);return
                    }
                    guard fresh.expiresAt > Int64(Date().timeIntervalSince1970*1000) else {
                        release(api,address.ticket)
                        throw NativeRequestError.message("回放会话已过期，请重新选择时间。")
                    }
                    var renewed=requestedChannel
                    renewed.replay=fresh
                    play(renewed)
                } catch {
                    if !Task.isCancelled,relayGeneration==generation { playbackError=error.localizedDescription }
                }
            }
        }
        else if let requestedChannel {
            let segments = providerSkipGeneration == playbackGeneration && providerSkipURL == requestedChannel.url
                ? providerSkipData : []
            if libraryPlaybackGeneration == playbackGeneration {
                playLibraryChannel(requestedChannel)
            } else {
                play(requestedChannel, providerSkipSegments: segments, speedTitle: playbackSpeedTitle)
            }
        }
        else if let file = currentLocalFile, let name = localFileName {
            // Reuse the staged file; playLocalFile would discard it before reopening.
            playbackError = nil
            guard prepareAudioSession() else { return }
            let item = AVPlayerItem(url: file)
            observe(item, resume: nil)
            player.replaceCurrentItem(with: item)
            player.playImmediately(atRate: playbackSpeed)
            localFileName = name
            activateSystemControls()
        }
    }

    private func prepareAudioSession() -> Bool {
        do {
            let audio = AVAudioSession.sharedInstance()
            try audio.setCategory(.playback, mode: .moviePlayback)
            try audio.setActive(true)
            return true
        } catch {
            playbackError = "无法启用媒体音频，请重试播放。"
            return false
        }
    }

    func setPictureInPictureActive(_ active: Bool, appIsBackground: Bool = false) {
        pictureInPictureActive = active
        if !active && appIsBackground { setApplicationBackground(true) }
    }

    func setBackgroundPlaybackEnabled(_ enabled: Bool) {
        backgroundPlaybackEnabled = enabled
        defaults.set(enabled,forKey:backgroundStorageKey)
        player.audiovisualBackgroundPlaybackPolicy = enabled ? .continuesIfPossible : .automatic
        if !enabled && applicationInBackground && !pictureInPictureActive { player.pause() }
        updateSystemMetadata()
    }

    func setApplicationBackground(_ background: Bool) {
        applicationInBackground = background
        if background { suspendPlayback() }
        else { updateSystemMetadata() }
    }

    /// Opt-in background audio and explicit PiP retain the installed item.
    /// Pending requests are invalidated in either case and can never auto-start after suspension.
    func suspendPlayback(force: Bool = false) {
        endPlaybackSpeedHold()
        savePosition()
        relayGeneration = UUID()
        relayTask?.cancel()
        relayTask = nil
        if force || !(pictureInPictureActive || backgroundPlaybackEnabled && applicationInBackground) { player.pause() }
        updateSystemMetadata()
    }

    private func activateSystemControls() {
        if mediaControls == nil { mediaControls = NativeMediaControls() }
        mediaControls?.activate(self)
        updateSystemMetadata()
    }

    private func updateSystemMetadata() {
        guard let item = player.currentItem, item.status != .failed else { mediaControls?.publish(nil);return }
        let snapshot = NativeNowPlayingSnapshot(title:localFileName ?? current?.name ?? "TV-Next 媒体",
            elapsed:player.currentTime().seconds,duration:item.duration.seconds,rate:player.rate,defaultRate:playbackSpeed)
        mediaControls?.publish(snapshot)
    }

    @discardableResult
    func handleSystemPlaybackCommand(_ command: NativePlaybackCommand) -> Bool {
        guard let item = player.currentItem, item.status != .failed else { return false }
        switch command {
        case .play:
            guard item.status == .readyToPlay,
                  !applicationInBackground || backgroundPlaybackEnabled || pictureInPictureActive,
                  prepareAudioSession() else { return false }
            player.playImmediately(atRate:playbackSpeed)
        case .pause:
            player.pause();endPlaybackSpeedHold();savePosition()
        case .toggle:
            return handleSystemPlaybackCommand(player.rate > 0 || player.timeControlStatus == .waitingToPlayAtSpecifiedRate ? .pause : .play)
        case .seek(let value):
            return seekPlayback(to: value)
        case .skip(let interval):
            guard let target = NativePlaybackCommand.boundedSkipTarget(
                current: player.currentTime().seconds, interval: interval, duration: item.duration.seconds
            ) else { return false }
            return handleSystemPlaybackCommand(.seek(target))
        case .rate(let rate):
            let duration=item.duration.seconds
            guard NativePlaybackCommand.acceptsRemoteRate(rate),duration.isFinite,duration>0,duration<604_800 else { return false }
            setPlaybackSpeed(rate)
        }
        updateSystemMetadata()
        return true
    }

    /// Serializes seeks from app controls and both automatic policies. A late
    /// completion cannot release a newer seek or report a skip on another item.
    @discardableResult
    private func seekPlayback(to value: Double, automaticProvider: Bool = false,
                              completed: (@MainActor () -> Void)? = nil) -> Bool {
        guard let item = player.currentItem, item.status != .failed else { return false }
        // A later seek request takes priority over a delayed startup decision,
        // even if the decoder cannot yet fulfill that request.
        pendingSharedOpening?.cancel()
        sharedEndingProgress.resetObservation()
        let duration = item.duration.seconds
        guard value.isFinite, value >= 0, duration.isFinite, duration > 0,
              duration < 604_800, value <= duration else { return false }
        if !automaticProvider && automaticProviderSkipEnabled {
            automaticProviderSkipState.recordExplicitSeek(to: value,
                segments: providerSkipSegments, duration: duration)
        }
        let seekID = UUID()
        playbackSeekID = seekID
        playbackSeekInFlight = true
        player.seek(to: CMTime(seconds: value, preferredTimescale: 600),
                    toleranceBefore: .zero, toleranceAfter: .zero) { [weak self, weak item] finished in
            Task { @MainActor [weak self, weak item] in
                guard let self, self.playbackSeekID == seekID else { return }
                self.playbackSeekInFlight = false
                guard finished, let item, self.player.currentItem === item else { return }
                self.updateSystemMetadata()
                completed?()
            }
        }
        updateSystemMetadata()
        return true
    }

    var captionTranscript: [CaptionCue] {
        guard current?.replay == nil, current?.timeshift == nil else { return [] }
        return captionCues
    }

    func currentCaptionIndex(transcriptID: UUID, generation: Int) -> Int? {
        guard captionTranscriptID == transcriptID, playbackGeneration == generation,
              let item = player.currentItem, item.status == .readyToPlay,
              item.duration.seconds.isFinite, item.duration.seconds > 0 else { return nil }
        return CaptionTranscript.activeIndex(in: captionTranscript, at: player.currentTime().seconds,
                                             offset: captionOffset)
    }

    func seekToCaption(at index: Int, transcriptID: UUID, generation: Int) -> Bool {
        guard captionTranscriptID == transcriptID, captionTranscript.indices.contains(index),
              let duration = player.currentItem?.duration.seconds,
              let target = CaptionTranscript.seekTarget(for: captionCues[index], offset: captionOffset, duration: duration)
              else { return false }
        return seekFromPlaybackText(to: target, generation: generation)
    }

    func seekFromPlaybackText(to position: Double, generation: Int) -> Bool {
        guard playbackGeneration == generation, current?.replay == nil, current?.timeshift == nil,
              let item = player.currentItem, item.status == .readyToPlay,
              position.isFinite, position >= 0,
              item.duration.seconds.isFinite, item.duration.seconds < 604_800,
              position < item.duration.seconds else { return false }
        let time = CMTime(seconds: position, preferredTimescale: 600)
        guard item.seekableTimeRanges.contains(where: {
            CMTimeRangeContainsTime($0.timeRangeValue, time: time)
        }) else { return false }
        return seekPlayback(to: position)
    }

    func setCaptions(_ cues: [CaptionCue]) {
        captionCues = Array(cues.prefix(CaptionTranscript.limit))
        captionTranscriptID = UUID()
        captionOffset = 0
        refreshCaptions()
    }

    func setCaptionOffset(_ value: TimeInterval) {
        guard value.isFinite else { return }
        captionOffset = max(-10, min(10, value))
        refreshCaptions()
    }

    func clearCaptions() {
        if !captionCues.isEmpty { captionTranscriptID = UUID() }
        captionCues = []
        captionOffset = 0
        captionLines = []
    }

    private func refreshCaptions() {
        let now = player.currentTime().seconds
        guard now.isFinite else {
            captionLines = []
            return
        }
        let lines = CaptionParser.activeLines(captionCues, at: now, offset: captionOffset)
        if lines != captionLines { captionLines = lines }
    }

    func savePosition() {
        guard let channel = current, channel.replay == nil,
              let duration = player.currentItem?.duration.seconds, duration.isFinite, duration >= 60 else { return }
        let seconds = player.currentTime().seconds
        guard seconds.isFinite, seconds >= 0 else { return }
        if seconds < 5 || duration - seconds < 15 {
            positions.removeValue(forKey: channel.url)
        } else {
            positions[channel.url] = Double(Int(seconds))
        }
        if positions.count > 250 {
            for key in positions.keys.sorted().prefix(positions.count - 250) {
                positions.removeValue(forKey: key)
            }
        }
        persist()
    }

    func clear() {
        playbackGeneration += 1
        resetProviderSkipContext()
        cancelRelay()
        player.pause()
        player.replaceCurrentItem(with: nil)
        resetMediaSelections()
        LocalMediaStager.discard(currentLocalFile)
        currentLocalFile = nil
        localFileName = nil
        clearCaptions()
        statusObservation?.invalidate()
        durationObservation?.invalidate()
        current = nil
        requestedChannel = nil
        introOutroMarkers = nil
        introOutroStore.clear()
        titleOpeningStore.clear()
        titleEndingStore.clear()
        pictureInPictureActive = false
        mediaControls?.invalidate()
        backgroundPlaybackEnabled = false
        player.audiovisualBackgroundPlaybackPolicy = .automatic
        defaults.removeObject(forKey:backgroundStorageKey)
        playbackError = nil
        channels = []
        playlistGuideSuggestion = nil
        playlistTimeZoneSuggestion = nil
        favorites = []
        recent = []
        recentTimes = [:]
        positions = [:]
        defaults.removeObject(forKey: storageKey)
        audioPreferences = []
        defaults.removeObject(forKey: audioPreferenceStorageKey)
        subtitlePreferences = []
        defaults.removeObject(forKey: subtitlePreferenceStorageKey)
        defaults.removeObject(forKey: playbackSpeedStorageKey)
        beginPlaybackSpeedScope(nil)
    }

    private func restore() {
        guard let data = defaults.data(forKey: storageKey),
              data.count <= 2_000_000,
              let saved = try? JSONDecoder().decode(SavedLibrary.self, from: data),
              saved.version == 1 else { return }
        var seenChannels = Set<String>()
        channels = Array(saved.channels.filter { MediaAddress.valid($0.url) && seenChannels.insert($0.url).inserted }.prefix(1500)).map(\.normalizingChannelNumber)
        var seenFavorites = Set<String>()
        favorites = Array(saved.favorites.filter {
            MediaAddress.valid($0) && seenFavorites.insert($0).inserted
        }.prefix(300))
        var seenRecent = Set<String>()
        recent = Array(saved.recent.filter { MediaAddress.valid($0.url) && seenRecent.insert($0.url).inserted }.prefix(100)).map(\.normalizingChannelNumber)
        recentTimes = (saved.recentTimes ?? [:]).filter { MediaAddress.valid($0.key) && $0.value.isFinite && $0.value >= 0 }
        positions = Dictionary(uniqueKeysWithValues: saved.positions.filter { MediaAddress.valid($0.key) && $0.value.isFinite &&
            $0.value >= 0 && $0.value < 604800 }.sorted { $0.key < $1.key }.prefix(250).map { ($0.key, $0.value) })
    }

    func syncedSnapshot() -> NativeLibrarySnapshot {
        NativeLibrarySnapshot(version:1,channels:channels.map(safeSnapshot),favorites:favorites,
            recent:recent.map { NativeRecent(channel:safeSnapshot($0),openedAt:recentTimes[$0.url] ?? 0) },positions:positions)
    }
    func restoreSnapshot(_ value: NativeLibrarySnapshot) throws {
        guard value.version == 1,value.channels.count<=1500,value.favorites.count<=300,value.recent.count<=100,value.positions.count<=250 else { throw NativeRequestError.message("备份版本或数量无效") }
        libraryPlaybackGeneration = nil
        channels=Array(value.channels.filter { MediaAddress.valid($0.url) }.prefix(1500)).map(\.normalizingChannelNumber)
        playlistGuideSuggestion = nil
        playlistTimeZoneSuggestion = nil
        favorites=Array(value.favorites.filter { MediaAddress.valid($0) }.prefix(300))
        recent=Array(value.recent.filter { MediaAddress.valid($0.channel.url) && $0.openedAt.isFinite && $0.openedAt>=0 }.map(\.channel).prefix(100)).map(\.normalizingChannelNumber)
        recentTimes=Dictionary(value.recent.map { ($0.channel.url,$0.openedAt) },uniquingKeysWith:max)
        positions=value.positions.filter { MediaAddress.valid($0.key) && $0.value.isFinite && $0.value>=0 && $0.value<604800 }
        persist()
    }
    private func safeSnapshot(_ channel: TVChannel) -> TVChannel {
        var result = channel.normalizingChannelNumber
        result.headersRequired = channel.headersRequired == true || !(channel.headers ?? [:]).isEmpty
        result.headers = nil
        result.replay = nil
        result.replaySelection = nil
        result.timeshift = nil
        result.catchup = nil
        return result
    }
    private func persist() {
        let value = SavedLibrary(
            version: 1, channels: channels.map(safeSnapshot), favorites: favorites,
            recent: recent.map(safeSnapshot), positions: positions, recentTimes: recentTimes
        )
        guard let data = try? JSONEncoder().encode(value), data.count <= 2_000_000 else { return }
        defaults.set(data, forKey: storageKey)
    }
}
