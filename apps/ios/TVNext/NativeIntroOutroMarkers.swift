import Foundation

/// Explicit, user-created boundaries. No provider inference.
struct NativeIntroOutroMarkers: Codable, Equatable {
    var introEnd: Double?
    var outroStart: Double?
    var automatic: Bool?

    func isValid(duration: Double) -> Bool {
        guard duration.isFinite, duration >= 120, duration < 604_800 else { return false }
        if let introEnd {
            guard introEnd.isFinite, introEnd >= 5,
                  introEnd <= min(600, duration / 2), introEnd <= duration - 5 else { return false }
        }
        if let outroStart {
            guard outroStart.isFinite, outroStart >= duration / 2,
                  outroStart <= duration - 5 else { return false }
        }
        if let introEnd, let outroStart, outroStart - introEnd < 5 { return false }
        return introEnd != nil || outroStart != nil
    }

    /// Evaluate the shared opening against the episode that will actually play.
    static func subscriptionOpeningStart(opening: Double?, resume: Double?, duration: Double) -> Double? {
        let saved: Double? = resume.flatMap { value in
            value.isFinite && value >= 5 && duration.isFinite && duration >= 60 &&
                duration - value >= 15 ? value : nil
        }
        guard let opening, NativeIntroOutroMarkers(introEnd: opening).isValid(duration: duration) else { return saved }
        return max(opening, saved ?? 0)
    }

    func settingIntro(_ time: Double, duration: Double) -> NativeIntroOutroMarkers? {
        let candidate = NativeIntroOutroMarkers(introEnd: time, outroStart: outroStart, automatic: automatic)
        return candidate.isValid(duration: duration) ? candidate : nil
    }

    func settingOutro(_ time: Double, duration: Double) -> NativeIntroOutroMarkers? {
        let candidate = NativeIntroOutroMarkers(introEnd: introEnd, outroStart: time, automatic: automatic)
        return candidate.isValid(duration: duration) ? candidate : nil
    }

    func introTarget(current: Double, duration: Double) -> Double? {
        guard isValid(duration: duration), let introEnd,
              current.isFinite, current >= 0, current < introEnd else { return nil }
        return introEnd
    }

    func outroTarget(current: Double, duration: Double) -> Double? {
        guard isValid(duration: duration), let outroStart,
              current.isFinite, current >= outroStart, current < duration - 1 else { return nil }
        return duration - 1
    }
}

/// At most one intro and one outro seek per playback. Discontinuous position
/// changes are treated as explicit seeking, so rewatching a marked section does
/// not trap the user in an automatic seek loop. Paused playback never seeks.
struct NativeAutomaticSkipState {
    private var introSkipped = false
    private var outroSkipped = false
    private var previousTime: Double?

    mutating func target(markers: NativeIntroOutroMarkers, current: Double,
                         duration: Double, playing: Bool, allowIntro: Bool = true) -> Double? {
        guard markers.automatic == true, markers.isValid(duration: duration),
              current.isFinite, current >= 0, current <= duration else { return nil }
        let previous = previousTime
        previousTime = current
        guard playing else { return nil }
        if let previous, abs(current - previous) > 3 {
            if let intro = markers.introEnd, current < intro { introSkipped = true }
            if let outro = markers.outroStart, current >= outro { outroSkipped = true }
            return nil
        }
        if allowIntro, !introSkipped, let target = markers.introTarget(current: current, duration: duration) {
            introSkipped = true
            return target
        }
        if !outroSkipped, let previous, let outro = markers.outroStart,
           previous < outro, let target = markers.outroTarget(current: current, duration: duration) {
            outroSkipped = true
            return target
        }
        return nil
    }
}

private struct NativeIntroOutroRecord: Codable {
    let digest: String
    let markers: NativeIntroOutroMarkers
    let duration: Double
}

private struct NativeIntroOutroSnapshot: Codable {
    let version: Int
    let records: [NativeIntroOutroRecord]
}

/// A bounded, device-local preference store. Never persists media URLs or headers.
final class NativeIntroOutroMarkerStore {
    static let storageKey = "tv-next-intro-outro-v1"
    private let defaults: UserDefaults
    private let key: String
    private var records: [NativeIntroOutroRecord] = []

    init(defaults: UserDefaults, key: String = NativeIntroOutroMarkerStore.storageKey) {
        self.defaults = defaults
        self.key = key
        guard let data = defaults.data(forKey: key), data.count <= 64_000,
              let snapshot = try? JSONDecoder().decode(NativeIntroOutroSnapshot.self, from: data),
              snapshot.version == 1 else { return }
        var seen = Set<String>()
        records = Array(snapshot.records.reversed().filter { entry in
            Self.validDigest(entry.digest) && entry.markers.isValid(duration: entry.duration)
                && seen.insert(entry.digest).inserted
        }.prefix(100).reversed())
    }

    private static func validDigest(_ digest: String) -> Bool {
        digest.count == 64 && digest.utf8.allSatisfy {
            (48...57).contains($0) || (97...102).contains($0)
        }
    }

    func markers(for digest: String, duration: Double) -> NativeIntroOutroMarkers? {
        guard Self.validDigest(digest), let entry = records.first(where: { $0.digest == digest }),
              entry.markers.isValid(duration: duration),
              abs(entry.duration - duration) <= max(2, entry.duration * 0.01) else { return nil }
        return entry.markers
    }

    func storedOpening(for digest: String) -> Double? {
        guard Self.validDigest(digest) else { return nil }
        return records.first(where: { $0.digest == digest })?.markers.introEnd
    }

    @discardableResult
    func save(_ markers: NativeIntroOutroMarkers, digest: String, duration: Double) -> Bool {
        guard Self.validDigest(digest), markers.isValid(duration: duration) else { return false }
        let updated = Array((records.filter { $0.digest != digest } + [
            NativeIntroOutroRecord(digest: digest, markers: markers, duration: duration)
        ]).suffix(100))
        let snapshot = NativeIntroOutroSnapshot(version: 1, records: updated)
        guard let data = try? JSONEncoder().encode(snapshot), data.count <= 64_000 else { return false }
        defaults.set(data, forKey: key)
        records = updated
        return true
    }

    func remove(digest: String) {
        records.removeAll { $0.digest == digest }
        write()
    }

    func clear() {
        records = []
        defaults.removeObject(forKey: key)
    }

    private func write() {
        guard let data = try? JSONEncoder().encode(NativeIntroOutroSnapshot(version: 1, records: records)),
              data.count <= 64_000 else { return }
        defaults.set(data, forKey: key)
    }
}
