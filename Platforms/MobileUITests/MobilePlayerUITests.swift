import XCTest

final class MobilePlayerUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        app = XCUIApplication()
        let env = ProcessInfo.processInfo.environment
        app.launchEnvironment["OPENFUSE_AUTOPLAY"] = "1"
        app.launchEnvironment["OPENFUSE_UI_TEST_WEBDAV_URL"] = env["WEBDAV_FIXTURE_URL"] ?? ""
        app.launchEnvironment["OPENFUSE_UI_TEST_WEBDAV_USER"] = "test"
        app.launchEnvironment["OPENFUSE_UI_TEST_WEBDAV_PASSWORD"] = "test"
        app.launchEnvironment["OPENFUSE_UI_TEST_WEBDAV_NAME"] = "UI测试 WebDAV"
    }

    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
        super.tearDown()
    }

    private func shot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func openSeasonFolder() {
        app.launch()
        // Files tab is selected by the UI-test startup hook.
        let sourceCell = app.staticTexts["UI测试 WebDAV"].firstMatch
        XCTAssertTrue(sourceCell.waitForExistence(timeout: 20), "WebDAV test source not added on Files tab")
        sourceCell.tap()

        let rootFolder = app.staticTexts["深海剧集 (2025)"].firstMatch
        XCTAssertTrue(rootFolder.waitForExistence(timeout: 15))
        rootFolder.tap()
        let seasonFolder = app.staticTexts["Season 01"].firstMatch
        XCTAssertTrue(seasonFolder.waitForExistence(timeout: 15))
        seasonFolder.tap()
        XCTAssertTrue(app.buttons["webdav-hero-play"].waitForExistence(timeout: 25), "Season detail hero did not appear")
    }

    func testLongPressSpeedBoostsAVPlayerAndMPVAndRestoresOnRelease() throws {
        // xcodebuild does not forward arbitrary shell variables to the UI test runner;
        // Scripts/run-ios-long-press-speed.sh writes the local fixture URL to this file.
        let fileURL = (try? String(contentsOfFile: "/tmp/openfuse-long-press-fixture-url", encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let baseURL = ProcessInfo.processInfo.environment["LONG_PRESS_SPEED_FIXTURE_URL"] ?? fileURL
        guard let baseURL, !baseURL.isEmpty else {
            throw XCTSkip("Run Scripts/run-ios-long-press-speed.sh to serve the long-press fixtures")
        }

        for name in ["long-press.mp4", "long-press.mkv"] {
            app.terminate()
            app.launchEnvironment.removeValue(forKey: "OPENFUSE_UI_TEST_WEBDAV_URL")
            app.launchEnvironment["OPENFUSE_TEST_MPV_URL"] = "\(baseURL)/\(name)"
            app.launch()
            XCTAssertTrue(app.buttons["player-close-button"].waitForExistence(timeout: 30), "\(name) player did not open")
            sleep(4)

            try assertLongPressAdvancesFasterAndRestores(at: CGVector(dx: 0.5, dy: 0.32), baseRate: 1)

            // Landscape touches go through MobileLandscapeSwipeLayer rather than the bare video view.
            XCUIDevice.shared.orientation = .landscapeLeft
            sleep(3)
            try assertLongPressAdvancesFasterAndRestores(at: CGVector(dx: 0.5, dy: 0.32), baseRate: 1)
            XCUIDevice.shared.orientation = .portrait
            sleep(2)

            // A custom menu speed must survive a temporary boost.
            let speedButton = app.buttons["倍速"].firstMatch
            XCTAssertTrue(speedButton.waitForExistence(timeout: 5))
            speedButton.tap()
            XCTAssertTrue(app.buttons["track-option-1.25"].waitForExistence(timeout: 5))
            app.buttons["track-option-1.25"].tap()
            app.buttons["完成"].firstMatch.tap()
            usleep(400_000)
            try assertLongPressAdvancesFasterAndRestores(at: CGVector(dx: 0.5, dy: 0.32), baseRate: 1.25)
            speedButton.tap()
            let selected = app.buttons.matching(NSPredicate(format: "identifier == 'track-option-1.25' AND label CONTAINS '已选中'")).firstMatch
            XCTAssertTrue(selected.waitForExistence(timeout: 3), "\(name) did not restore 1.25x base speed")
        }
    }

    private func assertLongPressAdvancesFasterAndRestores(at normalizedOffset: CGVector, baseRate: Double) throws {
        let hud = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier == 'player-long-press-speed'")
        ).firstMatch
        let slider = app.sliders["播放进度"]
        XCTAssertTrue(slider.waitForExistence(timeout: 5))
        XCTAssertFalse(hud.exists)

        let baselineStart = try positionSeconds(slider)
        sleep(3)
        let baselineEnd = try positionSeconds(slider)
        let baselineAdvance = baselineEnd - baselineStart

        app.coordinate(withNormalizedOffset: normalizedOffset).press(forDuration: 3)
        let pressEnd = try positionSeconds(slider)
        let pressAdvance = pressEnd - baselineEnd
        XCTAssertFalse(hud.exists, "Long-press speed HUD stayed visible after release")

        let afterStart = try positionSeconds(slider)
        sleep(3)
        let afterAdvance = try positionSeconds(slider) - afterStart

        XCTAssertGreaterThan(baselineAdvance, baseRate * 2.0, "Baseline playback was not running at \(baseRate)x")
        XCTAssertGreaterThan(pressAdvance, baselineAdvance + baseRate * 1.5, "Long press did not boost playback beyond 1x baseline")
        XCTAssertEqual(afterAdvance, baseRate * 3, accuracy: 1.0, "Playback did not return to base rate after release")
    }

    private func positionSeconds(_ slider: XCUIElement) throws -> Double {
        guard let raw = slider.value as? String, let value = Double(raw) else {
            throw NSError(domain: "MobilePlayerUITests", code: 1, userInfo: [NSLocalizedDescriptionKey: "Missing slider position: \(String(describing: slider.value))"])
        }
        return value
    }

    func testBrowserButtonsPreparationSubtitleFullscreenAndReturn() throws {
        openSeasonFolder()

        // 1. Hero action buttons must have identical, restrained heights.
        let play = app.buttons["webdav-hero-play"]
        let files = app.buttons["webdav-hero-files"]
        XCTAssertLessThanOrEqual(abs(play.frame.height - files.frame.height), 2)
        XCTAssertLessThanOrEqual(play.frame.height, 44)
        XCTAssertLessThanOrEqual(files.frame.height, 44)
        shot("01-browser-balanced-buttons")

        // 2. Open the MP4 episode explicitly via raw files so we test the AVPlayer path.
        app.buttons["webdav-hero-files"].tap()
        let mp4Cell = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "S01E01.mp4")).firstMatch
        XCTAssertTrue(mp4Cell.waitForExistence(timeout: 8))
        mp4Cell.tap()
        if app.staticTexts["正在准备播放…"].waitForExistence(timeout: 0.5) {
            shot("02-play-immediate-preparation")
        }

        let close = app.buttons["player-close-button"]
        XCTAssertTrue(close.waitForExistence(timeout: 30), "Player did not open after tapping Play")
        sleep(1)
        shot("03a-player-portrait-chrome")
        sleep(2)
        let subText = app.staticTexts["player-subtitle-text"]
        XCTAssertTrue(subText.waitForExistence(timeout: 6), "AVPlayer sidecar subtitle text did not appear")
        print("SUBTITLE_FRAME", subText.frame, "SCREEN", app.frame)
        XCTAssertLessThan(subText.frame.maxY, app.frame.height * 0.76, "Subtitle rendered down in bottom black letterbox")
        shot("03-player-portrait-subtitle-in-frame")

        // 4. Subtitle selection sheet checkmarks.
        let subtitleButton = app.buttons["player-subtitle-button"]
        XCTAssertTrue(subtitleButton.waitForExistence(timeout: 5))
        subtitleButton.tap()
        XCTAssertTrue(app.buttons["track-option-none"].waitForExistence(timeout: 5))
        shot("04-subtitle-checkmark-current")
        app.buttons["track-option-none"].tap()
        usleep(300_000)
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier == 'track-option-none' AND label CONTAINS '已选中'")).count == 1)
        shot("05-subtitle-none-checked")
        let otherRows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'track-option-' AND identifier != 'track-option-none'"))
        if otherRows.count > 0 {
            otherRows.element(boundBy: 0).tap()
            usleep(300_000)
            XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier == 'track-option-none' AND label CONTAINS '已选中'")).count == 0)
        }
        app.buttons["完成"].firstMatch.tap()
        usleep(600_000)

        // 5. Fullscreen button enters landscape fullscreen and player stays open.
        XCUIDevice.shared.orientation = .portrait
        let fullscreen = app.buttons["player-fullscreen-button"]
        XCTAssertTrue(fullscreen.waitForExistence(timeout: 5))
        fullscreen.tap()
        usleep(1_200_000)
        shot("06-player-landscape-fullscreen")
        let landscapeValue = app.buttons.matching(NSPredicate(format: "identifier == 'player-fullscreen-button' AND value == 'landscape-fullscreen'")).firstMatch
        XCTAssertTrue(landscapeValue.waitForExistence(timeout: 8), "Fullscreen state flag not set")
        let hasLandscapeWindow = app.windows.allElementsBoundByIndex.contains { $0.frame.width > $0.frame.height }
        XCTAssertTrue(hasLandscapeWindow, "Window did not actually become landscape on fullscreen button")
        sleep(2)
        XCTAssertTrue(app.buttons["player-close-button"].waitForExistence(timeout: 5), "Player closed during fullscreen rotation")
        print("WINDOW_FRAMES", app.windows.allElementsBoundByIndex.map { $0.frame })

        // Landscape subtitle sheet checkmarks still work.
        app.buttons["player-subtitle-button"].tap()
        XCTAssertTrue(app.buttons["track-option-none"].waitForExistence(timeout: 5))
        shot("07-landscape-subtitle-sheet")
        app.buttons["完成"].firstMatch.tap()
        usleep(600_000)

        // 6. Exit fullscreen back to normal and player stays alive.
        let exitButton = app.buttons["player-fullscreen-button"]
        exitButton.tap()
        let normalValue = app.buttons.matching(NSPredicate(format: "identifier == 'player-fullscreen-button' AND value == 'normal'")).firstMatch
        XCTAssertTrue(normalValue.waitForExistence(timeout: 8), "Exit fullscreen flag did not reset")

        // 7. Physical rotation while playing does NOT dismiss player.
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2)
        XCTAssertTrue(app.buttons["player-close-button"].waitForExistence(timeout: 5), "Device rotation dismissed player")
        XCUIDevice.shared.orientation = .portrait
        sleep(1)
        XCTAssertTrue(app.buttons["player-close-button"].waitForExistence(timeout: 5))

        // 8. Close returns to SAME Season 01 directory (raw files view preserved).
        app.buttons["player-close-button"].tap()
        XCTAssertTrue(app.navigationBars["Season 01"].waitForExistence(timeout: 8), "Close jumped away from Season 01")
        XCTAssertTrue(app.buttons["返回影视视图"].waitForExistence(timeout: 5) || app.buttons["webdav-hero-files"].waitForExistence(timeout: 2))
        shot("08-returned-to-same-directory")

        // 9. Reopen MP4 twice and close cleanly.
        for _ in 0..<2 {
            let again = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "S01E01.mp4")).firstMatch
            XCTAssertTrue(again.waitForExistence(timeout: 5))
            again.tap()
            XCTAssertTrue(app.buttons["player-close-button"].waitForExistence(timeout: 20))
            sleep(1)
                app.buttons["player-close-button"].tap()
            XCTAssertTrue(app.navigationBars["Season 01"].waitForExistence(timeout: 8))
            usleep(500_000)
        }

        // Open raw files view and open MKV twice.
        let mkvCell = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "clip-b.mkv")).firstMatch
        if !mkvCell.waitForExistence(timeout: 3) { app.buttons["webdav-hero-files"].tap() }
        XCTAssertTrue(mkvCell.waitForExistence(timeout: 8), "MKV entry not visible in raw file view")
        for iteration in 0..<3 {
            mkvCell.tap()
            let mpvClose = app.buttons["player-close-button"]
            XCTAssertTrue(mpvClose.waitForExistence(timeout: 25), "MKV player failed to open on iteration")
            sleep(2)
            sleep(1)
                if iteration == 0 {
                shot("09-mpv-player-chrome")
                let fsBtn = app.buttons["player-fullscreen-button"]
                                fsBtn.tap()
                usleep(2_500_000)
                XCTAssertTrue(app.windows.allElementsBoundByIndex.contains { $0.frame.width > $0.frame.height } || app.buttons["player-fullscreen-button"].frame.maxY < 220, "MPV fullscreen did not go landscape")
                shot("10-mpv-landscape-fullscreen")
                let exitFs = app.buttons["player-fullscreen-button"]
                                exitFs.tap()
                usleep(1_500_000)
            }
            mpvClose.tap()
            usleep(800_000)
            XCTAssertEqual(app.state, .runningForeground, "App crashed or backgrounded after closing MKV player")
            if !mkvCell.exists {
                // If raw view toggled unexpectedly, fail explicitly.
                XCTFail("Did not stay in raw directory view after closing MKV player")
            }
        }
    }

}

