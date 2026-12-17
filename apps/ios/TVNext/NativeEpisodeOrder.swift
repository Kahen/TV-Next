import Foundation

struct NativeEpisodeOrder: Codable, Equatable {
    var reverseList = false
    var reversePlayback = false
}

/// Device-local and bounded. Store only the existing hashed title identity and the switches.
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
            Self.validDigest($0.digest) && $0.order != NativeEpisodeOrder() && seen.insert($0.digest).inserted
        }.prefix(100).reversed())
    }

    func order(for title: NativePlaybackSpeedTitle?) -> NativeEpisodeOrder {
        guard let title else { return NativeEpisodeOrder() }
        return read().last(where: { $0.digest == title.digest })?.order ?? NativeEpisodeOrder()
    }

    func save(_ order: NativeEpisodeOrder, for title: NativePlaybackSpeedTitle?) {
        guard let title else { return }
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
