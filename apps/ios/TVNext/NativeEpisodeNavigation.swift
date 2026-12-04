import Foundation

/// Navigation stays within the selected source line and skips unavailable episodes.
enum NativeEpisodeNavigation {
    static func firstPlayable(_ playable: [Bool]) -> Int? {
        playable.firstIndex(of: true)
    }

    static func replayIndex(_ current: Int?, playable: [Bool]) -> Int? {
        guard let current, playable.indices.contains(current), playable[current] else { return nil }
        return current
    }

    /// A request owns its playback generation even while a relay is still loading.
    static func ownsPlayback(_ requested: Int?, current: Int) -> Bool {
        guard let requested else { return false }
        return requested == current
    }

    /// Line orders vary by provider. Never guess from an offset or an ambiguous label.
    static func matchingEpisode(named title: String, in episodes: [(name: String, playable: Bool)]) -> Int? {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        var match: Int?
        for (index, episode) in episodes.enumerated() where episode.playable {
            guard episode.name.trimmingCharacters(in: .whitespacesAndNewlines) == name else { continue }
            guard match == nil else { return nil }
            match = index
        }
        return match
    }

    static func adjacent(to current: Int?, playable: [Bool], direction: Int, reversed: Bool = false) -> Int? {
        guard direction == -1 || direction == 1, let current,
              playable.indices.contains(current) else { return nil }
        let step = reversed ? -direction : direction
        var candidate = current + step
        while playable.indices.contains(candidate) {
            if playable[candidate] { return candidate }
            candidate += step
        }
        return nil
    }
}
