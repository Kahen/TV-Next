import UIKit
import XCTest

/// Exercises production views, persistence and navigation; no seeded library or test-only app routes.
@MainActor
final class LibraryUITests: XCTestCase {
    private var app: XCUIApplication!
    private var currentSection = "媒体库"

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        app = XCUIApplication()
        // Exercise large Dynamic Type rather than assuming default text fits.
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityM"]
        app.launch()
        clearLibraryIfNeeded()
    }

    override func tearDown() async throws {
        XCUIDevice.shared.orientation = .portrait
        // Do not synchronously terminate here: on slower iPad simulators
        // XCTest can fail an otherwise passing case if SpringBoard refuses
        // termination while the app is backgrounding. The next setUp()
        // calls launch(), which relaunches the target; explicit
        // terminate/relaunch assertions inside persistence tests remain.
        app = nil
    }

    private func jump(_ name: String) {
        if name == "媒体库" {
            // A dedicated production toolbar action avoids compact iPhone Menu
            // truncation; every test uses this path when clearing local state.
            let shortcut = app.buttons["library-navigation"]
            XCTAssertTrue(shortcut.waitForExistence(timeout: 5))
            shortcut.tap()
            currentSection = name
            return
        }
        let menu = app.buttons["section-navigation"]
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"), object: menu)], timeout: 5), .completed)
        menu.tap()
        let destination = app.buttons[name]
        XCTAssertTrue(destination.waitForExistence(timeout: 5), "Navigation destination did not appear")
        // A SwiftUI popover row can have valid bounds but no accessibility
        // activation point. Anchoring a coordinate to the row still re-queries
        // it during event synthesis, which can produce an infinite touch point.
        func destinationOffset() -> CGVector? {
            guard destination.exists && destination.isEnabled else { return nil }
            let frame = destination.frame
            let viewport = app.frame
            let midpoint = CGPoint(x: frame.midX, y: frame.midY)
            guard !frame.isEmpty, !frame.isInfinite,
                  !viewport.isEmpty, !viewport.isInfinite,
                  midpoint.x.isFinite, midpoint.y.isFinite,
                  viewport.contains(midpoint) else { return nil }
            return CGVector(dx: (midpoint.x - viewport.minX) / viewport.width,
                            dy: (midpoint.y - viewport.minY) / viewport.height)
        }
        let visible = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            destinationOffset() != nil
        }, object: destination)
        let ready = XCTWaiter.wait(for: [visible], timeout: 10)
        XCTAssertEqual(ready, .completed, "Navigation destination has no visible enabled row")
        guard ready == .completed else { return }
        guard let offset = destinationOffset() else {
            XCTFail("Navigation destination disappeared before the tap")
            return
        }
        app.coordinate(withNormalizedOffset: offset).tap()
        let dismissed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: destination)
        XCTAssertEqual(XCTWaiter.wait(for: [dismissed], timeout: 5), .completed, "Navigation menu did not dismiss")
        currentSection = name
    }

    private func reveal(_ element: XCUIElement) {
        // XCTest can throw while evaluating hittability for a SwiftUI child
        // outside the viewport. Check existence and safe geometry first, also
        // inside waits; a hittable-only predicate bypasses that protection.
        func visibleViewport() -> CGRect {
            // AVKit may insert an empty auxiliary window ahead of the main
            // window. Using firstMatch made drag distances zero after playback.
            var bounds = app.frame
            if bounds.isEmpty || bounds.isInfinite {
                bounds = app.windows.allElementsBoundByIndex.map(\.frame)
                    .filter { !$0.isEmpty && !$0.isInfinite }
                    .max { $0.width * $0.height < $1.width * $1.height } ?? .zero
            }
            if bounds.isEmpty || bounds.isInfinite {
                // The test runner shares the simulator's UIKit screen. Keep a
                // nonzero point-space fallback if AX publishes no window frame.
                let screen = UIScreen.main.bounds
                let landscape = XCUIDevice.shared.orientation == .landscapeLeft || XCUIDevice.shared.orientation == .landscapeRight
                bounds = CGRect(x: 0, y: 0,
                    width: landscape ? max(screen.width, screen.height) : min(screen.width, screen.height),
                    height: landscape ? min(screen.width, screen.height) : max(screen.width, screen.height))
            }
            return bounds.insetBy(dx: 8, dy: 90)
        }
        func visible() -> Bool {
            guard element.exists else { return false }
            let frame = element.frame
            let viewport = visibleViewport()
            return !frame.isEmpty && !frame.isInfinite && viewport.contains(frame)
        }
        // A SwiftUI TextField may report an AX activation-point exception when
        // isHittable is queried during a scroll transition. Geometry checks
        // do not request an activation point; actual taps still exercise UI.
        let reachable = NSPredicate { _, _ in visible() }
        if XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: reachable, object: element)], timeout: 3) == .completed { return }
        var resetToSection = false
        var lastFrame: CGRect?
        var consecutiveStalls = 0
        for _ in 0..<12 {
            guard element.exists else {
                lastFrame = nil
                consecutiveStalls = 0
                if !resetToSection { jump(currentSection); resetToSection = true }
                else { app.swipeUp() }
                continue
            }
            let frame = element.frame
            let viewport = visibleViewport()
            guard !viewport.isEmpty else { app.activate(); continue }
            if visible() { return }
            print("Reveal frame=\(frame), viewport=\(viewport)")
            // Short controlled drags avoid oscillating past a control when its
            // layout moves after keyboard dismissal or a validation message.
            let amount: CGFloat
            if !frame.isEmpty && frame.minY < viewport.minY {
                amount = min(viewport.minY - frame.minY + 30, viewport.height * 0.25)
            } else {
                amount = -min(max(30, frame.maxY - viewport.maxY + 30), viewport.height * 0.25)
            }
            // AVKit, seek sliders and hold controls can consume a content drag.
            // If the target geometry is unchanged, retry along the scroll view's
            // margins instead of repeating the same intercepted gesture.
            if let lastFrame, abs(lastFrame.minY - frame.minY) < 1 {
                consecutiveStalls += 1
            } else {
                consecutiveStalls = 0
            }
            lastFrame = frame
            let offset: CGVector
            switch consecutiveStalls % 3 {
            case 1: offset = CGVector(dx: 0.95, dy: amount < 0 ? 0.69 : 0.31)
            case 2: offset = CGVector(dx: 0.05, dy: amount < 0 ? 0.62 : 0.38)
            default: offset = CGVector(dx: 0.5, dy: 0.5)
            }
            let origin = app.coordinate(withNormalizedOffset: offset)
            origin.press(forDuration: 0.05, thenDragTo: origin.withOffset(CGVector(dx: 0, dy: amount)))
        }
        let reached = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: reachable, object: element)], timeout: 2) == .completed
        XCTAssertTrue(reached, "Target was not visible and hittable after bounded scrolling")
    }

    private func enter(_ element: XCUIElement, _ text: String, retryInitialFocus: Bool = false) {
        let clear = app.buttons["clear-" + element.identifier]
        if clear.exists && clear.isEnabled { reveal(clear); clear.tap() }
        reveal(element)
        // The iPad TextEditor AX center can be outside the editable text inset.
        if element.elementType == .textView {
            element.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.12)).tap()
        } else {
            element.tap()
        }
        let keyboard = app.keyboards.firstMatch
        var focused = keyboard.waitForExistence(timeout: retryInitialFocus ? 3 : 10)
        if !focused && retryInitialFocus {
            // The first tap after the WebDAV section jump can land while the
            // iPad navigation popover is dismissing. Recheck and tap once.
            reveal(element)
            element.tap()
            focused = keyboard.waitForExistence(timeout: 7)
        }
        guard focused else {
            XCTFail("Text input did not acquire keyboard focus")
            return
        }
        element.typeText(text)
        let done = app.buttons["收起键盘"]
        if done.exists { done.tap() }
    }

    private func clearLibraryIfNeeded() {
        jump("媒体库")
        let clear = app.buttons["clear-library"]
        if clear.exists {
            reveal(clear)
            clear.tap()
            app.alerts.buttons["删除本地媒体库"].tap()
            // Allow slow iPad alert dismissal after local library deletion.
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: app.alerts.firstMatch)], timeout: 15), .completed)
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: clear)], timeout: 5), .completed)
        }
    }

    func testNativeNavigationMenuExposesSubscriptionCloudAndGuide() {
        let menu = app.buttons["section-navigation"]
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
        menu.tap()
        for label in ["TVBox 订阅", "网盘文件", "直播节目表", "家庭服务器", "弹幕设置"] {
            XCTAssertTrue(app.buttons[label].exists, "Missing native navigation: \(label)")
        }
        app.buttons["TVBox 订阅"].tap()
        XCTAssertTrue(app.staticTexts["TVBox / FongMi 原版订阅"].waitForExistence(timeout: 5))
    }

    private func resetCrossSiteFixture() async throws {
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:8769/fixture/reset"))
        let (_, response) = try await URLSession.shared.data(from: url)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
    }

    private func loadProviderSkipFixture(showPlayer: Bool = true) {
        app.terminate()
        app.launchArguments += ["-tv-next-api-url", "http://127.0.0.1:8769"]
        app.launch()
        jump("TVBox 订阅")
        let editor = app.textViews["订阅配置内容"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        enter(editor, "{\"fixture\":\"provider-skip-fixture\",\"sites\":[]}")
        let load = app.buttons["加载订阅"]
        reveal(load); load.tap()
        let source = app.buttons["Owned skip source"]
        XCTAssertTrue(source.waitForExistence(timeout: 10))
        reveal(source); source.tap()
        let movie = app.buttons["Owned skip movie"]
        XCTAssertTrue(movie.waitForExistence(timeout: 10))
        reveal(movie); movie.tap()
        let first = app.buttons["带来源标记"]
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        reveal(first); first.tap()
        if showPlayer { jump("播放器") }
    }

    func testSubscriptionQualitySelectionKeepsCurrentEpisodeOnUnavailableChoice() {
        loadProviderSkipFixture(showPlayer: false)
        let selected = app.staticTexts["subscription-selected-quality"]
        func expectQuality(_ quality: String) {
            reveal(selected)
            let state = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "站点清晰度：" + quality), object: selected)
            XCTAssertEqual(XCTWaiter.wait(for: [state], timeout: 10), .completed)
        }
        expectQuality("SD")
        let high = app.buttons["subscription-quality-1"]
        reveal(high); high.tap()
        expectQuality("HD")
        let unavailable = app.buttons["subscription-quality-2"]
        reveal(unavailable); unavailable.tap()
        XCTAssertTrue(app.staticTexts["Quality unavailable"].waitForExistence(timeout: 10))
        expectQuality("HD")
        jump("播放器")
        let media = app.staticTexts["current-media"]
        reveal(media)
        XCTAssertTrue(media.label.contains("带来源标记"))
    }

    func testProviderSegmentsCanBeSkippedAndAreClearedForTheNextEpisode() {
        loadProviderSkipFixture()
        let count = app.staticTexts["provider-skip-count"]
        reveal(count)
        XCTAssertTrue(count.waitForExistence(timeout: 10))
        let skip = app.buttons["skip-provider-segment"]
        reveal(skip)
        XCTAssertEqual(skip.label, "跳过来源片头")
        XCTAssertTrue(skip.isEnabled)
        skip.tap()
        let feedback = app.staticTexts["provider-skip-feedback"]
        reveal(feedback)
        XCTAssertTrue(feedback.waitForExistence(timeout: 5))
        XCTAssertEqual(feedback.label, "已跳过来源标记片段。")
        jump("TVBox 订阅")
        let second = app.buttons["无来源标记"]
        reveal(second); second.tap()
        jump("播放器")
        let removed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: count)
        XCTAssertEqual(XCTWaiter.wait(for: [removed], timeout: 5), .completed)
        XCTAssertFalse(skip.exists, "The same media URL in a new episode must not retain old source markers")
    }

    func testProviderAutomaticSkipRequiresExplicitToggleAndResetsForNextEpisode() {
        loadProviderSkipFixture()
        let toggle = app.buttons["automatic-provider-skip"]
        reveal(toggle)
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        XCTAssertEqual(toggle.value as? String, "关闭")
        XCTAssertFalse(app.staticTexts["automatic-provider-skip-feedback"].exists)
        // Tap the production action once and verify that consent took effect,
        // not merely that the control is present.
        toggle.tap()
        let enabled = XCTWaiter.wait(for: [XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == %@", "开启"), object: toggle)], timeout: 5)
        if enabled != .completed {
            let attachment = XCTAttachment(screenshot: app.screenshot())
            attachment.name = "Provider skip consent after tap"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        let consentStatus = app.staticTexts["provider-skip-consent-status"]
        if enabled != .completed {
            print("Provider skip consent diagnostic: status=\(consentStatus.exists ? consentStatus.label : "<setter not observed>")")
        }
        XCTAssertEqual(enabled, .completed, "Automatic skip did not enable after one tap; value=\(String(describing: toggle.value)), UI=\(toggle.debugDescription)")
        XCTAssertTrue(consentStatus.waitForExistence(timeout: 5), "Binding setter did not expose consent result")
        XCTAssertEqual(consentStatus.label, "本次播放已允许自动跳过。")
        let feedback = app.staticTexts["automatic-provider-skip-feedback"]
        XCTAssertTrue(feedback.waitForExistence(timeout: 10))
        reveal(feedback)
        XCTAssertEqual(feedback.label, "已自动跳过 1 个来源片段。")
        // The next episode has the same URL and markers, so it must show a
        // fresh disabled state even though the earlier episode was opted in.
        jump("TVBox 订阅")
        let next = app.buttons["下集也有来源标记"]
        reveal(next)
        next.tap()
        jump("播放器")
        let currentMedia = app.staticTexts["current-media"]
        // Playback displays the series and selected episode, not the API result's name.
        let expectedTitle = "Owned skip movie · 下集也有来源标记"
        let loadedNext = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label CONTAINS %@", expectedTitle),
            object: currentMedia
        )
        XCTAssertEqual(XCTWaiter.wait(for: [loadedNext], timeout: 10), .completed,
                       "Expected the selected episode in the player title: \(expectedTitle)")
        reveal(toggle)
        XCTAssertEqual(toggle.value as? String, "关闭")
        XCTAssertFalse(consentStatus.exists)
        XCTAssertFalse(feedback.exists)
    }

    func testNativeActionCanBeRetriedAgainAfterProviderFailure() async throws {
        try await resetCrossSiteFixture()
        app.terminate()
        app.launchArguments += ["-tv-next-api-url", "http://127.0.0.1:8769"]
        app.launch()
        jump("TVBox 订阅")
        let editor = app.textViews["订阅配置内容"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        enter(editor, "{\"fixture\":\"action-retry-fixture\",\"sites\":[]}")
        let load = app.buttons["加载订阅"]
        reveal(load); load.tap()
        let site = app.buttons["Owned action source"]
        XCTAssertTrue(site.waitForExistence(timeout: 10))
        reveal(site); site.tap()
        let login = app.buttons["Owned login action"]
        XCTAssertTrue(login.waitForExistence(timeout: 10))
        reveal(login); login.tap()

        let retry = app.buttons["retry-subscription-web-action"]
        XCTAssertTrue(retry.waitForExistence(timeout: 10))
        reveal(retry); retry.tap()
        let failure = app.staticTexts["Provider not ready yet"]
        XCTAssertTrue(failure.waitForExistence(timeout: 10))
        XCTAssertTrue(retry.waitForExistence(timeout: 10), "Failed retry should restore the same action")
        reveal(retry)
        let authorize = try XCTUnwrap(URL(string: "http://127.0.0.1:8769/fixture/authorize-action"))
        let (_, response) = try await URLSession.shared.data(from: authorize)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        retry.tap()
        XCTAssertTrue(app.staticTexts["Provider confirmed operation"].waitForExistence(timeout: 10))
        XCTAssertFalse(retry.exists)
        let stateURL = try XCTUnwrap(URL(string: "http://127.0.0.1:8769/fixture/state"))
        let (data, _) = try await URLSession.shared.data(from: stateURL)
        let state = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        XCTAssertEqual((state?["counts"] as? [String: Int])?["action-retry"], 3)
    }

    func testFallbackTriesOnlyTheUniqueLaterEpisodeAfterOptIn() async throws {
        try await resetCrossSiteFixture()
        app.terminate()
        app.launchArguments += ["-tv-next-api-url", "http://127.0.0.1:8769"]
        app.launch()
        jump("TVBox 订阅")
        let editor = app.textViews["订阅配置内容"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        enter(editor, "line-fallback-fixture")
        let load = app.buttons["加载订阅"]
        reveal(load); load.tap()
        let source = app.buttons["Owned fallback site"]
        reveal(source); source.tap()
        let title = app.buttons["Owned fallback title"]
        reveal(title); title.tap()
        let episode = app.buttons["Owned E1"]
        reveal(episode); episode.tap()
        XCTAssertTrue(app.staticTexts["Owned resolver unavailable"].waitForExistence(timeout: 15))
        let stateURL = try XCTUnwrap(URL(string: "http://127.0.0.1:8769/fixture/state"))
        func requestCounts() async throws -> [String: Int] {
            let (data, _) = try await URLSession.shared.data(from: stateURL)
            let state = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            return try XCTUnwrap(state["counts"] as? [String: Int])
        }
        let defaultCounts = try await requestCounts()
        XCTAssertEqual(defaultCounts, ["line-0-episode-0": 1])

        let optIn = app.buttons["subscription-auto-line-fallback"]
        reveal(optIn)
        XCTAssertEqual(optIn.value as? String, "关闭")
        optIn.tap()
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "开启"), object: optIn)
        XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 10), .completed)
        reveal(episode); episode.tap()
        let expected = ["line-0-episode-0": 2, "line-2-episode-1": 1]
        let deadline = Date().addingTimeInterval(15)
        var counts = try await requestCounts()
        while counts != expected && Date() < deadline {
            try await Task.sleep(nanoseconds: 200_000_000)
            counts = try await requestCounts()
        }
        XCTAssertEqual(counts, expected, "Only the unique matching backup should be requested after opt-in")
        let notice = app.staticTexts["subscription-line-fallback-notice"]
        reveal(notice)
        XCTAssertEqual(notice.label, "原线路解析失败，已切换到：Backup")
    }

    func testFindOtherSitesUsesTheOpenTitleAndWaitsForSelection() async throws {
        try await resetCrossSiteFixture()
        app.terminate()
        app.launchArguments += ["-tv-next-api-url", "http://127.0.0.1:8769"]
        app.launch()
        jump("TVBox 订阅")
        let editor = app.textViews["订阅配置内容"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        enter(editor, "alternate-source-fixture")
        let load = app.buttons["加载订阅"]
        reveal(load)
        load.tap()
        let primary = app.buttons["Owned primary site"]
        reveal(primary)
        primary.tap()
        let title = app.buttons["Owned alternate title"]
        reveal(title)
        title.tap()
        let find = app.buttons["subscription-find-alternates"]
        reveal(find)
        find.tap()
        let backup = app.buttons["Owned alternate title · Owned backup site"]
        reveal(backup)
        XCTAssertTrue(app.staticTexts["Owned detail primary"].exists)
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Owned alternate title 2")).firstMatch.exists)
        let stateURL = try XCTUnwrap(URL(string: "http://127.0.0.1:8769/fixture/state"))
        let (data, _) = try await URLSession.shared.data(from: stateURL)
        let state = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(state["queries"] as? [[String: String]], [["siteKey": "backup", "query": "Owned alternate title"]])
        reveal(backup)
        backup.tap()
        XCTAssertTrue(app.staticTexts["Owned detail backup"].waitForExistence(timeout: 15))
        XCTAssertFalse(backup.exists)
    }

    func testCrossSiteSuccessfulEmptySearchHasExplicitFeedback() async throws {
        try await resetCrossSiteFixture()
        app.terminate()
        app.launchArguments += ["-tv-next-api-url", "http://127.0.0.1:8769"]
        app.launch()
        jump("TVBox 订阅")
        let editor = app.textViews["订阅配置内容"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        enter(editor, "{\"sites\":[]}")
        let load = app.buttons["加载订阅"]
        reveal(load)
        load.tap()
        let query = app.textFields["搜索当前站点"]
        XCTAssertTrue(query.waitForExistence(timeout: 10))
        enter(query, "no-results")
        let search = app.buttons["跨站搜索"]
        reveal(search)
        search.tap()
        let empty = app.staticTexts["cross-site-empty-state"]
        XCTAssertTrue(empty.waitForExistence(timeout: 15))
        XCTAssertEqual(empty.label, "未找到匹配结果。")
        XCTAssertFalse(app.buttons["retry-failed-cross-site-search"].exists)
        XCTAssertFalse(app.staticTexts["跨站搜索结果"].exists)
        // A successful subscription reload must clear the old search status.
        reveal(load)
        load.tap()
        let dismissed = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"), object: empty
        )
        XCTAssertEqual(XCTWaiter.wait(for: [dismissed], timeout: 10), .completed)
    }

    func testCrossSiteOversizedTerminalPageShowsPreciseWarning() async throws {
        try await resetCrossSiteFixture()
        app.terminate()
        app.launchArguments += ["-tv-next-api-url", "http://127.0.0.1:8769"]
        app.launch()
        jump("TVBox 订阅")
        let editor = app.textViews["订阅配置内容"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        enter(editor, "{\"sites\":[]}")
        let load = app.buttons["加载订阅"]
        reveal(load)
        load.tap()
        let query = app.textFields["搜索当前站点"]
        XCTAssertTrue(query.waitForExistence(timeout: 10))
        enter(query, "oversized-page")
        let search = app.buttons["跨站搜索"]
        reveal(search)
        search.tap()
        let warning = app.staticTexts["cross-site-warning"]
        XCTAssertTrue(warning.waitForExistence(timeout: 15),
                      "The provider returned 41 items with hasMore=false; clipping must be disclosed")
        XCTAssertEqual(warning.label, "1 个站点单页有效去重结果超过 40 条，仅保留前 40 条。")
        XCTAssertFalse(warning.label.contains("仍有更多结果"))
        XCTAssertFalse(app.buttons["retry-failed-cross-site-search"].exists)
        XCTAssertTrue(app.staticTexts["跨站搜索结果"].exists)
    }

    func testRecoveredRetryClearsStaleClippingWarning() async throws {
        try await resetCrossSiteFixture()
        app.terminate()
        app.launchArguments += ["-tv-next-api-url", "http://127.0.0.1:8769"]
        app.launch()
        jump("TVBox 订阅")
        let editor = app.textViews["订阅配置内容"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        enter(editor, "{\"sites\":[]}")
        let load = app.buttons["加载订阅"]
        reveal(load)
        load.tap()
        let query = app.textFields["搜索当前站点"]
        XCTAssertTrue(query.waitForExistence(timeout: 10))
        enter(query, "retry-warning")
        let search = app.buttons["跨站搜索"]
        reveal(search)
        search.tap()
        let warning = app.staticTexts["cross-site-warning"]
        let retry = app.buttons["retry-failed-cross-site-search"]
        XCTAssertTrue(retry.waitForExistence(timeout: 15))
        XCTAssertTrue(warning.waitForExistence(timeout: 15))
        XCTAssertEqual(warning.label, "1 个站点单页有效去重结果超过 40 条，仅保留前 40 条。")
        reveal(retry)
        retry.tap()
        let dismissed = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"), object: retry
        )
        XCTAssertEqual(XCTWaiter.wait(for: [dismissed], timeout: 15), .completed)
        let warningDismissed = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"), object: warning
        )
        XCTAssertEqual(XCTWaiter.wait(for: [warningDismissed], timeout: 10), .completed,
                       "Recovered provider no longer clips pages; old warning must be cleared")
        let newHit = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "New 0")).firstMatch
        reveal(newHit)
        XCTAssertTrue(newHit.exists)
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Old 0")).firstMatch.exists)
    }

    func testCrossSiteRetryOnlyFailedProviderPreservesOriginalQuery() async throws {
        try await resetCrossSiteFixture()
        // The owned localhost fixture deliberately gives two providers the
        // same display name. Provider B fails once; provider A must never be
        // requested again. B's retry rejects an edited query.
        app.terminate()
        app.launchArguments += ["-tv-next-api-url", "http://127.0.0.1:8769"]
        app.launch()
        jump("TVBox 订阅")
        let retry = app.buttons["retry-failed-cross-site-search"]
        XCTAssertFalse(retry.exists, "Retry must not appear before a failed search")
        let editor = app.textViews["订阅配置内容"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        enter(editor, "{\"sites\":[]}")
        let load = app.buttons["加载订阅"]
        reveal(load)
        load.tap()
        let query = app.textFields["搜索当前站点"]
        XCTAssertTrue(query.waitForExistence(timeout: 10))
        enter(query, "original")
        let search = app.buttons["跨站搜索"]
        reveal(search)
        search.tap()
        let healthy = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "A result")).firstMatch
        XCTAssertTrue(retry.waitForExistence(timeout: 15), "Partial failure must expose retry")
        reveal(healthy)
        XCTAssertTrue(healthy.exists, "Successful site results must survive partial failure")
        // Change the draft after search. The retry must use the captured
        // keyword, not the current TextField content.
        enter(query, "-changed")
        reveal(retry)
        retry.tap()
        let recovered = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "B result")).firstMatch
        let dismissed = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"), object: retry
        )
        XCTAssertEqual(XCTWaiter.wait(for: [dismissed], timeout: 15), .completed,
                       "Retry should disappear after all failed providers recover")
        reveal(recovered)
        XCTAssertTrue(recovered.exists, "Recovered provider result is missing")
        XCTAssertTrue(healthy.exists, "Retry discarded an already successful provider")
        // The raw subscription has a hidden B entry before the eligible B.
        // Provenance must identify the actual searched provider, not the
        // hidden first key match; both eligible providers share "Mirror".
        XCTAssertEqual(recovered.label, "B result · Mirror")
        XCTAssertEqual(healthy.label, "A result · Mirror")
        XCTAssertFalse(app.buttons.matching(
            NSPredicate(format: "label CONTAINS %@", "Hidden Spoof")
        ).firstMatch.exists)
    }

    func testCaptionEncodingIsExplicitAndDoesNotStartImport() {
        jump("本机文件与字幕")
        let mode = app.staticTexts["caption-encoding-mode"]
        reveal(mode)
        XCTAssertEqual(mode.label, "字幕编码：Unicode（默认）")
        let encoding = app.buttons["caption-import-encoding"]
        reveal(encoding)
        XCTAssertEqual(encoding.label, "改用 GB18030（手动）")
        encoding.tap()
        reveal(mode)
        XCTAssertEqual(mode.label, "字幕编码：GB18030（手动）")
        reveal(encoding)
        XCTAssertEqual(encoding.label, "恢复 Unicode（默认）")
        encoding.tap()
        reveal(mode)
        XCTAssertEqual(mode.label, "字幕编码：Unicode（默认）")
        XCTAssertTrue(app.buttons["caption-files-import"].exists)
        XCTAssertFalse(app.staticTexts["caption-import-progress"].exists)
    }

    func testExternalCaptionSizeCanBeChangedAndReset() {
        jump("本机文件与字幕")
        let value = app.staticTexts["external-caption-size-value"]
        let reset = app.buttons["reset-external-caption-size"]
        reveal(value)
        if !value.label.contains("100%") {
            reveal(reset)
            reset.tap()
        }
        reveal(value)
        XCTAssertTrue(value.label.contains("100%"))
        let slider = app.sliders["external-caption-size"]
        reveal(slider)
        slider.adjust(toNormalizedSliderPosition: 0.6)
        reveal(value)
        XCTAssertFalse(value.label.contains("100%"), "The slider did not change caption size")
        reveal(reset)
        reset.tap()
        reveal(value)
        XCTAssertTrue(value.label.contains("100%"))
    }

    func testFolderPickerCanBeDismissedWithoutChangingPlayback() throws {
        jump("本机文件与字幕")
        let entry = app.buttons["local-folder-picker"]
        reveal(entry)
        entry.tap()
        let dismiss = app.buttons["folder-picker-dismiss"]
        XCTAssertTrue(dismiss.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["smb-picker-dismiss"].exists)
        XCTAssertTrue(app.staticTexts["选择本地文件夹"].waitForExistence(timeout: 10))
        // On iPad the remote Files view may invalidate the header button's
        // accessibility activation point. Tap its measured in-window center,
        // then require the real sheet to dismiss; do not simulate the action.
        func dismissOffset() -> CGVector? {
            guard dismiss.exists, dismiss.isEnabled else { return nil }
            let frame = dismiss.frame
            let viewport = app.frame
            let center = CGPoint(x: frame.midX, y: frame.midY)
            guard !frame.isEmpty, !frame.isInfinite, !viewport.isEmpty, !viewport.isInfinite,
                  center.x.isFinite, center.y.isFinite, viewport.contains(center) else { return nil }
            return CGVector(dx: (center.x - viewport.minX) / viewport.width,
                            dy: (center.y - viewport.minY) / viewport.height)
        }
        let rendered = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in dismissOffset() != nil },
                                                 object: dismiss)
        XCTAssertEqual(XCTWaiter.wait(for: [rendered], timeout: 15), .completed)
        let hit = try XCTUnwrap(dismissOffset())
        app.coordinate(withNormalizedOffset: hit).tap()
        let closed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: dismiss)
        XCTAssertEqual(XCTWaiter.wait(for: [closed], timeout: 10), .completed)
        reveal(entry)
        XCTAssertFalse(app.buttons["local-folder-media"].exists)
        XCTAssertTrue(app.staticTexts["current-media"].label.contains("尚未选择媒体"))
    }

    func testFilesSMBImportEntryOpensSystemDocumentPicker() {
        jump("本机文件与字幕")
        let entry = app.buttons["smb-files-import"]
        reveal(entry)
        XCTAssertTrue(entry.isEnabled)
        XCTAssertFalse(app.buttons["cancel-smb-import"].exists, "Idle Files import must not expose cancellation")
        XCTAssertFalse(app.staticTexts["smb-import-progress"].exists)
        XCTAssertTrue(app.staticTexts["current-media"].label.contains("尚未选择媒体"))
        entry.tap()

        // An app-owned sheet hosts the real UIDocumentPickerViewController.
        // The system Files process is not guaranteed to expose its controls
        // through the host app's accessibility tree on CI simulators.
        let dismiss = app.buttons["smb-picker-dismiss"]
        XCTAssertTrue(dismiss.waitForExistence(timeout: 10), "Files import sheet did not open")
        XCTAssertTrue(app.staticTexts["选择本地媒体"].exists)
        // A button may exist in the AX tree while the UIKit document picker
        // obscures it. Require a genuinely hittable app-owned header action.
        let tappable = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "hittable == true"), object: dismiss
        )
        XCTAssertEqual(XCTWaiter.wait(for: [tappable], timeout: 10), .completed,
                       "SMB picker close action is obscured by the system picker")
        dismiss.tap()
        let closed = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"), object: dismiss
        )
        XCTAssertEqual(XCTWaiter.wait(for: [closed], timeout: 10), .completed,
                       "Files picker still visible after tapping Close")
        // Dismissing the system Files sheet can change the underlying scroll
        // viewport and virtualize its SwiftUI children. Re-anchor/reveal through
        // the same bounded production navigation helper used before opening it.
        reveal(entry)
        XCTAssertTrue(entry.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["cancel-smb-import"].exists,
                       "Picker cancellation must not begin a media copy")
        XCTAssertFalse(app.staticTexts["smb-import-progress"].exists)
        XCTAssertTrue(app.staticTexts["current-media"].label.contains("尚未选择媒体"),
                      "Cancelling the Files picker must not start playback")
    }

    func testFilesSubtitleImportEntryStartsIdleAndPreservesPlayback() {
        jump("本机文件与字幕")
        let entry = app.buttons["caption-files-import"]
        reveal(entry)
        XCTAssertTrue(entry.exists)
        XCTAssertTrue(entry.isEnabled)
        XCTAssertFalse(app.buttons["cancel-caption-import"].exists,
                       "No subtitle read may be active before a file is chosen")
        XCTAssertFalse(app.descendants(matching: .any)["caption-import-progress"].exists)
        XCTAssertTrue(app.staticTexts["current-media"].label.contains("尚未选择媒体"))
    }

    func testNativeWebDAVFormRejectsUnsafeURLWithoutNetworking() {
        jump("WebDAV 文件")
        let connect = app.buttons["webdav-connect"]
        reveal(connect)
        XCTAssertTrue(connect.exists)
        XCTAssertFalse(connect.isEnabled)
        enter(app.textFields["webdav-url"], "javascript:alert(1)")
        reveal(connect)
        connect.tap()
        XCTAssertTrue(app.staticTexts["webdav-error"].waitForExistence(timeout: 5))
        let disconnect = app.buttons["webdav-disconnect"]
        reveal(disconnect)
        disconnect.tap()
        XCTAssertFalse(app.staticTexts["webdav-error"].exists)
    }

    func testWebDAVSubtitleSelectionPreservesPriorCaptionOnFailureAndResetsOnReplay() {
        jump("WebDAV 文件")
        enter(app.textFields["webdav-url"], "http://127.0.0.1:8767/captions/")
        let connect = app.buttons["webdav-connect"]
        reveal(connect)
        connect.tap()
        let subtitle = app.buttons["加载字幕：Owned.srt"]
        XCTAssertTrue(subtitle.waitForExistence(timeout: 15))
        XCTAssertFalse(subtitle.isEnabled, "A subtitle cannot be attached before choosing media")

        jump("快速播放")
        enter(app.textFields["manual-url"], "http://127.0.0.1:8765/fixture.mp4")
        reveal(app.buttons["play-url"])
        app.buttons["play-url"].tap()
        jump("WebDAV 文件")
        reveal(subtitle)
        XCTAssertTrue(subtitle.isEnabled)
        // Use the trailing part of the row, not just the icon or filename.
        subtitle.coordinate(withNormalizedOffset: CGVector(dx: 0.82, dy: 0.5)).tap()
        let current = app.staticTexts["webdav-caption-current"]
        let captionError = app.staticTexts["webdav-caption-error"]
        let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "当前字幕：Owned.srt"), object: current)
        let selection = XCTWaiter.wait(for: [selected], timeout: 15)
        XCTAssertEqual(selection, .completed, "Current subtitle: \(current.exists ? current.label : "none"); WebDAV error: \(captionError.exists ? captionError.label : "none")")
        let invalid = app.buttons["加载字幕：Invalid.srt"]
        reveal(invalid)
        invalid.tap()
        XCTAssertTrue(app.staticTexts["webdav-caption-error"].waitForExistence(timeout: 15))
        XCTAssertEqual(current.label, "当前字幕：Owned.srt", "A failed replacement erased the selected subtitle")
        jump("播放器")
        XCTAssertTrue(app.staticTexts["字幕：Owned.srt"].exists, "WebDAV must use the production player's external subtitle controls")
        XCTAssertTrue(app.buttons["移除字幕"].exists)

        jump("快速播放")
        reveal(app.buttons["play-url"])
        app.buttons["play-url"].tap() // Same URL, new playback generation.
        jump("WebDAV 文件")
        let cleared = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            !current.exists && !self.app.staticTexts["webdav-caption-error"].exists
        }, object: current)
        XCTAssertEqual(XCTWaiter.wait(for: [cleared], timeout: 10), .completed)
        reveal(app.buttons["webdav-disconnect"])
        app.buttons["webdav-disconnect"].tap()
        let disconnected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: subtitle)
        XCTAssertEqual(XCTWaiter.wait(for: [disconnected], timeout: 10), .completed)
    }

    func testWebDAVFilterAndRefreshAreConnectionScoped() {
        jump("WebDAV 文件")
        let connect = app.buttons["webdav-connect"]
        reveal(connect)
        XCTAssertFalse(connect.isEnabled)
        XCTAssertFalse(app.buttons["webdav-refresh"].exists)
        XCTAssertFalse(app.textFields["webdav-filter"].exists)
        XCTAssertFalse(app.buttons["webdav-sort"].exists)
        enter(app.textFields["webdav-url"], "javascript:alert(1)")
        reveal(connect)
        connect.tap()
        XCTAssertTrue(app.staticTexts["webdav-error"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["webdav-refresh"].exists)
        reveal(app.buttons["webdav-disconnect"])
        app.buttons["webdav-disconnect"].tap()
        XCTAssertFalse(app.staticTexts["webdav-error"].exists)
    }

    func testWebDAVRefreshAndLocalFilterAgainstOwnedFixture() {
        jump("WebDAV 文件")
        enter(app.textFields["webdav-url"], "http://127.0.0.1:8767/dav/", retryInitialFocus: true)
        let connect = app.buttons["webdav-connect"]
        reveal(connect)
        connect.tap()
        let owned = app.buttons["Owned.mp4"]
        let folder = app.buttons["Folder"]
        XCTAssertTrue(owned.waitForExistence(timeout: 15), "Localhost Depth:1 listing did not load")
        XCTAssertTrue(folder.exists)
        XCTAssertTrue(app.staticTexts["webdav-size-Owned.mp4"].waitForExistence(timeout: 5),
                      "Successful DAV:getcontentlength must appear beside the native file")
        XCTAssertFalse(app.staticTexts["webdav-size-Folder"].exists, "Directories must never display a file size")
        XCTAssertTrue(app.staticTexts["webdav-modified-Owned.mp4"].waitForExistence(timeout: 5),
                      "Valid DAV:getlastmodified must appear beside the native file")
        XCTAssertFalse(app.staticTexts["webdav-modified-Folder"].exists,
                       "Absent DAV:getlastmodified must not produce a fabricated timestamp")
        let sort = app.buttons["webdav-sort"]
        reveal(sort)
        XCTAssertTrue(sort.label.contains("升序"))
        sort.tap()
        XCTAssertTrue(sort.label.contains("降序"), "Native sort button must update its real state")
        let toggle = app.switches["webdav-media-only"]
        reveal(toggle)
        toggle.tap()
        XCTAssertTrue(owned.exists)
        XCTAssertTrue(folder.exists, "Media-only mode must retain navigable folders")
        enter(app.textFields["webdav-filter"], "owned")
        XCTAssertTrue(owned.exists, "Case-insensitive local search lost the matching file")
        XCTAssertFalse(folder.exists, "Search should narrow the visible listing")
        // Draft credentials for another server must not affect this connection.
        // The original anonymous HTTP fixture would reject newly applied Basic auth.
        enter(app.textFields["webdav-url"], "https://unconnected.example/dav/")
        enter(app.textFields["webdav-user"], "unconnected-account")
        let refresh = app.buttons["webdav-refresh"]
        reveal(refresh)
        refresh.tap()
        let finished = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            refresh.exists && refresh.isEnabled
        }, object: refresh)
        XCTAssertEqual(XCTWaiter.wait(for: [finished], timeout: 15), .completed)
        XCTAssertFalse(app.staticTexts["webdav-error"].waitForExistence(timeout: 2),
                       "Editing an unconnected form applied credentials to the active server")
        XCTAssertTrue(owned.waitForExistence(timeout: 15))
        XCTAssertTrue(sort.label.contains("降序"), "Refresh must preserve the local sort selection")
        XCTAssertFalse(folder.exists, "Refreshing the same folder must preserve its local search")
        let disconnect = app.buttons["webdav-disconnect"]
        reveal(disconnect)
        disconnect.tap()
        // SwiftUI removes the connected subtree on its next render pass.
        // Observe the completed disconnect rather than asserting immediately
        // after XCTest's tap returns (which can precede accessibility refresh).
        let disconnected = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            !self.app.textFields["webdav-filter"].exists &&
            !self.app.staticTexts["webdav-modified-Owned.mp4"].exists &&
            !sort.exists && !refresh.exists
        }, object: disconnect)
        XCTAssertEqual(XCTWaiter.wait(for: [disconnected], timeout: 10), .completed,
                       "Disconnect must clear the connected browser, sort, refresh and stale metadata")
        XCTAssertFalse(app.textFields["webdav-filter"].exists)
        XCTAssertFalse(app.staticTexts["webdav-modified-Owned.mp4"].exists,
                       "Disconnect must remove stale file metadata")
        XCTAssertFalse(sort.exists)
        XCTAssertFalse(refresh.exists)
    }

    func testWebDAVBreadcrumbReturnsToRootUsingOwnedFixture() {
        jump("WebDAV 文件")
        enter(app.textFields["webdav-url"], "http://127.0.0.1:8767/dav/")
        let connect = app.buttons["webdav-connect"]
        reveal(connect)
        connect.tap()
        let folder = app.buttons["Folder"]
        XCTAssertTrue(folder.waitForExistence(timeout: 15))
        reveal(folder)
        folder.tap()
        let rootShortcut = app.buttons["webdav-root"]
        XCTAssertTrue(rootShortcut.waitForExistence(timeout: 15), "Nested WebDAV folder has no root breadcrumb")
        reveal(rootShortcut)
        rootShortcut.tap()
        XCTAssertTrue(app.buttons["Owned.mp4"].waitForExistence(timeout: 15), "Root listing did not return")
        XCTAssertFalse(app.buttons["webdav-root"].exists, "Root must not show a redundant ancestor shortcut")
    }

    func testInlineSeekControlsArePresentAndDisabledWithoutMedia() {
        jump("播放器")
        let back = app.buttons["seek-back-15"]
        let forward = app.buttons["seek-forward-15"]
        reveal(back)
        XCTAssertTrue(back.exists)
        XCTAssertTrue(forward.exists)
        XCTAssertFalse(back.isEnabled)
        XCTAssertFalse(forward.isEnabled)
    }

    func testPlaybackDiagnosticsCanExpandAndRefreshWithoutMedia() {
        jump("播放器")
        let diagnostics = app.buttons["playback-diagnostics"]
        reveal(diagnostics)
        diagnostics.tap()
        let state = app.staticTexts["diagnostics-state"]
        XCTAssertTrue(state.waitForExistence(timeout: 5))
        XCTAssertTrue(state.label.contains("尚未选择媒体"))
        let refresh = app.buttons["diagnostics-refresh"]
        reveal(refresh)
        refresh.tap()
        XCTAssertTrue(state.label.contains("尚未选择媒体"))
    }

    func testOfflineDownloadSurvivesRelaunchAndCanBePlayedAndDeleted() {
        jump("离线媒体")
        let previous = app.buttons["offline-delete-Owned Offline"]
        if previous.exists {
            reveal(previous)
            previous.tap()
            XCTAssertTrue(app.alerts["删除离线媒体？"].waitForExistence(timeout: 5))
            app.alerts.buttons["删除离线文件"].tap()
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "exists == false"), object: previous)], timeout: 5), .completed,
                "Confirmed cleanup must remove the previous offline catalog entry")
        }
        enter(app.textFields["offline-url"], "http://127.0.0.1:8765/fixture.mp4")
        enter(app.textFields["offline-name"], "Owned Offline")
        XCTAssertTrue(app.staticTexts["offline-storage-usage"].exists)
        let download = app.buttons["offline-download"]
        reveal(download)
        download.tap()
        let play = app.buttons["offline-play-Owned Offline"]
        XCTAssertTrue(play.waitForExistence(timeout: 30))
        app.terminate()
        app.launch()
        jump("离线媒体")
        reveal(play)
        play.tap()
        jump("播放器")
        let current = app.staticTexts["current-media"]
        reveal(current)
        XCTAssertTrue(current.label.contains("Owned Offline"))
        jump("离线媒体")
        let remove = app.buttons["offline-delete-Owned Offline"]
        reveal(remove)
        remove.tap()
        let confirmation = app.alerts["删除离线媒体？"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5))
        confirmation.buttons["取消"].tap()
        XCTAssertTrue(play.exists, "Cancelling deletion must retain the offline file")
        jump("播放器")
        reveal(current)
        XCTAssertTrue(current.label.contains("Owned Offline"), "Cancellation must not stop active playback")
        jump("离线媒体")
        reveal(remove)
        remove.tap()
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5))
        confirmation.buttons["删除离线文件"].tap()
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"), object: play)], timeout: 5), .completed,
            "Confirmed deletion must remove the offline catalog entry")
        jump("播放器")
        XCTAssertTrue(app.staticTexts["current-media"].label.contains("尚未选择媒体"), "Confirmed deletion must release the active local player item")
    }

    func testManualIntroOutroControlsDoNotMarkWithoutMedia() {
        jump("播放器")
        let intro = app.buttons["mark-intro-end"]
        let outro = app.buttons["mark-outro-start"]
        reveal(intro)
        XCTAssertTrue(intro.exists)
        XCTAssertTrue(outro.exists)
        XCTAssertFalse(intro.isEnabled)
        XCTAssertFalse(outro.isEnabled)
        XCTAssertFalse(app.buttons["skip-marked-intro"].exists)
        XCTAssertFalse(app.buttons["skip-marked-outro"].exists)
    }

    func testBackgroundAudioTogglePersistsAcrossRelaunch() {
        jump("播放器")
        let toggle=app.switches["background-playback-toggle"]
        reveal(toggle)
        func expectValue(_ value: String) {
            let expected=XCTNSPredicateExpectation(predicate:NSPredicate(format:"value == %@",value),object:toggle)
            XCTAssertEqual(XCTWaiter.wait(for:[expected],timeout:5),.completed)
        }
        // AVKit can reflow while the switch is interactable. Preserve one
        // tap and all persistence assertions; avoid an arbitrary stable-frame gate.
        func tapSettledToggle() {
            reveal(toggle)
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                toggle.exists && toggle.isEnabled && toggle.isHittable
            }, object: toggle)
            XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 10), .completed,
                           "Background audio switch never became interactable")
            // SwiftUI can report the accessible row as the switch frame on
            // iPad. Hit the trailing control rather than the row's center.
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        }
        if toggle.value as? String == "1" { tapSettledToggle() }
        expectValue("0")
        tapSettledToggle()
        expectValue("1")
        app.terminate();app.launch();jump("播放器")
        reveal(toggle)
        expectValue("1")
        tapSettledToggle()
        expectValue("0")
    }

    private func importPlaylist(_ text: String) {
        jump("导入播放列表")
        enter(app.textViews["playlist-input"], text)
        let button = app.buttons["import-playlist"]
        reveal(button)
        button.tap()
    }

    private func chooseCollection(_ name: String) {
        let picker = app.buttons["library-collection"]
        reveal(picker)
        picker.tap()
        app.buttons[name].tap()
    }

    func testPlayerSwitchesBetweenTwoLivePlaylistLines() {
        importPlaylist("News,#genre#\nOwned Lines,http://127.0.0.1:8765/fixture.mp4#http://127.0.0.1:8765/fixture.mp4?second\nOwned Other,http://127.0.0.1:8765/fixture.mp4?other\nSports,#genre#\nOwned Sports,http://127.0.0.1:8765/fixture.mp4?sports")
        jump("媒体库")
        let row = app.buttons.matching(identifier: "channel-Owned Lines").firstMatch
        reveal(row)
        row.tap()
        jump("播放器")
        let next = app.buttons["next-live-line"]
        reveal(next)
        let position = app.staticTexts["live-line-position"]
        XCTAssertEqual(position.label, "直播线路 1/2")
        next.tap()
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "直播线路 2/2"), object: position)
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 5), .completed)
        let nextChannel = app.buttons["next-live-channel"]
        reveal(nextChannel)
        nextChannel.tap()
        let current = app.staticTexts["current-media"]
        let moved = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "正在播放：Owned Other"), object: current)
        XCTAssertEqual(XCTWaiter.wait(for: [moved], timeout: 5), .completed)
        let across = app.switches["live-across-groups"]
        let previous = app.buttons["previous-live-channel"]
        func waitForValue(_ value: String) {
            let state = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", value), object: across)
            XCTAssertEqual(XCTWaiter.wait(for: [state], timeout: 5), .completed)
        }
        reveal(across)
        if across.value as? String == "1" {
            across.tap()
        }
        waitForValue("0")
        across.tap()
        waitForValue("1")
        XCTAssertEqual(current.label, "正在播放：Owned Other", "Changing the preference must not change playback")
        reveal(nextChannel)
        nextChannel.tap()
        let crossed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "正在播放：Owned Sports"), object: current)
        XCTAssertEqual(XCTWaiter.wait(for: [crossed], timeout: 5), .completed)
        reveal(previous)
        previous.tap()
        let returned = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "正在播放：Owned Other"), object: current)
        XCTAssertEqual(XCTWaiter.wait(for: [returned], timeout: 5), .completed)
        reveal(across)
        across.tap()
        waitForValue("0")
    }

    func testOfflineTxtLivePlaylistImportsNameAndGroup() {
        importPlaylist("Local News,#genre#\nOwned TXT,https://example.org/live.m3u8")
        jump("媒体库")
        let channel = app.buttons["channel-Owned TXT"]
        reveal(channel)
        let search = app.textFields["library-search"]
        enter(search, "Local News")
        XCTAssertTrue(channel.waitForExistence(timeout: 5))
        enter(search, "Missing group")
        XCTAssertTrue(app.staticTexts["没有匹配的频道，请调整搜索。"].waitForExistence(timeout: 5))
    }

    func testImportSearchTuneFavoritesAndRecentPlayback() {
        importPlaylist("#EXTM3U\n#EXTINF:-1 group-title=\"Owned\" tvg-chno=\"007.2\",Fixture MP4\nhttp://127.0.0.1:8765/fixture.mp4\n#EXTINF:-1,Second\nhttp://127.0.0.1:8765/fixture.m3u8")
        jump("媒体库")
        let channel = app.buttons["channel-Fixture MP4"]
        enter(app.textFields["library-search"], "1")
        XCTAssertTrue(app.buttons["channel-Second"].waitForExistence(timeout: 5))
        let tune = app.buttons["play-library-channel-number"]
        XCTAssertTrue(tune.exists)
        enter(app.textFields["library-search"], "007.2")
        reveal(tune)
        tune.tap()
        let current = app.staticTexts["current-media"]
        jump("播放器")
        reveal(current)
        XCTAssertEqual(current.label, "正在播放：Fixture MP4")
        jump("媒体库")
        reveal(channel)
        app.buttons["favorite-Fixture MP4"].tap()
        chooseCollection("收藏")
        XCTAssertTrue(channel.exists)
        enter(app.textFields["library-search"], "007")
        XCTAssertTrue(app.staticTexts["没有匹配的频道，请调整搜索。"].exists)
        enter(app.textFields["library-search"], "007.2")
        XCTAssertTrue(channel.exists)
        enter(app.textFields["library-search"], "Fixture")
        reveal(channel)
        channel.tap()
        chooseCollection("最近播放")
        XCTAssertTrue(channel.exists)
    }

    func testFavoriteSurvivesRelaunchAndInvalidImportThenClearPersists() {
        importPlaylist("#EXTM3U\n#EXTINF:-1,Fixture MP4\nhttp://127.0.0.1:8765/fixture.mp4")
        jump("媒体库")
        let channel = app.buttons["channel-Fixture MP4"]
        reveal(channel)
        app.buttons["favorite-Fixture MP4"].tap()
        app.terminate()
        app.launch()
        jump("媒体库")
        chooseCollection("收藏")
        reveal(channel)
        XCTAssertEqual(app.buttons["favorite-Fixture MP4"].label, "取消收藏 Fixture MP4")
        importPlaylist("#EXTM3U\nfile:///not-allowed.mp4")
        XCTAssertTrue(app.staticTexts["import-error"].waitForExistence(timeout: 5))
        jump("媒体库")
        reveal(channel)
        XCTAssertTrue(channel.exists, "Invalid import erased the existing library")
        clearLibraryIfNeeded()
        app.terminate()
        app.launch()
        jump("媒体库")
        XCTAssertFalse(channel.exists)
    }

    func testNativeHlsTrackMenusCanForgetRememberedChoicesWithoutStoppingPlayback() {
        jump("快速播放")
        enter(app.textFields["manual-url"], "http://127.0.0.1:8766/master.m3u8")
        reveal(app.buttons["play-url"])
        app.buttons["play-url"].tap()
        jump("播放器")

        let audioMenu = app.buttons["audio-track-menu"]
        XCTAssertTrue(audioMenu.waitForExistence(timeout: 20), "Owned HLS audio tracks did not load")
        reveal(audioMenu)
        audioMenu.tap()
        let secondAudio = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "音轨 2")).firstMatch
        XCTAssertTrue(secondAudio.waitForExistence(timeout: 5))
        secondAudio.tap()
        reveal(audioMenu)
        audioMenu.tap()
        let forgetAudio = app.buttons["forget-audio-track-preference"]
        XCTAssertTrue(forgetAudio.waitForExistence(timeout: 5))
        forgetAudio.tap()

        let subtitleMenu = app.buttons["embedded-subtitle-menu"]
        XCTAssertTrue(subtitleMenu.waitForExistence(timeout: 20), "Owned HLS subtitles did not load")
        reveal(subtitleMenu)
        subtitleMenu.tap()
        let off = app.buttons["关闭内嵌字幕"]
        XCTAssertTrue(off.waitForExistence(timeout: 5))
        off.tap()
        reveal(subtitleMenu)
        subtitleMenu.tap()
        let forgetSubtitle = app.buttons["forget-subtitle-track-preference"]
        XCTAssertTrue(forgetSubtitle.waitForExistence(timeout: 5))
        forgetSubtitle.tap()

        XCTAssertFalse(app.staticTexts["playback-error"].exists,
                       "Forgetting future preferences must not interrupt the installed AVPlayerItem")
        XCTAssertTrue(audioMenu.exists)
        XCTAssertTrue(subtitleMenu.exists)
    }

    func testPictureFitCyclesThroughAllThreeModes() {
        jump("播放器")
        let control = app.buttons["native-picture-fit"]
        reveal(control)
        let initial = control.label
        let sequence = ["画面比例：适应", "画面比例：拉伸", "画面比例：裁切"]
        guard let start = sequence.firstIndex(of: initial) else {
            XCTFail("Unknown initial picture fit: " + initial)
            return
        }
        for step in 1...3 {
            control.tap()
            let label = sequence[(start + step) % sequence.count]
            let updated = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", label), object: control)
            XCTAssertEqual(XCTWaiter.wait(for: [updated], timeout: 5), .completed)
        }
    }

    func testPlaybackErrorRetryFullscreenRotationAndBackgroundReturn() {
        jump("快速播放")
        enter(app.textFields["manual-url"], "file:///not-allowed.mp4")
        reveal(app.buttons["play-url"])
        app.buttons["play-url"].tap()
        XCTAssertTrue(app.staticTexts["quick-play-error"].exists)
        enter(app.textFields["manual-url"], "http://127.0.0.1:8765/missing.mp4")
        reveal(app.buttons["play-url"])
        app.buttons["play-url"].tap()
        jump("播放器")
        let error = app.staticTexts["playback-error"]
        XCTAssertTrue(error.waitForExistence(timeout: 20))
        reveal(app.buttons["retry-playback"])
        app.buttons["retry-playback"].tap()
        XCTAssertTrue(error.waitForExistence(timeout: 20))
        jump("快速播放")
        enter(app.textFields["manual-url"], "http://127.0.0.1:8765/fixture.mp4")
        reveal(app.buttons["play-url"])
        app.buttons["play-url"].tap()
        jump("播放器")
        XCTAssertFalse(error.exists)
        let forward = app.buttons["seek-forward-15"]
        reveal(forward)
        XCTAssertTrue(forward.isEnabled, "A selected player item exposes manual seek controls")
        // Jump back to the top of the player section. A reverse swipe from
        // seek controls can land on AVKit and be consumed instead of scrolling.
        jump("播放器")
        let fullscreen = app.buttons["enter-fullscreen"]
        reveal(fullscreen)
        fullscreen.tap()
        let close = app.buttons["exit-fullscreen"]
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        let hittable = NSPredicate(format: "hittable == true")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: hittable, object: close)], timeout: 5), .completed)
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: hittable, object: close)], timeout: 5), .completed, close.debugDescription)
        close.tap()
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: close)], timeout: 5), .completed)
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(app.buttons["section-navigation"].waitForExistence(timeout: 5))
        jump("播放器")
        XCTAssertTrue(app.staticTexts["current-media"].label.contains("自定义播放地址"))
    }

    func testJSONPreviewAndMalformedInputRecovery() {
        jump("JSON 配置")
        enter(app.textViews["config-input"], "{invalid")
        reveal(app.buttons["inspect-config"])
        app.buttons["inspect-config"].tap()
        XCTAssertTrue(app.staticTexts["config-error"].exists)
        enter(app.textViews["config-input"], "{\"sites\":[{\"key\":\"owned\",\"name\":\"Owned Fixture\",\"type\":1,\"api\":\"https://example.invalid/api\"}]}")
        reveal(app.buttons["inspect-config"])
        app.buttons["inspect-config"].tap()
        XCTAssertFalse(app.staticTexts["config-error"].exists)
        XCTAssertTrue(app.staticTexts["Owned Fixture"].exists)
    }

    func testManualDLNARejectsUnsafeRendererWithoutNetworking() {
        jump("DLNA 投屏")
        let cast = app.buttons["dlna-cast"]
        XCTAssertFalse(cast.isEnabled)
        XCTAssertFalse(app.buttons["dlna-pause"].isEnabled)
        XCTAssertFalse(app.buttons["dlna-resume"].isEnabled)
        XCTAssertFalse(app.buttons["dlna-query-state"].isEnabled)
        XCTAssertFalse(app.buttons["dlna-query-position"].isEnabled)
        XCTAssertFalse(app.buttons["dlna-seek-forward"].isEnabled)
        XCTAssertFalse(app.buttons["dlna-seek-back"].isEnabled)
        XCTAssertFalse(app.buttons["dlna-seek-absolute"].isEnabled)
        enter(app.textFields["dlna-renderer-url"], "http://8.8.8.8:1400/upnp/control")
        enter(app.textFields["dlna-media-url"], "https://media.example/owned.mp4?a=1&b=2")
        reveal(cast)
        XCTAssertFalse(cast.isEnabled, "Public WAN control endpoints must not be contacted")
        XCTAssertFalse(app.buttons["dlna-query-state"].isEnabled)
        XCTAssertFalse(app.buttons["dlna-query-position"].isEnabled)
        XCTAssertFalse(app.buttons["dlna-seek-forward"].isEnabled)
        XCTAssertFalse(app.buttons["dlna-seek-absolute"].isEnabled)
        XCTAssertFalse(app.staticTexts["dlna-status"].exists)
    }

    func testDLNACurrentPlaybackAutofillOnlyForDirectMedia() {
        jump("DLNA 投屏")
        let useCurrent = app.buttons["dlna-use-current"]
        reveal(useCurrent)
        XCTAssertFalse(useCurrent.isEnabled, "No current media must not enable DLNA autofill")
        importPlaylist("#EXTM3U\n#EXTINF:-1,Owned Direct\nhttp://127.0.0.1:8765/fixture.mp4")
        jump("媒体库")
        let owned = app.buttons["channel-Owned Direct"]
        reveal(owned)
        owned.tap()
        // Wait for the selected channel to replace any prior playback context before
        // checking the DLNA autofill. A previous test can leave an active media URL.
        let currentMedia = app.staticTexts["current-media"]
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label CONTAINS %@", "Owned Direct"), object: currentMedia)], timeout: 10), .completed,
            "Selected direct media did not become the current playback context")
        jump("DLNA 投屏")
        reveal(useCurrent)
        XCTAssertTrue(useCurrent.isEnabled, "Direct owned HTTP media should allow DLNA autofill")
        // ScrollView frames can move while AVPlayer updates. Wait for the
        // actual interaction precondition instead of identical frame samples.
        let ready = NSPredicate { _, _ in
            guard useCurrent.exists, useCurrent.isEnabled else { return false }
            let frame = useCurrent.frame
            return !frame.isEmpty && !frame.isInfinite && useCurrent.isHittable
        }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
            predicate: ready, object: useCurrent)], timeout: 10), .completed,
            "DLNA autofill button was not hittable after playback navigation")
        useCurrent.tap()
        // Reveal the field independently after the button tap and wait for
        // SwiftUI to publish the exact new accessibility value.
        let mediaURL = app.textFields["dlna-media-url"]
        reveal(mediaURL)
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == %@", "http://127.0.0.1:8765/fixture.mp4"),
            object: mediaURL)], timeout: 5), .completed,
            "DLNA autofill did not display the selected direct media URL after one tap")
    }

    func testManualDLNACastPauseStopAgainstOwnedLoopbackFixture() {
        jump("DLNA 投屏")
        enter(app.textFields["dlna-renderer-url"], "http://127.0.0.1:8768/upnp/control/AVTransport1")
        enter(app.textFields["dlna-media-url"], "https://media.example/owned.mp4?a=1&b=2")
        enter(app.textFields["dlna-metadata-title"], "Owned Video")
        let cast = app.buttons["dlna-cast"]
        reveal(cast)
        XCTAssertTrue(cast.isEnabled)
        cast.tap()
        let status = app.staticTexts["dlna-status"]
        XCTAssertTrue(status.waitForExistence(timeout: 15), "Owned SOAP SetURI + Play did not complete")
        XCTAssertEqual(status.label, "投屏已开始")
        XCTAssertFalse(app.staticTexts["dlna-error"].exists)
        let position = app.buttons["dlna-query-position"]
        reveal(position)
        XCTAssertTrue(position.isEnabled)
        position.tap()
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", "设备进度：00:00:42 / 00:02:00"), object: status)], timeout: 15), .completed)

        let seekForward = app.buttons["dlna-seek-forward"]
        reveal(seekForward)
        XCTAssertTrue(seekForward.isEnabled)
        seekForward.tap()
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", "已请求跳转至：00:00:57"), object: status)], timeout: 15), .completed)
        reveal(position)
        position.tap()
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", "设备进度：00:00:57 / 00:02:00"), object: status)], timeout: 15), .completed)
        let absoluteButton = app.buttons["dlna-seek-absolute"]
        XCTAssertFalse(absoluteButton.isEnabled)
        let seekField = app.textFields["dlna-seek-time"]
        enter(seekField, "00:01:30")
        XCTAssertEqual(seekField.value as? String, "00:01:30")
        let keyboard = app.keyboards.firstMatch
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"), object: keyboard)], timeout: 10), .completed,
            "Keyboard still obscures the DLNA seek control")
        reveal(absoluteButton)
        let readyToSeek = NSPredicate { _, _ in
            absoluteButton.exists && absoluteButton.isEnabled && absoluteButton.isHittable
        }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
            predicate: readyToSeek, object: absoluteButton)], timeout: 10), .completed,
            "DLNA absolute seek control is not ready")
        absoluteButton.tap()
        let sought = XCTWaiter.wait(for: [XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", "已请求跳转至：00:01:30"), object: status)], timeout: 15)
        let seekError = app.staticTexts["dlna-error"]
        XCTAssertEqual(sought, .completed, seekError.exists ? seekError.label : "Missing DLNA seek confirmation")
        reveal(position)
        position.tap()
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", "设备进度：00:01:30 / 00:02:00"), object: status)], timeout: 15), .completed)
        let query = app.buttons["dlna-query-state"]
        reveal(query)
        XCTAssertTrue(query.isEnabled)
        query.tap()
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", "设备状态：正在播放"), object: status)], timeout: 15), .completed)
        let pause = app.buttons["dlna-pause"]
        reveal(pause)
        XCTAssertTrue(pause.isEnabled)
        pause.tap()
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", "已发送暂停命令"), object: status)], timeout: 15), .completed)
        reveal(query)
        query.tap()
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", "设备状态：已暂停"), object: status)], timeout: 15), .completed)
        let resume = app.buttons["dlna-resume"]
        reveal(resume)
        XCTAssertTrue(resume.isEnabled)
        resume.tap()
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", "已发送继续播放命令"), object: status)], timeout: 15), .completed)
        XCTAssertFalse(resume.isEnabled)
        reveal(query)
        query.tap()
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", "设备状态：正在播放"), object: status)], timeout: 15), .completed)
        let stop = app.buttons["dlna-stop"]
        reveal(stop)
        stop.tap()
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", "已发送停止命令"), object: status)], timeout: 15), .completed)
        XCTAssertFalse(stop.isEnabled)
        reveal(query)
        query.tap()
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", "设备状态：已停止"), object: status)], timeout: 15), .completed)
    }

    func testDLNAFailedReadOnlyQueryKeepsStopButRequiresFreshResumeState() {
        jump("DLNA 投屏")
        enter(app.textFields["dlna-renderer-url"],
              "http://127.0.0.1:8768/upnp/control/AVTransport1/fail-readonly")
        enter(app.textFields["dlna-media-url"], "https://media.example/owned.mp4?a=1&b=2")
        let cast = app.buttons["dlna-cast"]
        reveal(cast)
        XCTAssertTrue(cast.isEnabled)
        cast.tap()
        let status = app.staticTexts["dlna-status"]
        XCTAssertTrue(status.waitForExistence(timeout: 15))
        XCTAssertEqual(status.label, "投屏已开始")
        let pause = app.buttons["dlna-pause"]
        reveal(pause)
        XCTAssertTrue(pause.isEnabled)
        pause.tap()
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", "已发送暂停命令"), object: status)],
            timeout: 15), .completed)
        let resume = app.buttons["dlna-resume"]
        reveal(resume)
        XCTAssertTrue(resume.isEnabled)
        let query = app.buttons["dlna-query-state"]
        reveal(query)
        query.tap()
        let failure = app.staticTexts["dlna-error"]
        reveal(failure)
        XCTAssertTrue(failure.waitForExistence(timeout: 15))
        XCTAssertTrue(failure.label.contains("503"))
        XCTAssertFalse(resume.isEnabled, "Unverified paused state cannot enable Resume")
        let stop = app.buttons["dlna-stop"]
        reveal(stop)
        XCTAssertTrue(stop.isEnabled, "Failed read-only query must not disable Stop")
        XCTAssertTrue(pause.isEnabled, "Failed read-only query must not erase acknowledged cast")
        stop.tap()
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", "已发送停止命令"), object: status)],
            timeout: 15), .completed)
        XCTAssertFalse(stop.isEnabled)
    }

    func testDLNAFailedRelativeAndAbsoluteSeekInvalidateStaleControls() {
        jump("DLNA 投屏")
        enter(app.textFields["dlna-renderer-url"],
              "http://127.0.0.1:8768/upnp/control/AVTransport1/fail-seek")
        enter(app.textFields["dlna-media-url"], "https://media.example/owned.mp4?a=1&b=2")
        let cast = app.buttons["dlna-cast"]
        let stop = app.buttons["dlna-stop"]
        let pause = app.buttons["dlna-pause"]
        let resume = app.buttons["dlna-resume"]
        let status = app.staticTexts["dlna-status"]
        let failure = app.staticTexts["dlna-error"]
        reveal(cast)
        cast.tap()
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", "投屏已开始"), object: status)],
            timeout: 15), .completed)
        XCTAssertTrue(stop.isEnabled)
        let forward = app.buttons["dlna-seek-forward"]
        reveal(forward)
        forward.tap()
        reveal(failure)
        XCTAssertTrue(failure.waitForExistence(timeout: 15))
        XCTAssertTrue(failure.label.contains("503"))
        XCTAssertFalse(stop.isEnabled, "Failed relative Seek must invalidate stale Stop")
        XCTAssertFalse(pause.isEnabled)
        XCTAssertFalse(resume.isEnabled)
        // A new acknowledged cast restores controls; the rejected absolute
        // Seek must invalidate them independently of the relative path.
        reveal(cast)
        cast.tap()
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", "投屏已开始"), object: status)],
            timeout: 15), .completed)
        XCTAssertFalse(failure.exists)
        XCTAssertTrue(stop.isEnabled)
        enter(app.textFields["dlna-seek-time"], "00:01:30")
        let absolute = app.buttons["dlna-seek-absolute"]
        reveal(absolute)
        XCTAssertTrue(absolute.isEnabled)
        absolute.tap()
        reveal(failure)
        XCTAssertTrue(failure.waitForExistence(timeout: 15))
        XCTAssertTrue(failure.label.contains("503"))
        XCTAssertFalse(stop.isEnabled, "Failed absolute Seek must invalidate stale Stop")
        XCTAssertFalse(pause.isEnabled)
        XCTAssertFalse(resume.isEnabled)
        XCTAssertTrue(cast.isEnabled, "User can explicitly start a new session")
    }

    func testDLNANavigatingAwayClearsStaleCastControls() {
        jump("DLNA 投屏")
        enter(app.textFields["dlna-renderer-url"],
              "http://127.0.0.1:8768/upnp/control/AVTransport1")
        enter(app.textFields["dlna-media-url"], "https://media.example/owned.mp4?a=1&b=2")
        let cast = app.buttons["dlna-cast"]
        reveal(cast)
        cast.tap()
        let status = app.staticTexts["dlna-status"]
        XCTAssertTrue(status.waitForExistence(timeout: 15))
        XCTAssertEqual(status.label, "投屏已开始")
        let pause = app.buttons["dlna-pause"]
        reveal(pause)
        XCTAssertTrue(pause.isEnabled)
        pause.tap()
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", "已发送暂停命令"), object: status)],
            timeout: 15), .completed)
        let resume = app.buttons["dlna-resume"]
        reveal(resume)
        XCTAssertTrue(resume.isEnabled)
        jump("DLNA 投屏")
        XCTAssertTrue(app.buttons["dlna-resume"].isEnabled, "Re-selecting DLNA must preserve its current session")
        jump("媒体库")
        jump("DLNA 投屏")
        let stop = app.buttons["dlna-stop"]
        XCTAssertTrue(stop.waitForExistence(timeout: 5))
        XCTAssertFalse(stop.isEnabled, "Navigation must not reuse the previous cast session")
        XCTAssertFalse(app.buttons["dlna-pause"].isEnabled)
        XCTAssertFalse(app.buttons["dlna-resume"].isEnabled)
        XCTAssertFalse(app.staticTexts["dlna-status"].exists)
        XCTAssertFalse(app.staticTexts["dlna-error"].exists)
        // Navigation must never send an implicit Stop to the renderer.
    }

    func testDLNAImportsControlURLFromOwnedDeviceDescription() {
        jump("DLNA 投屏")
        let importButton = app.buttons["dlna-import-description"]
        XCTAssertFalse(importButton.isEnabled)
        let description = app.textFields["dlna-description-url"]
        let source = "http://127.0.0.1:8768/device.xml"
        enter(description, source)
        XCTAssertEqual(description.value as? String, source, "The iPad URL keyboard must preserve the exact entered location")
        reveal(importButton)
        XCTAssertTrue(importButton.isEnabled)
        importButton.tap()
        let imported = app.staticTexts["dlna-imported-control"]
        let failure = app.staticTexts["dlna-error"]
        let completed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            imported.exists || failure.exists
        }, object: app)
        XCTAssertEqual(XCTWaiter.wait(for: [completed], timeout: 15), .completed,
                       "Import neither completed nor displayed a bounded error")
        XCTAssertFalse(failure.exists, "Import failed: \(failure.label)")
        let renderer = app.textFields["dlna-renderer-url"]
        let expected = "http://127.0.0.1:8768/upnp/control/AVTransport1"
        XCTAssertEqual(imported.label, "已导入控制地址：\(expected)")
        let importedName = app.staticTexts["dlna-imported-name"]
        XCTAssertTrue(importedName.waitForExistence(timeout: 5))
        XCTAssertEqual(importedName.label, "设备名称：TV-Next Test Renderer")
        let importedModel = app.staticTexts["dlna-imported-model"]
        XCTAssertTrue(importedModel.waitForExistence(timeout: 5))
        XCTAssertEqual(importedModel.label, "设备型号：TV-Next Test Model 1")
        let importedUDN = app.staticTexts["dlna-imported-udn"]
        XCTAssertTrue(importedUDN.waitForExistence(timeout: 5))
        XCTAssertEqual(importedUDN.label, "设备标识：uuid:tvnext-fixture")
        reveal(renderer)
        XCTAssertEqual(renderer.value as? String, expected,
                       "Native UI did not populate the same-origin AVTransport control URL")
        let query = app.buttons["dlna-query-state"]
        reveal(query)
        XCTAssertTrue(query.isEnabled, "Imported renderer must be accepted by the existing manual controller")
        query.tap()
        XCTAssertTrue(app.staticTexts["dlna-status"].waitForExistence(timeout: 15))
        XCTAssertFalse(app.staticTexts["dlna-error"].exists)
        // Editing the source must not keep displaying identity from the previous device.
        reveal(description)
        description.tap()
        description.typeText("x")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"), object: importedName)], timeout: 5), .completed)
        XCTAssertFalse(importedModel.exists, "Changing the source must clear the prior renderer model")
        XCTAssertFalse(importedUDN.exists, "Changing the source must clear the prior renderer identity")
    }

    func testDLNARejectsForeignDeviceDescriptionWithoutChangingRenderer() {
        jump("DLNA 投屏")
        let importButton = app.buttons["dlna-import-description"]
        enter(app.textFields["dlna-description-url"], "http://127.0.0.1:8768/device-foreign.xml")
        reveal(importButton)
        XCTAssertTrue(importButton.isEnabled)
        importButton.tap()
        XCTAssertTrue(app.staticTexts["dlna-error"].waitForExistence(timeout: 15))
        let renderer = app.textFields["dlna-renderer-url"]
        XCTAssertFalse((renderer.value as? String ?? "").contains("8.8.8.8"),
                       "A foreign description must not change the renderer endpoint")
        XCTAssertFalse(app.buttons["dlna-query-state"].isEnabled)
        XCTAssertFalse(app.staticTexts["dlna-imported-name"].exists)
        XCTAssertFalse(app.staticTexts["dlna-imported-model"].exists)
        XCTAssertFalse(app.staticTexts["dlna-imported-udn"].exists)
    }

}
