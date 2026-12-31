import AppKit
import XCTest

@MainActor
final class PowerlineUITests: XCTestCase {
    private func launch(_ extra: [String] = [], history: String? = nil, servers: [String: String] = [:]) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-UITest"] + extra
        app.launchEnvironment["POWERLINE_TEST_HISTORY"] = history
        app.launchEnvironment.merge(servers) { _, value in value }
        app.launch()
        return app
    }

    func testOverviewBatteryAndHistory() {
        let app = launch()
        XCTAssertTrue(app.buttons["batteryDetails"].waitForExistence(timeout: 8))
        app.buttons["batteryDetails"].click()
        XCTAssertTrue(app.windows["Battery"].waitForExistence(timeout: 3))
        app.typeKey("4", modifierFlags: .command)
        XCTAssertTrue(app.windows["History"].waitForExistence(timeout: 3))
        app.radioButtons["24 hours"].click()
        XCTAssertTrue(app.radioButtons["24 hours"].isSelected || (app.radioButtons["24 hours"].value as? NSNumber)?.boolValue == true)
        app.radioButtons["Adapter"].click()
        app.radioButtons["This Mac"].click()
        app.typeKey("1", modifierFlags: .command)
        XCTAssertTrue(app.windows["Overview"].waitForExistence(timeout: 3))
    }

    func testTemperatureHistory() {
        let app = launch(["-fahrenheit", "YES"])
        let temperatures = app.buttons["temperatureHistory"]
        XCTAssertTrue(temperatures.waitForExistence(timeout: 8))
        temperatures.click()
        XCTAssertTrue(app.windows["History"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["Hottest available CPU sensor"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Fan Speed"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.radioButtons["GPU"].isHittable)
        app.radioButtons["GPU"].click()
        XCTAssertTrue(app.staticTexts["Hottest available GPU sensor"].waitForExistence(timeout: 3))
        app.radioButtons.matching(identifier: "Battery").element(boundBy: 1).click()
        XCTAssertTrue(app.staticTexts["Battery pack temperature"].waitForExistence(timeout: 3))
        app.radioButtons["CPU"].click()
        app.radioButtons["7 days"].click()
        XCTAssertTrue(app.staticTexts["Hottest available CPU sensor"].exists)
    }

    func testFanStartsAndPeakComparison() throws {
        let time = Date.now.timeIntervalSinceReferenceDate - 100
        let speeds = [[0, 0], [1500, 0], [1850, 1640], [5400, 4200], [3800, 4700], [3200, 2900]]
        let records: [[String: Any]] = speeds.enumerated().map { index, pair in
            ["date": time + Double(index * 10), "fanRPM": pair, "cpuCelsius": 57 + index,
             "gpuCelsius": 50 + index, "state": "Charging", "estimates": [], "newSegment": index == 0]
        }
        let data = try JSONSerialization.data(withJSONObject: records)
        let app = launch(["-fahrenheit", "NO", "-AppleLocale", "en_US"], history: String(decoding: data, as: UTF8.self))
        let row = app.buttons["temperatureHistory"]
        XCTAssertTrue(row.waitForExistence(timeout: 6))
        row.click()
        let starts = app.links["2 starts"]
        XCTAssertTrue(starts.waitForExistence(timeout: 4))
        starts.click()
        XCTAssertTrue(app.staticTexts["Observed fan starts"].waitForExistence(timeout: 3))
        app.typeKey(.escape, modifierFlags: [])
        app.links["peakFan1"].click()
        func metric(_ prefix: String) -> XCUIElement {
            app.staticTexts.matching(NSPredicate(format: "value BEGINSWITH %@", prefix)).firstMatch
        }
        XCTAssertTrue(metric("At fan peak, 60.0 °C").waitForExistence(timeout: 3))
        app.radioButtons["GPU"].click()
        XCTAssertTrue(metric("At fan peak, 53.0 °C").waitForExistence(timeout: 3))
        app.links["peakFan2"].click()
        XCTAssertTrue(metric("At fan peak, 54.0 °C").waitForExistence(timeout: 3))
        app.buttons["clearPeak"].click()
        XCTAssertTrue(metric("Current,").waitForExistence(timeout: 3))
    }

    func testSearchAndProcesses() {
        let app = launch(["-AppleInterfaceStyle", "Light"])
        app.typeKey("3", modifierFlags: .command)
        let field = app.textFields["processSearch"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.click()
        field.typeText("Powerline")
        let row = app.outlines.staticTexts["Powerline"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.click()
        let close = app.buttons["Close details"]
        XCTAssertTrue(close.waitForExistence(timeout: 3))
        close.click()
        app.radioButtons["All Processes"].click()
        XCTAssertTrue(field.exists)
    }

    // The real UI only targets instances of /bin/sleep created by
    // this test. Verify every PID in the warning before confirming.
    func testKillAppAndIndividualHelper() throws {
        let name = "Powerline Test Workers"
        var children: [Process] = []
        defer { for child in children where child.isRunning { child.terminate() } }
        for _ in 1...3 {
            let child = Process()
            child.executableURL = URL(filePath: "/bin/sleep")
            child.arguments = ["90"]
            try child.run()
            children.append(child)
        }
        let ids = children.map { String($0.processIdentifier) }
        let app = launch(servers: ["POWERLINE_TEST_WORKERS": ids.joined(separator: ",")])
        app.typeKey("3", modifierFlags: .command)
        let field = app.textFields["processSearch"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.click()
        field.typeText(name)
        let row = app.outlines.staticTexts[name].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 6))
        func openMenu(_ element: XCUIElement, _ label: String) {
            element.rightClick()
            let menu = app.menuItems[label + "…"].firstMatch
            XCTAssertTrue(menu.waitForExistence(timeout: 3))
            menu.click()
            XCTAssertTrue(app.buttons[label].waitForExistence(timeout: 3))
        }
        func warning(_ pid: String) -> XCUIElement {
            app.staticTexts.matching(NSPredicate(format: "value CONTAINS %@ AND value CONTAINS %@", pid, "Unsaved changes")).firstMatch
        }
        openMenu(row, "Kill App")
        for pid in ids { XCTAssertTrue(warning(pid).exists) }
        app.buttons["Cancel"].click()
        XCTAssertTrue(children.allSatisfy { $0.isRunning })
        row.click()
        let worker = app.staticTexts["PID " + ids[1]].firstMatch
        XCTAssertTrue(worker.waitForExistence(timeout: 4))
        openMenu(worker, "Kill Process")
        XCTAssertTrue(warning(ids[1]).exists)
        XCTAssertFalse(warning(ids[0]).exists || warning(ids[2]).exists)
        app.buttons["Kill Process"].click()
        XCTAssertTrue(worker.waitForNonExistence(timeout: 7))
        XCTAssertFalse(children[1].isRunning)
        XCTAssertTrue(children[0].isRunning && children[2].isRunning)
        XCTAssertEqual(children[1].terminationStatus, SIGKILL)
        app.radioButtons["All Processes"].click()
        openMenu(row, "Kill App")
        XCTAssertTrue(warning(ids[0]).exists && warning(ids[2]).exists)
        XCTAssertFalse(warning(ids[1]).exists)
        let shot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        shot.name = "Confirm app group"
        shot.lifetime = .keepAlways
        add(shot)
        app.buttons["Kill App"].click()
        XCTAssertTrue(row.waitForNonExistence(timeout: 7))
        XCTAssertTrue(children.allSatisfy { !$0.isRunning && $0.terminationStatus == SIGKILL })
    }

    func testKillStandaloneProcessInAllProcesses() throws {
        let child = Process()
        child.executableURL = URL(filePath: "/bin/sleep")
        child.arguments = ["120"]
        try child.run()
        defer { if child.isRunning { child.terminate() } }
        let pid = String(child.processIdentifier)
        let app = launch()
        app.typeKey("3", modifierFlags: .command)
        let field = app.textFields["processSearch"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        // Filter before expanding the table. Taking an accessibility
        // snapshot of every running process can outlive a short test task.
        field.click()
        field.typeText(pid)
        app.radioButtons["All Processes"].click()
        let row = app.outlines.staticTexts["sleep"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.rightClick()
        let menu = app.menuItems["Kill Process…"].firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 3))
        menu.click()
        let confirm = app.buttons["Kill Process"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 3))
        let message = app.staticTexts.matching(NSPredicate(format: "value CONTAINS %@", "stop PID " + pid + ".")).firstMatch
        XCTAssertTrue(message.exists)
        confirm.click()
        XCTAssertTrue(row.waitForNonExistence(timeout: 7))
        XCTAssertFalse(child.isRunning)
        XCTAssertEqual(child.terminationStatus, SIGKILL)
    }

    func testPauseRefreshAndSettings() {
        let app = launch()
        let refresh = app.buttons["Refresh"]
        XCTAssertTrue(refresh.waitForExistence(timeout: 6))
        XCTAssertTrue(refresh.isEnabled)
        app.typeKey("p", modifierFlags: [.shift, .command])
        XCTAssertFalse(refresh.isEnabled)
        app.typeKey("p", modifierFlags: [.shift, .command])
        XCTAssertTrue(refresh.isEnabled)
        refresh.click()
        app.typeKey(",", modifierFlags: .command)
        XCTAssertTrue(app.staticTexts["Animate power flow"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Animate fans"].exists)
    }

    // Isolated snapshots keep the UI tests deterministic on machines with
    // different GPUs and never modify the actual system default.
    private func memoryScreen(override: Int = 0) throws -> XCUIApplication {
        let start = Date.now.timeIntervalSinceReferenceDate - 80
        let data: [[String: Any]] = [1, 1, 2, 4, 2, 1].enumerated().map { i, level in
            let layout: [String: Any] = ["wired": 8, "compressed": 3, "other": 5, "apps": 60 + i, "available": 52 - i]
            let memory: [String: Any] = ["total": 128, "unified": true, "metal": 107.52,
                                         "overrideMiB": override, "pressure": level, "swap": 2, "layout": layout]
            return ["date": start + Double(i * 10), "state": "Charging", "estimates": [], "newSegment": i == 0,
                    "memory": memory, "system": 31, "fanRPM": [1350, 1460], "cpuCelsius": 52, "gpuCelsius": 49]
        }
        let encoded = try JSONSerialization.data(withJSONObject: data)
        let app = launch(["-AppleLocale", "en_US"], history: String(decoding: encoded, as: UTF8.self))
        app.typeKey("5", modifierFlags: .command)
        XCTAssertTrue(app.windows["Memory"].waitForExistence(timeout: 5))
        return app
    }

    func testMemoryPreviewAndCancel() throws {
        let app = try memoryScreen()
        let slider = app.sliders["gpuLimitSlider"]
        let apply = app.buttons["applyGPU"]
        XCTAssertTrue(slider.waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["restoreGPU"].isEnabled)
        XCTAssertFalse(apply.isEnabled)
        let step = app.steppers["gpuLimitStep"]
        let up = step.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.23))
        let down = step.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.77))
        up.click()
        XCTAssertEqual((slider.value as? NSNumber)?.intValue, 108)
        app.links["discardLimit"].click()
        down.click()
        XCTAssertEqual((slider.value as? NSNumber)?.intValue, 107)
        slider.coordinate(withNormalizedOffset: CGVector(dx: 0.985, dy: 0.5)).click()
        XCTAssertTrue(apply.isEnabled)
        apply.click()
        XCTAssertTrue(app.buttons["authorizeGPU"].waitForExistence(timeout: 3))
        app.buttons["Cancel"].click()
        XCTAssertTrue(app.links["discardLimit"].waitForExistence(timeout: 3))
        app.links["discardLimit"].click()
        XCTAssertFalse(apply.isEnabled)
        XCTAssertFalse(app.buttons["restoreGPU"].isEnabled)
    }

    func testMemoryRestoreReviewAndCancel() throws {
        let app = try memoryScreen(override: 114688)
        let restore = app.buttons["restoreGPU"]
        XCTAssertTrue(restore.waitForExistence(timeout: 3))
        XCTAssertTrue(restore.isEnabled)
        restore.click()
        XCTAssertTrue(app.staticTexts["Restore System Default?"].waitForExistence(timeout: 3))
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(restore.isEnabled)
    }

    func testMemoryEstimatorAndHistory() throws {
        let app = try memoryScreen()
        let field = app.textFields["context"]
        XCTAssertTrue(field.waitForExistence(timeout: 4))
        let total = app.staticTexts["modelTotal"]
        let original = total.value as? String
        field.click()
        field.typeKey("a", modifierFlags: .command)
        field.typeText("0")
        XCTAssertTrue(app.staticTexts["invalidEstimate"].waitForExistence(timeout: 3))
        field.typeKey("a", modifierFlags: .command)
        field.typeText("32768")
        XCTAssertTrue(total.waitForExistence(timeout: 3))
        XCTAssertNotEqual(original, total.value as? String)
        app.buttons["memoryHistory"].click()
        XCTAssertTrue(app.staticTexts["Memory Pressure"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.radioButtons["Swap"].isHittable)
        app.radioButtons["Swap"].click()
        app.radioButtons["Wired"].click()
        app.radioButtons["Available"].click()
        app.radioButtons["Used"].click()
        app.radioButtons["7 days"].click()
        app.typeKey("5", modifierFlags: .command)
        XCTAssertEqual(field.value as? String, "32768")
    }

    func testGPUOverviewAndPeak() throws {
        let start = Date.now.timeIntervalSinceReferenceDate - 70
        let gb = 1_073_741_824
        let rows: [[String: Any]] = [0, 12, 24, 9, 0].enumerated().map { index, value in
            let gpu = ["models": value * gb, "inUse": gb, "allocated": (value + 6) * gb, "runners": 1, "unreadable": 0]
            let memory: [String: Any] = ["total": 128, "unified": true, "metal": 107.52, "overrideMiB": 0, "pressure": 1]
            return ["date": start + Double(index * 10), "state": "Charging", "estimates": [], "newSegment": index == 0,
                    "memory": memory, "system": 41 + index, "gpu": gpu]
        }
        let encoded = try JSONSerialization.data(withJSONObject: rows)
        let app = launch(["-AppleLocale", "en_US"], history: String(decoding: encoded, as: UTF8.self))
        let open = app.buttons["gpuHistory"]
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        open.click()
        let peak = app.links["gpuPeak"]
        XCTAssertTrue(peak.waitForExistence(timeout: 4))
        XCTAssertTrue(peak.isHittable)
        peak.click()
        let atPeak = app.staticTexts.matching(NSPredicate(format: "value BEGINSWITH %@", "Mac power, 43")).firstMatch
        XCTAssertTrue(atPeak.waitForExistence(timeout: 3))
        peak.click()
        app.radioButtons["7 days"].click()
        XCTAssertTrue(peak.exists)
    }

    func testGPURunnerPicker() {
        let app = launch()
        let edit = app.buttons["editRunners"]
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        edit.click()
        let filter = app.textFields["runnerFilter"]
        XCTAssertTrue(filter.waitForExistence(timeout: 3))
        filter.click()
        filter.typeText("Powerline")
        let item = app.checkBoxes.matching(NSPredicate(format: "identifier BEGINSWITH %@", "runner-")).firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 4))
        item.click()
        let reset = app.buttons["Reset to Automatic"]
        XCTAssertTrue(reset.isEnabled)
        reset.click()
        XCTAssertFalse(reset.isEnabled)
        app.buttons["Done"].click()
        app.typeKey("3", modifierFlags: .command)
        XCTAssertTrue(app.buttons["GPU Mem"].waitForExistence(timeout: 4))
    }

    func testLocalModelPreviewAndInstances() {
        let app = launch(["-AppleLocale","en_US"], servers: [
            "POWERLINE_OLLAMA": #"{"models":[{"name":"example:14b","size_vram":6442450944,"size":8589934592,"context_length":8192,"details":{"parameter_size":"14B","quantization_level":"Q4_K_M"}}]}"#,
            "POWERLINE_LM_STUDIO": #"{"models":[{"key":"disk-only","loaded_instances":[]},{"key":"studio/vision","size_bytes":5368709120,"loaded_instances":[{"id":"instance-a"},{"id":"instance-b"}]}]}"#
        ])
        let preview = app.buttons["modelPreview"]
        XCTAssertTrue(preview.waitForExistence(timeout: 6))
        preview.click()
        XCTAssertTrue(app.windows["Local Models"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["3 loaded models"].exists)
        XCTAssertTrue(app.staticTexts["example:14b"].exists)
        XCTAssertTrue(app.staticTexts["6 GiB"].exists)
        XCTAssertFalse(app.staticTexts["disk-only"].exists)
        XCTAssertEqual(app.staticTexts.matching(identifier: "studio/vision").count, 2)
        XCTAssertEqual(app.staticTexts.matching(identifier: "GPU unreported").count, 2)
        let a = app.staticTexts.matching(NSPredicate(format: "value CONTAINS %@", "instance-a")).firstMatch
        XCTAssertTrue(a.exists)
        let image = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        image.name = "Model instances"
        image.lifetime = .keepAlways
        add(image)
        app.typeKey("1", modifierFlags: .command)
        XCTAssertTrue(app.buttons["localModels"].waitForExistence(timeout: 3))
        app.buttons["localModels"].click()
        XCTAssertTrue(app.staticTexts["example:14b"].waitForExistence(timeout: 4))
    }

    func testLocalServerConfigurationAndPause() {
        let app = launch(["-AppleLocale","en_US"], servers: ["POWERLINE_OLLAMA": #"{"models":[]}"#])
        app.typeKey("6", modifierFlags: .command)
        let edit = app.buttons["connection-LM Studio"]
        XCTAssertTrue(edit.waitForExistence(timeout: 6))
        XCTAssertTrue(app.staticTexts["No models loaded"].exists)
        XCTAssertTrue(app.staticTexts["Offline"].exists)
        edit.click()
        let port = app.textFields["serverPort"]
        XCTAssertTrue(port.waitForExistence(timeout: 3))
        port.click()
        port.typeKey("a", modifierFlags: .command)
        port.typeText("65536")
        XCTAssertFalse(app.buttons["Save"].isEnabled)
        app.buttons["Default"].click()
        XCTAssertTrue(app.buttons["Save"].isEnabled)
        app.buttons["Cancel"].click()
        app.typeKey("p", modifierFlags: [.command, .shift])
        XCTAssertFalse(edit.isEnabled)
        app.typeKey("p", modifierFlags: [.command, .shift])
        XCTAssertTrue(edit.isEnabled)
    }

    private func timeline(fahrenheit: Bool = false) throws -> XCUIApplication {
        let end = Date.now.timeIntervalSinceReferenceDate
        let gb = 1_073_741_824
        var archive = [[String:Any]]()
        func point(_ t: Int, _ event: String, _ value: Int?, studio: Bool = false) {
            let key = studio ? "local/vision" : "example:14b"
            let model = ["key": key, "instance": studio ? "vision-a" : key, "server": studio ? "LM Studio" : "Ollama"]
            var row: [String:Any] = ["date": end + Double(t), "model": model, "name": key, "event": event,
                                     "source": value == nil ? "unknown" : studio ? "worker" : "reported"]
            if let value { row["bytes"] = value * gb }
            archive.append(row)
        }
        point(-810,"loaded",8)
        point(-750,"sample",10)
        point(-690,"sample",10)
        point(-630,"sample",14)
        point(-570,"sample",8)
        point(-530,"unloaded",nil)
        point(-450,"firstSeen",nil,studio:true)
        point(-390,"sample",6,studio:true)
        point(-330,"sample",9,studio:true)
        point(-300,"loaded",7)
        point(-270,"sample",9,studio:true)
        point(-240,"sample",11)
        point(-210,"unloaded",nil,studio:true)
        point(-180,"sample",11)
        point(-120,"sample",12)
        point(-75,"unloaded",nil)
        // A spike between loads should appear in the chart but never in the
        // selected model's peak readings. The fans coast after each unload.
        let power: [[String:Any]] = stride(from: -900, through: 0, by: 10).map { i in
            let t = Double(i)
            func pulse(_ from: Double, _ until: Double, _ rise: Double, _ decay: Double) -> Double {
                max(0, min(1, (t - from) / rise, (until - t) / decay))
            }
            let work = pulse(-820, -520, 45, 30) + pulse(-465, -290, 45, 50) * 0.47 + pulse(-310, -70, 70, 50) * 0.8
            let heat = pulse(-815, -430, 160, 130) + pulse(-460, -10, 130, 100) * 0.72
            let cooling = pulse(-720, -400, 140, 110) + pulse(-345, 35, 140, 125) * 0.85
            let watts = i == -490 ? 108.0 : i == -640 ? 91.0 : 12 + work * (65 + 9 * sin(t / 12)) + 2 * cos(t / 6)
            // GPU remains allocated through idle gaps. The highest load
            // across the entire range occurs outside this model's sessions.
            let busy = pulse(-785, -695, 15, 15) + pulse(-675, -570, 20, 10)
                + pulse(-450, -335, 30, 20) * 0.4 + pulse(-260, -200, 20, 10) * 0.8
                + pulse(-165, -95, 10, 20) * 0.6
            let utilization = i == -490 ? 100 : Int(4 + 92 * busy)
            let temp = 39 + 43 * heat + 1.5 * cos(t / 19)
            let rpm = Int(3210 * cooling)
            return ["date": end + t, "percent": 75, "state":"Charging", "estimates":[], "newSegment": i == -900,
                    "system": watts, "gpuCelsius": temp, "gpuUtilization": utilization, "fanRPM": [rpm, Int(Double(rpm) * 1.09)],
                    "gpu": ["runners": 2, "unreadable": 0, "models": Int(work * Double(gb) * 14)]]
        }
        let history = String(decoding: try JSONSerialization.data(withJSONObject:power), as: UTF8.self)
        return launch(["-AppleLocale","en_US", "-fahrenheit", fahrenheit ? "YES" : "NO"], history: history, servers: [
            "POWERLINE_MODEL_HISTORY":String(decoding: try JSONSerialization.data(withJSONObject:archive), as: UTF8.self),
            "POWERLINE_OLLAMA": #"{"models":[{"name":"example:14b","size_vram":6442450944}]}"#
        ])
    }

    func testIndividualModelHistoryAndSessionZoom() throws {
        let app = try timeline()
        app.typeKey("6", modifierFlags:.command)
        let button = app.buttons["modelHistory-example:14b"]
        XCTAssertTrue(button.waitForExistence(timeout: 6))
        button.click()
        let first = app.buttons["track-Ollama-example:14b"]
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        XCTAssertTrue(first.isHittable)
        app.radioButtons["15 min"].click()
        let second = app.buttons["track-LM Studio-vision-a"]
        XCTAssertTrue(second.isHittable)
        let sessions = app.buttons.matching(identifier: "modelSession")
        XCTAssertEqual(sessions.count, 2)
        let image = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        image.name = "Model timeline"
        image.lifetime = .keepAlways
        add(image)
        sessions.firstMatch.click()
        let reset = app.links["resetModelZoom"]
        XCTAssertTrue(reset.waitForExistence(timeout: 3))
        reset.click()
        second.click()
        XCTAssertEqual(sessions.count, 1)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format:"value CONTAINS %@", "Worker GPU footprint")).firstMatch.exists)
        app.radioButtons["7 days"].click()
        XCTAssertTrue(sessions.firstMatch.exists)
        app.buttons["Local Models"].click()
        XCTAssertTrue(app.windows["Local Models"].waitForExistence(timeout: 3))
    }

    func testModelHistoryEmptyState() {
        let app = launch()
        app.typeKey("6", modifierFlags:.command)
        let button = app.buttons["allModelHistory"]
        XCTAssertTrue(button.waitForExistence(timeout: 6))
        button.click()
        XCTAssertTrue(app.staticTexts["No models observed in this period"].waitForExistence(timeout: 4))
        app.typeKey(",", modifierFlags:.command)
        let recording = app.switches["recordModelHistory"]
        XCTAssertTrue(recording.waitForExistence(timeout: 4))
        recording.click()
        XCTAssertEqual((recording.value as? NSNumber)?.intValue, 0)
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(app.staticTexts["Model history is off"].waitForExistence(timeout: 3))
    }

    func testModelOverlaysFollowSessionSelection() throws {
        let app = try timeline(fahrenheit: true)
        app.typeKey("6", modifierFlags: .command)
        let model = app.buttons["modelHistory-example:14b"]
        XCTAssertTrue(model.waitForExistence(timeout: 6))
        model.click()
        let power = app.buttons["impact-power"]
        let temperature = app.buttons["impact-gpu"]
        let load = app.buttons["impact-utilization"]
        let firstFan = app.buttons["impact-fan1"]
        let secondFan = app.buttons["impact-fan2"]
        XCTAssertTrue(power.waitForExistence(timeout: 5))
        XCTAssertTrue(power.isHittable)
        XCTAssertTrue(load.isHittable)
        XCTAssertTrue((load.value as? String)?.contains("96%") == true, load.debugDescription)
        XCTAssertTrue((power.value as? String)?.contains("91.0 W") == true, power.debugDescription)
        XCTAssertTrue((temperature.value as? String)?.contains("°F") == true, temperature.debugDescription)
        XCTAssertTrue((firstFan.value as? String)?.contains("3,210 RPM") == true, firstFan.debugDescription)
        XCTAssertTrue((secondFan.value as? String)?.contains("3,498 RPM") == true, secondFan.debugDescription)
        secondFan.click()
        XCTAssertTrue((secondFan.value as? String)?.contains("hidden") == true)
        app.buttons.matching(identifier: "modelSession").firstMatch.click()
        XCTAssertTrue(app.links["resetModelZoom"].waitForExistence(timeout: 4))
        XCTAssertFalse((power.value as? String)?.contains("91.0 W") == true)
        XCTAssertTrue((load.value as? String)?.contains("77%") == true, load.debugDescription)
        XCTAssertTrue((secondFan.value as? String)?.contains("hidden") == true)
        let screenshot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        screenshot.name = "Zoomed overlay"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        app.buttons["track-LM Studio-vision-a"].click()
        XCTAssertTrue((secondFan.value as? String)?.contains("hidden") == true)
        secondFan.click()
        XCTAssertTrue((secondFan.value as? String)?.contains("shown") == true)
    }

    func testModelImpactHoverAndIsolate() throws {
        let app = try timeline()
        app.typeKey("6", modifierFlags:.command)
        let button = app.buttons["modelHistory-example:14b"]
        XCTAssertTrue(button.waitForExistence(timeout: 6))
        button.click()
        let power = app.buttons["impact-power"]
        let mode = app.staticTexts["impactMode"]
        XCTAssertTrue(power.waitForExistence(timeout: 5))
        app.radioButtons["15 min"].click()
        let graph = app.descendants(matching: .any).matching(identifier: "modelImpactPlot").firstMatch
        XCTAssertTrue(graph.waitForExistence(timeout: 3))
        graph.coordinate(withNormalizedOffset: CGVector(dx: 0.28, dy: 0.5)).hover()
        XCTAssertEqual(mode.value as? String, "Mac readings at cursor")
        let atCursor = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        atCursor.name = "Sensor cursor"
        atCursor.lifetime = .keepAlways
        add(atCursor)
        XCTAssertTrue(app.staticTexts["selectedModelMemory"].exists)
        let load = app.buttons["impact-utilization"]
        XCTAssertTrue((load.value as? String)?.contains("%") == true)
        for name in ["power", "gpu", "fan1", "fan2", "utilization"] {
            let item = app.buttons["impact-" + name]
            item.click()
            XCTAssertTrue((item.value as? String)?.contains("hidden") == true)
        }
        XCTAssertEqual(mode.value as? String, "Mac peaks while loaded")
        XCTAssertTrue(graph.exists)
        power.click()
        XCTAssertTrue((power.value as? String)?.contains("shown") == true)
    }

    func testImpactWithoutMemoryOrFanReadings() throws {
        let now = Date.now.timeIntervalSinceReferenceDate
        let span: [[String: Any]] = [0, 10, 20, 30].map { offset in
            ["date":now-30+Double(offset), "state":"Charging", "system":18, "estimates":[], "newSegment":offset == 0]
        }
        let id = ["key":"vision", "instance":"a", "server":"LM Studio"]
        let events: [[String: Any]] = [
            ["date": now-24, "model":id, "name":"vision", "event":"loaded", "source":"unknown"],
            ["date": now-3, "model":id, "name":"vision", "event":"unloaded", "source":"unknown"]
        ]
        let power = String(decoding: try JSONSerialization.data(withJSONObject: span), as: UTF8.self)
        let models = String(decoding: try JSONSerialization.data(withJSONObject: events), as: UTF8.self)
        let app = launch(["-AppleLocale","en_US","-AppleInterfaceStyle","Light"], history:power,
                         servers:["POWERLINE_MODEL_HISTORY":models])
        app.typeKey("6", modifierFlags:.command)
        let history = app.buttons["allModelHistory"]
        XCTAssertTrue(history.waitForExistence(timeout: 5))
        history.click()
        let session = app.buttons["modelSession"]
        XCTAssertTrue(session.waitForExistence(timeout: 5))
        session.click()
        let mac = app.buttons["impact-power"]
        XCTAssertTrue((mac.value as? String)?.contains("18.0 W") == true)
        XCTAssertFalse(app.buttons["impact-gpu"].isEnabled)
        XCTAssertFalse(app.buttons["impact-utilization"].exists)
        XCTAssertFalse(app.buttons["impact-fan1"].exists)
        XCTAssertTrue(app.descendants(matching:.any).matching(identifier:"modelImpactPlot").firstMatch.exists)
    }

    func testProcessorsPanelAndHover() throws {
        let app = launch(["-AppleLocale", "en_US"], servers: ["POWERLINE_TEST_APPEARANCE": "Dark"])
        app.typeKey("7", modifierFlags: .command)
        let window = app.windows["Processors"]
        XCTAssertTrue(window.waitForExistence(timeout: 6))
        func item(_ id: String) -> XCUIElement {
            app.descendants(matching: .any).matching(identifier: id).firstMatch
        }
        let first = item("processor-Core 1")
        XCTAssertTrue(first.waitForExistence(timeout: 6))
        let cpu = item("processorCPU")
        XCTAssertTrue(cpu.waitForExistence(timeout: 5))
        func waitForPercent(_ element: XCUIElement) {
            let predicate = NSPredicate(format: "value CONTAINS %@ OR label CONTAINS %@", "%", "%")
            let match = XCTNSPredicateExpectation(predicate: predicate, object: element)
            XCTAssertEqual(XCTWaiter.wait(for: [match], timeout: 6), .completed, element.debugDescription)
        }
        waitForPercent(cpu)
        waitForPercent(first)
        XCTAssertTrue(item("processor-Core " + String(ProcessInfo.processInfo.processorCount)).exists)
        for id in ["GPU overall", "Renderer", "Tiler"] {
            XCTAssertTrue(item("processor-" + id).exists)
        }
        app.radioButtons["5 min"].click()
        app.radioButtons["15 min"].click()
        app.radioButtons["1 min"].click()
        let shot = XCTAttachment(screenshot: window.screenshot())
        shot.name = "Processor activity"
        shot.lifetime = .keepAlways
        add(shot)
        first.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.75)).hover()
        XCTAssertTrue(item("processorCursor").waitForExistence(timeout: 3))
        let hovering = XCTAttachment(screenshot: window.screenshot())
        hovering.name = "Processor cursor"
        hovering.lifetime = .keepAlways
        add(hovering)
        app.radioButtons["1 min"].hover()
        XCTAssertTrue(item("processorTime").waitForExistence(timeout: 3))
        app.typeKey("p", modifierFlags: [.command, .shift])
        let time = item("processorTime").value as? String
        XCTAssertNotNil(time)
        XCTAssertFalse(app.buttons["Refresh"].isEnabled)
        app.radioButtons["5 min"].click()
        app.radioButtons["1 min"].click()
        XCTAssertEqual(item("processorTime").value as? String, time)
        app.typeKey("p", modifierFlags: [.command, .shift])
        XCTAssertTrue(app.buttons["Refresh"].isEnabled)
        waitForPercent(cpu)
    }

    func testProcessorInfoAndNavigation() throws {
        let app = launch(["-AppleLocale", "en_US"], servers: ["POWERLINE_TEST_APPEARANCE": "Light"])
        app.typeKey("7", modifierFlags: .command)
        let info = app.buttons["About GPU activity"]
        XCTAssertTrue(info.waitForExistence(timeout: 5))
        info.click()
        XCTAssertTrue(app.staticTexts["GPU activity"].waitForExistence(timeout: 4))
        app.typeKey(.escape, modifierFlags: [])
        let neural = app.buttons["About Neural Engine activity"]
        if neural.exists {
            neural.click()
            XCTAssertTrue(app.staticTexts["Neural Engine memory activity"].waitForExistence(timeout: 3))
            app.typeKey(.escape, modifierFlags: [])
        }
        app.radioButtons["15 min"].click()
        let shot = XCTAttachment(screenshot: app.windows["Processors"].screenshot())
        shot.name = "Processors light"
        shot.lifetime = .keepAlways
        add(shot)
        app.typeKey("6", modifierFlags: .command)
        XCTAssertTrue(app.windows["Local Models"].waitForExistence(timeout: 3))
        app.typeKey("7", modifierFlags: .command)
        XCTAssertTrue(app.windows["Processors"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.radioButtons["15 min"].isSelected || (app.radioButtons["15 min"].value as? NSNumber)?.boolValue == true)
    }

    func testSessionRecordingPlaybackAndLibrary() throws {
        let id = UUID().uuidString
        let settings = ["POWERLINE_SESSION_TEST_ID": id, "POWERLINE_TEST_APPEARANCE": "Light"]
        let app = launch(["-AppleLocale", "en_US"], servers: settings)
        app.typeKey("8", modifierFlags: .command)
        XCTAssertTrue(app.buttons["firstRecording"].waitForExistence(timeout: 8))
        app.buttons["firstRecording"].click()
        XCTAssertTrue(app.buttons["stopSession"].waitForExistence(timeout: 6))
        app.typeKey("7", modifierFlags: .command)
        XCTAssertTrue(app.windows["Processors"].waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 2.5)
        app.typeKey("8", modifierFlags: .command)
        app.buttons["stopSession"].click()
        let play = app.buttons["playSession"]
        XCTAssertTrue(play.waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["saveMovie"].isEnabled)
        play.click()
        Thread.sleep(forTimeInterval: 1.3)
        play.click()
        let time = app.staticTexts["sessionTime"]
        XCTAssertNotEqual(time.value as? String, "00:00:00")
        app.buttons["nextFrame"].click()
        app.buttons["previousFrame"].click()
        let slider = app.sliders["sessionTimeline"]
        XCTAssertTrue(slider.exists)
        let a = slider.coordinate(withNormalizedOffset: .init(dx: 0.3, dy: 0.5))
        let b = slider.coordinate(withNormalizedOffset: .init(dx: 0.75, dy: 0.5))
        a.press(forDuration: 0.1, thenDragTo: b)
        let shot = XCTAttachment(screenshot: app.windows["Recordings"].screenshot())
        shot.name = "Session playback"
        shot.lifetime = .keepAlways
        add(shot)
        app.links["sessionHighs"].click()
        XCTAssertTrue(app.staticTexts["Core 1"].waitForExistence(timeout: 3))
        let peak = XCTAttachment(screenshot: app.windows["Recordings"].screenshot())
        peak.name = "Highs and lows"
        peak.lifetime = .keepAlways
        add(peak)
        app.sheets.firstMatch.links.firstMatch.click()
        XCTAssertFalse(app.buttons["Done"].exists)
        app.buttons["saveMovie"].click()
        XCTAssertTrue(app.buttons["Cancel"].waitForExistence(timeout: 5))
        app.buttons["Cancel"].click()
        func options() {
            app.descendants(matching: .any).matching(identifier: "sessionOptions").firstMatch.click()
        }
        options()
        app.menuItems["Rename…"].click()
        let field = app.textFields["sessionName"]
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.click()
        field.typeKey("a", modifierFlags: .command)
        field.typeText("Inference benchmark")
        app.buttons["Save"].click()
        XCTAssertTrue(app.staticTexts["Inference benchmark"].waitForExistence(timeout: 3))
        app.buttons["recordingLibrary"].click()
        XCTAssertTrue(app.buttons["openSession"].waitForExistence(timeout: 5))
        app.terminate()
        app.launch()
        app.typeKey("8", modifierFlags: .command)
        XCTAssertTrue(app.buttons["openSession"].waitForExistence(timeout: 6))
        app.buttons["openSession"].click()
        XCTAssertTrue(app.staticTexts["Inference benchmark"].waitForExistence(timeout: 5))
        app.buttons["nextFrame"].click()
        app.buttons["nextFrame"].click()
        app.buttons["nextFrame"].click()
        let named = XCTAttachment(screenshot: app.windows["Recordings"].screenshot())
        named.name = "Saved recording"
        named.lifetime = .keepAlways
        add(named)
        options()
        app.menuItems["Delete…"].click()
        app.buttons["Cancel"].click()
        XCTAssertTrue(play.exists)
        options()
        app.menuItems["Delete…"].click()
        app.buttons["Move to Trash"].click()
        XCTAssertTrue(app.buttons["firstRecording"].waitForExistence(timeout: 5))
    }

    func testRecordedModelsTrackPlayheadAndSurviveRelaunch() throws {
        let id = UUID().uuidString
        let empty = #"{"models":[]}"#
        let loaded = #"{"models":[{"name":"qwen3:14b","size_vram":6442450944}]}"#
        let peak = #"{"models":[{"name":"qwen3:14b","size_vram":8589934592}]}"#
        let updates = [empty, loaded, loaded, peak, peak, empty, empty, loaded]
        let app = launch(["-AppleLocale", "en_US", "-disableModelHistory", "NO"], servers: [
            "POWERLINE_SESSION_TEST_ID": id,
            "POWERLINE_TEST_APPEARANCE": "Dark",
            "POWERLINE_SESSION_OLLAMA": String(decoding: try JSONEncoder().encode(updates), as: UTF8.self),
            "POWERLINE_LM_STUDIO": #"{"models":[{"key":"studio/vision","loaded_instances":[{"id":"vision-a"}]}]}"#
        ])
        app.typeKey("8", modifierFlags: .command)
        XCTAssertTrue(app.buttons["firstRecording"].waitForExistence(timeout: 8))
        app.buttons["firstRecording"].click()
        let track = app.buttons["recordedModel-qwen3:14b"]
        XCTAssertTrue(track.waitForExistence(timeout: 6))
        XCTAssertTrue(app.buttons["recordedModel-vision-a"].exists)
        Thread.sleep(forTimeInterval: 7.5)
        app.buttons["stopSession"].click()
        XCTAssertTrue(app.buttons["playSession"].waitForExistence(timeout: 8))
        let value = app.staticTexts["recordedBytes-qwen3:14b"]
        func check(_ text: String) {
            let predicate = NSPredicate(format: "value == %@", text)
            let match = XCTNSPredicateExpectation(predicate: predicate, object: value)
            XCTAssertEqual(XCTWaiter.wait(for: [match], timeout: 4), .completed, value.debugDescription)
        }
        check("Not loaded")
        track.click()
        app.buttons["modelChange-Loaded"].firstMatch.click()
        check("6 GiB")
        app.links["sessionModelPeak"].click()
        check("8 GiB")
        let shot = XCTAttachment(screenshot: app.windows["Recordings"].screenshot())
        shot.name = "Recorded model activity"
        shot.lifetime = .keepAlways
        add(shot)
        app.buttons["modelChange-Unloaded"].firstMatch.click()
        check("Not loaded")
        app.buttons["previousFrame"].click()
        check("8 GiB")
        app.buttons["saveMovie"].click()
        let toggle = app.checkBoxes["Include model names and GPU memory"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        toggle.click()
        app.buttons["Cancel"].click()
        app.terminate()
        app.launchEnvironment["POWERLINE_SESSION_OLLAMA"] = nil
        app.launchEnvironment["POWERLINE_LM_STUDIO"] = nil
        app.launch()
        app.typeKey("8", modifierFlags: .command)
        XCTAssertTrue(app.buttons["openSession"].waitForExistence(timeout: 5))
        app.buttons["openSession"].click()
        XCTAssertTrue(track.waitForExistence(timeout: 5))
        app.buttons["nextFrame"].click()
        check("6 GiB")
        app.buttons["nextFrame"].click()
        app.buttons["nextFrame"].click()
        check("8 GiB")
    }

    func testInferenceTimelineAndHardwareComparison() throws {
        try playInference(sampled: false)
    }

    func testAutomaticRateScrubbing() throws {
        try playInference(sampled: true)
    }

    private func playInference(sampled: Bool) throws {
        let id = UUID().uuidString
        let infoID = UUID().uuidString
        let manifest: [String: Any] = [
            "id": infoID, "title": "Inference comparison", "started": Date.now.timeIntervalSinceReferenceDate,
            "chip":"Apple silicon", "cpuGroups": [["name":"Performance","cores":[0,1,2,3]]], "gpuCount":40,
            "neuralCount":16, "length":12, "count":13, "recovered":false
        ]
        let metadata = try JSONSerialization.data(withJSONObject: manifest)
        let model = ["key":"example", "instance":"example:14b", "server":"Ollama"]
        var lines = Data()
        for t in 0...12 {
            let running = (2...5).contains(t) || (8...10).contains(t)
            let reading: [String: Any] = [
                "date":Double(t), "state":"Charging","newSegment":t == 0,"estimates":[],
                "system":running ? 61.5 : 12.0, "gpuCelsius": Double(45+t), "gpuUtilization":running ? 92 : 4
            ]
            let entry: [String: Any] = ["id":model, "name":"example:14b", "source":"reported", "bytes":6442450944]
            let inventory: [String: Any] = ["enabled":true, "reporting":["Ollama"], "entries":[entry]]
            var frame: [String: Any] = ["elapsed": t, "reading":reading, "cores":[15,20,30,5],
                                         "cpu":17.5, "neural":[String:Double](), "inventory":inventory]
            if sampled, [4, 5, 9, 10].contains(t) {
                let updates: [[String: Any]] = [
                    ["model":model, "elapsed":Double(t) - 0.5, "rate":t * 10 + 5, "path":"runner"],
                    ["model":model, "elapsed":t, "rate":t * 10, "path":"runner"]
                ]
                frame["rates"] = updates
            }
            if t == 6 || (t == 11 && !sampled) {
                let run: [String: Any] = ["id":UUID().uuidString, "model":model,"start":t == 6 ? 2 : 8,
                                          "end":t,"tokens":t == 6 ? 240 : 255,"rate":t == 6 ? 60 : 85,
                                          "source":t == 6 ? "mlx" : "response"]
                frame["generations"] = [run]
            }
            lines.append(try JSONSerialization.data(withJSONObject: frame))
            lines.append(10)
        }
        let app = launch(["-AppleLocale","en_US","-fahrenheit","NO"],servers:[
            "POWERLINE_TEST_SESSION":String(decoding: metadata, as: UTF8.self),
            "POWERLINE_TEST_FRAMES":String(decoding: lines, as: UTF8.self),
            "POWERLINE_SESSION_TEST_ID":id, "POWERLINE_TEST_APPEARANCE":"Dark"
        ])
        app.typeKey("8", modifierFlags:.command)
        XCTAssertTrue(app.buttons["openSession"].waitForExistence(timeout: 6))
        app.buttons["openSession"].click()
        let next = app.buttons["nextInference"]
        XCTAssertTrue(next.waitForExistence(timeout: 5))
        func verify(_ metric:String, _ expected:String) {
            let text = app.staticTexts["inference-" + metric]
            let match = XCTNSPredicateExpectation(predicate:NSPredicate(format:"value == %@",expected),object:text)
            XCTAssertEqual(XCTWaiter.wait(for:[match], timeout:3), .completed, text.debugDescription)
        }
        verify("Output speed", "—")
        next.click()
        if sampled {
            verify("Output speed", "≈40.0 tok/s")
            app.buttons["focusRun"].click()
            verify("Output speed", "≈40.0 tok/s")
            app.buttons["nextFrame"].click()
            verify("Output speed", "≈55.0 tok/s")
            verify("GPU temperature", "49.0 °C")
            app.buttons["previousFrame"].click()
            verify("Output speed", "≈40.0 tok/s")
            app.buttons["previousFrame"].click()
            verify("Output speed", "≈45.0 tok/s")
            app.buttons["previousFrame"].click()
            verify("Output speed", "—")
            next.click()
            next.click()
            verify("Output speed", "≈105.0 tok/s")
            app.buttons["previousInference"].click()
            verify("Output speed", "≈40.0 tok/s")
            return
        }
        verify("Output speed", "≈60.0 tok/s")
        verify("GPU utilization", "92.0%")
        verify("Mac power", "61.5 W")
        verify("GPU temperature", "49.0 °C")
        next.click()
        verify("Output speed", "85.0 tok/s")
        let shot = XCTAttachment(screenshot: app.windows["Recordings"].screenshot())
        shot.name = "Inference playback"
        shot.lifetime = .keepAlways
        add(shot)
        app.buttons["previousInference"].click()
        verify("Output speed", "≈60.0 tok/s")
        app.buttons["nextFrame"].click()
        app.buttons["nextFrame"].click()
        verify("Output speed", "—")
        verify("GPU utilization", "4.0%")
    }
}

extension PowerlineUITests {
    func testLiveInferenceAndReturnToLoaded() async throws {
        let id = UUID().uuidString
        let root = URL.temporaryDirectory.appending(path: "PowerlineTests-" + id)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let pipe = root.appending(path: "LiveInference.pipe")
        let app = launch(["-AppleLocale", "en_US", "-disableLiveInference", "NO", "-disableModelHistory", "YES"], servers: [
            "POWERLINE_SESSION_TEST_ID": id, "POWERLINE_TEST_APPEARANCE": "Dark",
            "POWERLINE_TEST_LIVE_ROOT": root.path,
            "POWERLINE_OLLAMA": #"{"models":[{"name":"atlas:14b","size_vram":6442450944},{"name":"acorn:3b","size_vram":3221225472}]}"#
        ])
        app.typeKey("6", modifierFlags: .command)
        let model = app.staticTexts["livePhase-atlas:14b"]
        XCTAssertTrue(model.waitForExistence(timeout: 5))
        XCTAssertEqual(model.value as? String, "Loaded")
        let fd = open(pipe.path, O_WRONLY | O_NONBLOCK | O_NOFOLLOW)
        XCTAssertGreaterThanOrEqual(fd, 0, "error \(errno) at \(pipe.path)")
        let writer = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? writer.close() }
        let stream = UUID()
        func send(_ data: String) throws { try writer.write(contentsOf: Data((data + "\n").utf8)) }
        let output = Task.detached {
            let start = Date.now.timeIntervalSince1970
            for i in 0..<32 {
                if Task.isCancelled { break }
                let tick = #"{"server":"Ollama","model":"atlas:14b","stream":"\#(stream)","count":\#(5 + 20 * i),"at":\#(start + Double(i) / 4),"ended":false,"approximate":false}"#
                try writer.write(contentsOf: Data((tick + "\n").utf8))
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        defer { output.cancel() }
        let rate = app.staticTexts["liveRate-atlas:14b"]
        XCTAssertTrue(rate.waitForExistence(timeout: 3))
        XCTAssertEqual(rate.value as? String, "80.0 tok/s")
        XCTAssertEqual(model.value as? String, "Generating")
        XCTAssertEqual(app.staticTexts["livePhase-acorn:3b"].value as? String, "Loaded")
        let shot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        shot.name = "Live and loaded"
        shot.lifetime = .keepAlways
        add(shot)
        output.cancel()
        try await output.value
        let time = Date.now.timeIntervalSince1970
        try send(#"{"server":"Ollama","model":"atlas:14b","stream":"\#(stream)","count":105,"at":\#(time),"ended":true,"approximate":false}"#)
        try send(#"{"server":"Ollama","model":"atlas:14b","finished":\#(time),"tokens":110,"seconds":1.25}"#)
        XCTAssertTrue(app.staticTexts["lastRate-atlas:14b"].firstMatch.waitForExistence(timeout: 3))
        XCTAssertFalse(rate.exists)
        XCTAssertEqual(model.value as? String, "Loaded")
        app.buttons["liveRatesInfo"].click()
        XCTAssertTrue(app.staticTexts["Ollama and LM Studio are monitored automatically while Local Models is open. You can keep using your usual AI apps."].waitForExistence(timeout: 3))
        app.typeKey(.escape, modifierFlags: [])
        app.typeKey("1", modifierFlags: .command)
        XCTAssertTrue(app.windows["Overview"].waitForExistence(timeout: 3))
        XCTAssertFalse(FileManager.default.fileExists(atPath: pipe.path))
    }
}

extension PowerlineUITests {
    private func checkDock(_ policy: NSApplication.ActivationPolicy, keepingFocus: Bool = false) {
        let path = Bundle.main.bundleURL.deletingLastPathComponent().appending(path: "Powerline.app").path
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: "com.mweingar.Powerline")
        guard let tested = running.first(where: { $0.bundleURL?.path == path }) else {
            XCTFail("No test app at \(path)")
            return
        }
        let change = XCTNSPredicateExpectation(predicate: NSPredicate { item, _ in
            (item as? NSRunningApplication)?.activationPolicy == policy
        }, object: tested)
        XCTAssertEqual(XCTWaiter.wait(for: [change], timeout: 4), .completed)
        if keepingFocus { XCTAssertTrue(tested.isActive, "Settings should stay in front when changing Dock visibility") }
    }

    private func showSummary(_ app: XCUIApplication) {
        let bar = XCUIApplication(bundleIdentifier: "com.apple.MenuBarAgent")
        let items = bar.buttons.matching(identifier: "Powerline Test")
        XCTAssertTrue(items.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(items.count, 1)
        items.firstMatch.click()
        XCTAssertTrue(app.buttons["openPowerline"].waitForExistence(timeout: 5))
    }

    func testBatteryMenuReplacementPreference() {
        let app = launch()
        app.typeKey(",", modifierFlags: .command)
        let replace = app.switches["replaceBatteryMenu"]
        XCTAssertTrue(replace.waitForExistence(timeout: 5))
        XCTAssertFalse(app.switches["menuBarOnly"].exists)
        let show = app.switches["showPowerlineMenu"]
        XCTAssertTrue(show.isEnabled)
        show.click()
        replace.click()
        XCTAssertFalse(show.exists)
        checkDock(.regular, keepingFocus: true)
        let shot = XCTAttachment(screenshot: app.windows["Powerline Settings"].screenshot())
        shot.lifetime = .keepAlways
        shot.name = "Battery replacement settings"
        add(shot)
        let items = XCUIApplication(bundleIdentifier: "com.apple.MenuBarAgent").buttons.matching(identifier: "Powerline Test")
        XCTAssertTrue(items.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(items.count, 1)
        replace.click()
        XCTAssertTrue(show.waitForExistence(timeout: 4))
        XCTAssertEqual((show.value as? NSNumber)?.boolValue, false)
        XCTAssertTrue(items.firstMatch.waitForNonExistence(timeout: 4))
        checkDock(.regular)
    }

    func testMenuBarReadingOptions() {
        let app = launch(["-TestReplacement", "-TestLoginEnabled"])
        showSummary(app)
        app.buttons["menuSettings"].click()
        let picker = app.popUpButtons["menuReading"]
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        let items = XCUIApplication(bundleIdentifier: "com.apple.MenuBarAgent").buttons.matching(identifier: "Powerline Test")
        let vertical = app.switches["verticalBatteryIcon"]
        var inlineWidth: CGFloat = 0
        for title in ["Mac power draw", "Battery percentage", "Battery percentage and power draw", "Percentage and power draw (stacked)"] {
            picker.click()
            let option = app.menuItems[title].firstMatch
            XCTAssertTrue(option.waitForExistence(timeout: 3))
            option.click()
            XCTAssertEqual(picker.value as? String, title)
            XCTAssertEqual(items.count, 1)
            XCTAssertEqual(vertical.exists, title.hasSuffix("(stacked)"))
            if title == "Battery percentage and power draw" {
                inlineWidth = items.firstMatch.frame.width
            }
        }
        XCTAssertEqual((vertical.value as? NSNumber)?.boolValue, false)
        let horizontalWidth = items.firstMatch.frame.width
        if vertical.isEnabled {
            vertical.click()
            XCTAssertEqual((vertical.value as? NSNumber)?.boolValue, true)
        }
        XCTAssertEqual((app.switches["replaceBatteryMenu"].value as? NSNumber)?.boolValue, true)
        XCTAssertEqual((app.switches["launchAtLogin"].value as? NSNumber)?.boolValue, true)
        let settings = XCTAttachment(screenshot: app.windows["Powerline Settings"].screenshot())
        settings.lifetime = .keepAlways
        settings.name = "Menu display settings"
        add(settings)
        app.typeKey("w", modifierFlags: .command)
        checkDock(.accessory)
        XCTAssertGreaterThan(items.firstMatch.frame.width, 0)
        XCTAssertLessThanOrEqual(items.firstMatch.frame.width, inlineWidth)
        if horizontalWidth < inlineWidth {
            XCTAssertLessThan(items.firstMatch.frame.width, horizontalWidth)
        }
        let shot = XCTAttachment(screenshot: items.firstMatch.screenshot())
        shot.lifetime = .keepAlways
        shot.name = "Stacked readings"
        add(shot)
        showSummary(app)
        XCTAssertTrue(app.buttons["openBatterySettings"].exists)
        app.typeKey(.escape, modifierFlags: [])
    }

    func testBatteryMenuContents() {
        let app = launch(["-TestReplacement"])
        checkDock(.accessory)
        XCTAssertFalse(app.buttons["batteryDetails"].exists)
        showSummary(app)
        XCTAssertTrue(app.buttons["openBatterySettings"].exists)
        XCTAssertTrue(app.staticTexts["Top Apps by Power"].exists)
        XCTAssertTrue(app.staticTexts["Using Significant Energy"].exists)
        XCTAssertTrue(app.staticTexts["Energy Mode"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["menuPowerSource"].exists)
        XCTAssertTrue(app.buttons["energyMode-0"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["energyMode-1"].exists)
        XCTAssertTrue(app.buttons["menuSettings"].exists)
        let window = app.dialogs.containing(.button, identifier: "openPowerline").firstMatch
        if window.exists {
            let shot = XCTAttachment(screenshot: window.screenshot())
            shot.lifetime = .keepAlways
            shot.name = "Combined battery menu"
            add(shot)
        }
        app.typeKey(.escape, modifierFlags: [])
    }

    func testFinderReopensFullDashboard() throws {
        let app = launch(["-TestReplacement"])
        checkDock(.accessory)
        XCTAssertFalse(app.buttons["batteryDetails"].exists)
        let url = Bundle.main.bundleURL.deletingLastPathComponent().appending(path: "Powerline.app")
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        open.arguments = [url.path]
        try open.run()
        open.waitUntilExit()
        XCTAssertEqual(open.terminationStatus, 0)
        XCTAssertTrue(app.buttons["batteryDetails"].waitForExistence(timeout: 5))
        checkDock(.regular, keepingFocus: true)
    }

    func testReplacementOpensFullAppAndReturnsToMenu() {
        let app = launch(["-TestReplacement"])
        checkDock(.accessory)
        for _ in 0..<2 {
            showSummary(app)
            app.buttons["openPowerline"].click()
            XCTAssertTrue(app.buttons["batteryDetails"].waitForExistence(timeout: 5))
            checkDock(.regular, keepingFocus: true)
            app.typeKey("2", modifierFlags: .command)
            XCTAssertTrue(app.windows["Battery"].waitForExistence(timeout: 5))
            app.typeKey("1", modifierFlags: .command)
            XCTAssertTrue(app.windows["Overview"].waitForExistence(timeout: 5))
            app.typeKey("w", modifierFlags: .command)
            XCTAssertTrue(app.buttons["batteryDetails"].waitForNonExistence(timeout: 4))
            checkDock(.accessory)
        }
    }

    func testReplacementKeepsLoginIndependent() {
        let app = launch(["-TestReplacement", "-TestLoginEnabled"])
        checkDock(.accessory)
        showSummary(app)
        app.buttons["menuSettings"].click()
        let login = app.switches["launchAtLogin"]
        let replace = app.switches["replaceBatteryMenu"]
        XCTAssertTrue(login.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["batteryDetails"].exists)
        checkDock(.regular, keepingFocus: true)
        XCTAssertEqual((login.value as? NSNumber)?.boolValue, true)
        login.click()
        XCTAssertEqual((login.value as? NSNumber)?.boolValue, false)
        XCTAssertEqual((replace.value as? NSNumber)?.boolValue, true)
        app.typeKey("w", modifierFlags: .command)
        checkDock(.accessory)
    }

    func testLoginWithoutReplacementOpensDashboard() {
        let app = launch(["-TestLoginEnabled"])
        XCTAssertTrue(app.buttons["batteryDetails"].waitForExistence(timeout: 5))
        app.typeKey(",", modifierFlags: .command)
        let replace = app.switches["replaceBatteryMenu"]
        XCTAssertTrue(replace.waitForExistence(timeout: 5))
        XCTAssertEqual((app.switches["launchAtLogin"].value as? NSNumber)?.boolValue, true)
        XCTAssertEqual((replace.value as? NSNumber)?.boolValue, false)
        checkDock(.regular, keepingFocus: true)
        replace.click()
        XCTAssertEqual((app.switches["launchAtLogin"].value as? NSNumber)?.boolValue, true)
        app.typeKey("w", modifierFlags: .command)
        checkDock(.regular)
        app.typeKey("w", modifierFlags: .command)
        checkDock(.accessory)
    }

    func testSeparateSummaryStillOpensDashboard() {
        let app = launch()
        XCTAssertTrue(app.buttons["batteryDetails"].waitForExistence(timeout: 5))
        app.typeKey("w", modifierFlags: .command)
        checkDock(.regular)
        showSummary(app)
        XCTAssertFalse(app.buttons["openBatterySettings"].exists)
        app.buttons["openPowerline"].click()
        XCTAssertTrue(app.buttons["batteryDetails"].waitForExistence(timeout: 5))
    }
}
