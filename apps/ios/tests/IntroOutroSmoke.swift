import Foundation

@main struct IntroOutroSmoke {
    static func main() {
        let digest = String(repeating: "a", count: 64)
        let suite = "tvnext-intro-outro-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let storage = NativeIntroOutroMarkerStore(defaults: defaults)
        let empty = NativeIntroOutroMarkers()
        let intro = empty.settingIntro(90, duration: 1200)!
        let both = intro.settingOutro(1100, duration: 1200)!
        precondition(both.introTarget(current: 0, duration: 1200) == 90)
        precondition(both.introTarget(current: 100, duration: 1200) == nil)
        precondition(both.outroTarget(current: 1100, duration: 1200) == 1199)
        precondition(both.outroTarget(current: 1000, duration: 1200) == nil)
        precondition(intro.settingOutro(80, duration: 1200) == nil)
        precondition(empty.settingIntro(.nan, duration: 1200) == nil)
        precondition(empty.settingOutro(1200, duration: 1200) == nil)
        precondition(!both.isValid(duration: .infinity))
        var auto = both
        auto.automatic = true
        var state = NativeAutomaticSkipState()
        precondition(state.target(markers: auto, current: 0, duration: 1200, playing: false) == nil)
        precondition(state.target(markers: auto, current: 1, duration: 1200, playing: true) == 90)
        precondition(state.target(markers: auto, current: 0, duration: 1200, playing: true) == nil)
        state = NativeAutomaticSkipState()
        precondition(state.target(markers: auto, current: 1099, duration: 1200, playing: true) == nil)
        precondition(state.target(markers: auto, current: 1100, duration: 1200, playing: true) == 1199)
        precondition(state.target(markers: auto, current: 1101, duration: 1200, playing: true) == nil)
        state = NativeAutomaticSkipState()
        precondition(state.target(markers: auto, current: 1000, duration: 1200, playing: true) == nil)
        precondition(state.target(markers: auto, current: 1100, duration: 1200, playing: true) == nil)
        state = NativeAutomaticSkipState()
        precondition(state.target(markers: auto, current: 1, duration: 1200, playing: true, allowIntro: false) == nil)
        precondition(state.target(markers: auto, current: 2, duration: 1200, playing: true, allowIntro: false) == nil)
        precondition(state.target(markers: auto, current: 1099, duration: 1200, playing: true, allowIntro: false) == nil)
        precondition(state.target(markers: auto, current: 1100, duration: 1200, playing: true, allowIntro: false) == 1199)
        precondition(storage.save(auto, digest: digest, duration: 1200))
        precondition(NativeIntroOutroMarkerStore(defaults: defaults).markers(for: digest, duration: 1200)?.automatic == true)
        precondition(storage.save(both, digest: digest, duration: 1200))
        precondition(NativeIntroOutroMarkerStore(defaults: defaults).markers(for: digest, duration: 1200) == both)
        precondition(storage.markers(for: digest, duration: 1500) == nil)
        precondition(!storage.save(both, digest: "https://secret.invalid/movie", duration: 1200))
        storage.remove(digest: digest)
        precondition(storage.markers(for: digest, duration: 1200) == nil)
        precondition(storage.save(both, digest: digest, duration: 1200))
        storage.clear()
        precondition(defaults.object(forKey: NativeIntroOutroMarkerStore.storageKey) == nil)
        let shared = NativeIntroOutroMarkerStore(defaults: defaults, key: "test-shared-opening")
        precondition(shared.save(intro, digest: digest, duration: 1200))
        precondition(NativeIntroOutroMarkerStore(defaults: defaults, key: "test-shared-opening").storedOpening(for: digest) == 90)
        precondition(storage.storedOpening(for: digest) == nil)
        precondition(shared.storedOpening(for: "unknown") == nil)
        precondition(NativeIntroOutroMarkers.subscriptionOpeningStart(opening: 90, resume: 150, duration: 400) == 150)
        precondition(NativeIntroOutroMarkers.subscriptionOpeningStart(opening: 90, resume: 60, duration: 400) == 90)
        precondition(NativeIntroOutroMarkers.subscriptionOpeningStart(opening: 90, resume: nil, duration: 130) == nil)
        precondition(NativeIntroOutroMarkers.subscriptionOpeningStart(opening: 30, resume: nil, duration: .infinity) == nil)
        shared.clear()
        precondition(shared.storedOpening(for: digest) == nil)
        let originalItem = NSObject()
        let replacementItem = NSObject()
        let original = ObjectIdentifier(originalItem)
        let replacement = ObjectIdentifier(replacementItem)
        let initial = NativePendingSharedOpening(item: original, generation: 7, opening: 20, resume: 31)
        var pending = initial
        precondition(pending.take(item: original, generation: 7, ready: true, duration: .infinity, currentTime: 0) == nil)
        precondition(pending.take(item: replacement, generation: 7, ready: true, duration: 130, currentTime: 0) == nil)
        precondition(pending.take(item: original, generation: 8, ready: true, duration: 130, currentTime: 0) == nil)
        precondition(pending.take(item: original, generation: 7, ready: false, duration: 130, currentTime: 0) == nil)
        precondition(pending.take(item: original, generation: 7, ready: true, duration: 130, currentTime: 2) == 31)
        precondition(pending.take(item: original, generation: 7, ready: true, duration: 130, currentTime: 2) == nil)
        pending = initial
        precondition(pending.take(item: original, generation: 7, ready: true, duration: .nan, currentTime: 0) == nil)
        pending.cancel()
        precondition(pending.take(item: original, generation: 7, ready: true, duration: 130, currentTime: 3) == nil)
        pending = initial
        precondition(pending.take(item: original, generation: 7, ready: true, duration: 130, currentTime: 45) == nil)
        precondition(pending.finished)
        print("Native manual intro/outro marker bounds and persistence passed")
    }
}