extension MobilePlayerUITests {
    private func posValue() -> Double {
        let slider = app.sliders["播放进度"]
        guard slider.exists, let s = slider.value as? String, let v = Double(s) else { return -999 }
        return v
    }

    private func ensureChrome() {
        if posValue() < -100 {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.3)).tap()
            usleep(600_000)
        }
    }

    private func measureRate(for seconds: TimeInterval) -> Double {
        ensureChrome()
        let t0 = Date().timeIntervalSinceReferenceDate
        let p0 = posValue()
        usleep(UInt32(seconds * 1_000_000))
        let t1 = Date().timeIntervalSinceReferenceDate
        let p1 = posValue()
        return (p1 - p0) / max(0.1, t1 - t0)
    }

    func testLongPressThumbDriftAndChromeAreaRegression() throws {
        let fileURL = (try? String(contentsOfFile: "/tmp/openfuse-long-press-fixture-url", encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let baseURL = fileURL else { throw XCTSkip("Run long-press script to serve fixtures") }

        for name in ["long-press.mp4", "long-press.mkv"] {
            app.terminate()
            app.launchEnvironment.removeValue(forKey: "OPENFUSE_UI_TEST_WEBDAV_URL")
            app.launchEnvironment["OPENFUSE_TEST_MPV_URL"] = "\(baseURL)/\(name)"
            app.launch()
            XCTAssertTrue(app.buttons["player-close-button"].waitForExistence(timeout: 30))
            sleep(4)

            // 1. Plain long press boosts to ~2x and restores ~1x on release.
            let b0 = measureRate(for: 1.5)
            XCTAssertEqual(b0, 1.0, accuracy: 0.25)
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.32)).press(forDuration: 3.0)
            ensureChrome()
            XCTAssertEqual(measureRate(for: 2), 1.0, accuracy: 0.3, "\(name): did not restore 1x after plain long press")

            // 2. Long press with ~20pt thumb drift during initial hold must boost to ~2x.
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: 0.38))
            let t0 = Date().timeIntervalSinceReferenceDate
            let s0 = posValue()
            start.press(forDuration: 0.25, thenDragTo: end, withVelocity: XCUIGestureVelocity(rawValue: 60), thenHoldForDuration: 2.5)
            let s1 = posValue()
            let driftAvgRate = (s1 - s0) / (Date().timeIntervalSinceReferenceDate - t0)
            print("DRIFT-TEST name=\(name) driftAvgRate=\(driftAvgRate)")
            // 0.25s at 1x + 2.5s at 2x => average >1.6x even excluding read overhead.
            XCTAssertGreaterThan(driftAvgRate, 1.4, "\(name): long press with thumb drift did not boost")

            // 3. Long press on chrome title area must boost.
            let titleText = app.staticTexts["WebDAV MKV"].firstMatch
            XCTAssertTrue(titleText.waitForExistence(timeout: 3))
            let tStart = Date().timeIntervalSinceReferenceDate
            let tPos0 = posValue()
            titleText.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 3.0)
            let tAdv = posValue() - tPos0
            let titleAvgRate = tAdv / (Date().timeIntervalSinceReferenceDate - tStart)
            print("CHROME-PRESS-TEST name=\(name) titleAvgRate=\(titleAvgRate)")
            XCTAssertGreaterThan(titleAvgRate, 1.5, "\(name): long press on chrome background area did not boost")
            ensureChrome()
            XCTAssertEqual(measureRate(for: 2), 1.0, accuracy: 0.3, "\(name): did not restore after chrome title long press")

            // 4. Buttons and chrome taps still work normally afterwards.
            app.buttons["暂停"].firstMatch.tap()
            usleep(600_000)
            XCTAssertTrue(app.buttons["播放"].firstMatch.exists)
            app.buttons["播放"].firstMatch.tap()
            usleep(600_000)
            XCTAssertTrue(app.buttons["暂停"].firstMatch.exists)
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.3)).tap()
            usleep(600_000)
            XCTAssertFalse(app.buttons["player-close-button"].exists, "\(name): tap to hide chrome broken")
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.3)).tap()
            usleep(600_000)
            XCTAssertTrue(app.buttons["player-close-button"].exists, "\(name): tap to show chrome broken")
        }
    }
}


