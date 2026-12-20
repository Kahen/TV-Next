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

/// A single startup decision, owned by the installed item. An indefinite duration
/// is not a final answer; the status and duration observers can both retry.
struct NativePendingSharedOpening {
    let item: ObjectIdentifier
    let generation: Int
    let opening: Double
    let resume: Double?
    private(set) var finished = false

    init(item: ObjectIdentifier, generation: Int, opening: Double, resume: Double?) {
        self.item = item
        self.generation = generation
        self.opening = opening
        self.resume = resume
    }

    mutating func cancel() { finished = true }

    mutating func take(item: ObjectIdentifier, generation: Int, ready: Bool,
                       duration: Double, currentTime: Double) -> Double? {
        guard !finished, item == self.item, generation == self.generation, ready,
              duration.isFinite, duration > 0, currentTime.isFinite, currentTime >= 0 else { return nil }
        finished = true
        guard let start = NativeIntroOutroMarkers.subscriptionOpeningStart(
                opening: opening, resume: resume, duration: duration), start > currentTime else { return nil }
        return start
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

/// Keep shared endings independent of per-item intro and outro preferences.
struct NativeSharedEndingProgress {
    private struct Sample {
        let clock: Double
        let uptime: TimeInterval
        let marker: Double
    }

    private var previous: Sample?
    private var crossingUptime: TimeInterval?
    private var consumed = false

    static func boundary(secondsFromEnd: Double, duration: Double) -> Double? {
        let marker = duration - secondsFromEnd
        guard secondsFromEnd.isFinite, (5...900).contains(secondsFromEnd),
              NativeIntroOutroMarkers(outroStart: marker).isValid(duration: duration) else { return nil }
        return marker
    }

    mutating func resetObservation() {
        previous = nil
        crossingUptime = nil
    }

    mutating func target(secondsFromEnd: Double, duration: Double, clock: Double,
                         uptime: TimeInterval, rate: Double) -> Double? {
        guard !consumed, rate.isFinite, rate > 0, uptime.isFinite,
              clock.isFinite, clock >= 0, clock < duration - 1,
              let marker = Self.boundary(secondsFromEnd: secondsFromEnd, duration: duration) else {
            resetObservation()
            return nil
        }
        let last = previous
        previous = Sample(clock: clock, uptime: uptime, marker: marker)
        guard let last, last.marker == marker else {
            crossingUptime = nil
            return nil
        }
        let elapsed = uptime - last.uptime
        let advanced = clock - last.clock
        // A periodic observer can fire for a seek before AVPlayerItem posts its time jump.
        // Reject advance faster than the playback clock, with a little sampling tolerance.
        guard elapsed > 0, elapsed <= 3, advanced >= 0, advanced <= elapsed * rate + 0.35 else {
            crossingUptime = nil
            return nil
        }
        guard advanced > 0 else { return nil }
        if last.clock < marker, clock >= marker {
            crossingUptime = uptime
            return nil
        }
        // Confirm continuous playback on a subsequent tick, so a lagging time-jump
        // notification can cancel the candidate before any competing seek is sent.
        guard let crossingUptime, uptime - crossingUptime >= 0.35 else { return nil }
        consumed = true
        return duration - 1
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

    func storedEndingDistance(for digest: String) -> Double? {
        guard Self.validDigest(digest), let entry = records.first(where: { $0.digest == digest }),
              let ending = entry.markers.outroStart else { return nil }
        let distance = entry.duration - ending
        return NativeSharedEndingProgress.boundary(secondsFromEnd: distance, duration: entry.duration) != nil
            ? distance : nil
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
