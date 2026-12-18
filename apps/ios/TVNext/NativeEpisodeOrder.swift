import CryptoKit
import Foundation

struct NativeEpisodeOrder: Codable, Equatable {
    var reverseList = false
    var reversePlayback = false
    var lastLineDigest: String?
    var lastEpisodeDigest: String?
}

/// A display label is usable only when it uniquely identifies a playable line.
enum NativeSubscriptionLineMemory {
    private static func name(_ line: NativeMediaDetail.Line) -> String? {
        let value = line.name.precomposedStringWithCanonicalMapping
        guard value.utf8.count <= 160,
              !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              value.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        return value
    }

    private static func digest(_ name: String) -> String {
        SHA256.hash(data: Data(("tv-next-subscription-line-v1:" + name).utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    static func rememberedDigest(lines: [NativeMediaDetail.Line], index: Int) -> String? {
        guard (1...64).contains(lines.count), lines.indices.contains(index),
              lines[index].episodes.contains(where: { $0.playable }),
              let label = name(lines[index]),
              lines.lazy.filter({ name($0) == label }).prefix(2).count == 1 else { return nil }
        return digest(label)
    }

    static func restoredLine(lines: [NativeMediaDetail.Line], digest expected: String?) -> Int? {
        guard let expected, (1...64).contains(lines.count) else { return nil }
        guard let index = lines.firstIndex(where: { line in
            name(line).map { digest($0) == expected } == true
        }), rememberedDigest(lines: lines, index: index) == expected else { return nil }
        return index
    }

    private static func episodeName(_ episode: NativeMediaDetail.Episode) -> String? {
        let value = episode.name.precomposedStringWithCanonicalMapping
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.utf8.count <= 160,
              value.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        return value
    }

    private static func episodeDigest(_ name: String, title: NativePlaybackSpeedTitle, line: String) -> String {
        digest("episode-v1:" + title.digest + ":" + line + ":" + name)
    }

    static func rememberedEpisode(episodes: [NativeMediaDetail.Episode], index: Int,
                                  title: NativePlaybackSpeedTitle?, line: String?) -> String? {
        guard let title, let line, episodes.count <= 512, episodes.indices.contains(index),
              episodes[index].playable, let label = episodeName(episodes[index]),
              episodes.lazy.filter({ episodeName($0) == label }).prefix(2).count == 1 else { return nil }
        return episodeDigest(label, title: title, line: line)
    }

    static func restoredEpisode(episodes: [NativeMediaDetail.Episode], title: NativePlaybackSpeedTitle?,
                                line: String?, digest expected: String?) -> Int? {
        guard let title, let line, let expected, episodes.count <= 512 else { return nil }
        guard let index = episodes.firstIndex(where: { episode in
            episode.playable && episodeName(episode).map { episodeDigest($0, title: title, line: line) == expected } == true
        }), rememberedEpisode(episodes: episodes, index: index, title: title, line: line) == expected else { return nil }
        return index
    }
}

/// Device-local and bounded. Stores only hashed title, line and episode identities and the order switches.
struct NativeEpisodeOrderStore {
    static let storageKey = "tv-next-subscription-episode-order-v1"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    private struct Entry: Codable {
        let digest: String
        let order: NativeEpisodeOrder
    }

    private static func validDigest(_ digest: String) -> Bool {
        digest.utf8.count == 64 && digest.utf8.allSatisfy {
            (48...57).contains($0) || (97...102).contains($0)
        }
    }

    private func read() -> [Entry] {
        guard let data = defaults.data(forKey: Self.storageKey), data.count <= 32_000,
              let entries = try? JSONDecoder().decode([Entry].self, from: data) else { return [] }
        var seen = Set<String>()
        return Array(entries.reversed().filter {
            Self.validDigest($0.digest) && ($0.order.lastLineDigest.map(Self.validDigest) ?? true)
                && ($0.order.lastEpisodeDigest.map(Self.validDigest) ?? true)
                && $0.order != NativeEpisodeOrder() && seen.insert($0.digest).inserted
        }.prefix(100).reversed())
    }

    func order(for title: NativePlaybackSpeedTitle?) -> NativeEpisodeOrder {
        guard let title else { return NativeEpisodeOrder() }
        return read().last(where: { $0.digest == title.digest })?.order ?? NativeEpisodeOrder()
    }

    func save(_ order: NativeEpisodeOrder, for title: NativePlaybackSpeedTitle?) {
        guard let title, order.lastLineDigest.map(Self.validDigest) ?? true,
              order.lastEpisodeDigest.map(Self.validDigest) ?? true else { return }
        var entries = read().filter { $0.digest != title.digest }
        if order != NativeEpisodeOrder() {
            entries.append(Entry(digest: title.digest, order: order))
        }
        if entries.isEmpty {
            defaults.removeObject(forKey: Self.storageKey)
        } else if let data = try? JSONEncoder().encode(Array(entries.suffix(100))) {
            defaults.set(data, forKey: Self.storageKey)
        }
    }
}