extension MobilePlayerUITests {
    private func posNow() -> Double {
        let sl = app.sliders["播放进度"]
        guard sl.exists, let s = sl.value as? String, let v = Double(s) else { return -1 }
        return v
    }

    private func nonBlackFraction() -> Double {
        let img = XCUIScreen.main.screenshot().image
        guard let cg = img.cgImage else { return 0 }
        let w = 120, h = 120
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &buf, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return 0 }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        var lit = 0
        for i in stride(from: 0, to: buf.count, by: 4) {
            if Int(buf[i]) + Int(buf[i+1]) + Int(buf[i+2]) > 60 { lit += 1 }
        }
        return Double(lit) / Double(w * h)
    }

    private func sampleContinuity(_ label: String, seconds: TimeInterval) -> (reloaded: Bool, minPos: Double, startPos: Double, endPos: Double) {
        var reloaded = false
        var prev = posNow()
        let startPos = prev
        var minPos = prev
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if app.staticTexts["正在打开视频…"].exists || app.staticTexts["正在缓冲…"].exists { reloaded = true }
            let p = posNow()
            if p >= 0 {
                if prev >= 0 && p < minPos { minPos = p }
                prev = p
            }
            usleep(200_000)
        }
        return (reloaded, minPos, startPos, prev)
    }

    func testOrientationChangeKeepsPlaybackContinuousWithoutReload() throws {
        let baseURL = (try? String(contentsOfFile: "/tmp/openfuse-rot17-fixture-url", encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        try XCTSkipIf(baseURL.isEmpty)

        for name in ["rot.mp4", "rot.mkv"] {
            app.terminate()
            app.launchEnvironment.removeValue(forKey: "OPENFUSE_UI_TEST_WEBDAV_URL")
            app.launchEnvironment["OPENFUSE_TEST_MPV_URL"] = "\(baseURL)/\(name)"
            app.launch()
            XCTAssertTrue(app.buttons["player-close-button"].waitForExistence(timeout: 30))
            sleep(5)

            // A: fullscreen button portrait -> landscape -> portrait
            let fs = app.buttons["player-fullscreen-button"]
            fs.tap()
            let a1 = sampleContinuity("fs->land", seconds: 3.0)
            print("ROTTEST \(name) btn->land reloaded=\(a1.reloaded) min=\(a1.minPos) start=\(a1.startPos) end=\(a1.endPos)")
            XCTAssertFalse(a1.reloaded, "\(name): reloaded/buffered when entering landscape fullscreen")
            XCTAssertGreaterThan(a1.endPos - a1.startPos, 1.8, "\(name): playback did not advance continuously into landscape")
            XCTAssertGreaterThanOrEqual(a1.minPos, a1.startPos - 0.4, "\(name): position jumped backwards entering landscape")

            let litLand = nonBlackFraction()
            print("ROTTEST \(name) landscape litFraction=\(litLand) winW=\(app.frame.width)")
            shot("rot-\(name)-btn-land")
            XCTAssertGreaterThan(litLand, 0.5, "\(name): video not rendering (black screen) after rotation to landscape")

            app.buttons["player-fullscreen-button"].tap()
            let a2 = sampleContinuity("fs->port", seconds: 3.0)
            print("ROTTEST \(name) btn->port reloaded=\(a2.reloaded) min=\(a2.minPos) start=\(a2.startPos) end=\(a2.endPos)")
            XCTAssertFalse(a2.reloaded, "\(name): reloaded/buffered exiting landscape fullscreen")
            XCTAssertGreaterThan(a2.endPos - a2.startPos, 1.8)
            XCTAssertGreaterThanOrEqual(a2.minPos, a2.startPos - 0.4)
            let litPort = nonBlackFraction()
            print("ROTTEST \(name) portrait litFraction=\(litPort) winW=\(app.frame.width)")
            XCTAssertGreaterThan(litPort, 0.3, "\(name): video not rendering after returning to portrait")

            // B: physical rotation landscapeLeft -> portrait
            XCUIDevice.shared.orientation = .landscapeLeft
            let b1 = sampleContinuity("phys->land", seconds: 3.0)
            print("ROTTEST \(name) phys->land reloaded=\(b1.reloaded) min=\(b1.minPos) start=\(b1.startPos) end=\(b1.endPos)")
            XCTAssertFalse(b1.reloaded, "\(name): reloaded/buffered on physical rotation to landscape")
            XCTAssertGreaterThan(b1.endPos - b1.startPos, 1.8)
            XCTAssertGreaterThanOrEqual(b1.minPos, b1.startPos - 0.4)
            XCTAssertGreaterThan(nonBlackFraction(), 0.5, "\(name): video not rendering on physical landscape")
            shot("rot-\(name)-phys-land")

            XCUIDevice.shared.orientation = .portrait
            let b2 = sampleContinuity("phys->port", seconds: 3.0)
            print("ROTTEST \(name) phys->port reloaded=\(b2.reloaded) min=\(b2.minPos) start=\(b2.startPos) end=\(b2.endPos)")
            XCTAssertFalse(b2.reloaded, "\(name): reloaded/buffered on physical rotation back to portrait")
            XCTAssertGreaterThan(b2.endPos - b2.startPos, 1.8)
            XCTAssertGreaterThanOrEqual(b2.minPos, b2.startPos - 0.4)
            XCTAssertGreaterThan(nonBlackFraction(), 0.3, "\(name): video not rendering after returning to portrait")
            XCUIDevice.shared.orientation = .portrait
        }
    }
}





