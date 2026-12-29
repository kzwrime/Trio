#if DEBUG
import AppKit
import AVFoundation
import Carbon.HIToolbox
import ScreenCaptureKit
import SwiftUI
import TrioCore

@MainActor
final class Harness: NSObject, NSApplicationDelegate {
    private let mode: String
    private let report: URL
    private let preferences = Preferences()
    private let registry = WindowRegistry()
    private let capturer = ScreenCapturer()
    private let pins = PinController()
    private lazy var clipboard = ClipboardService(preferences: preferences, isIsolated: true)
    private lazy var clipboardPanel = ClipboardPanelController(service: clipboard)
    private lazy var switcher = SwitcherController(registry: registry, capturer: capturer)
    private lazy var capture = CaptureController(capturer: capturer)
    private let board = NSPasteboard(name: .init("local.trio.harness"))
    private var monitor: PasteboardMonitor?
    private var received: [ClipboardEntry] = []
    private var fixtureWindow: NSWindow?

    init(mode: String) {
        self.mode = mode
        report = URL(fileURLWithPath: ProcessInfo.processInfo.environment["TRIO_REPORT"] ?? "/tmp/trio-harness.txt")
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        capture.onPin = { [weak self] in self?.pins.pin($0, scale: $1, frame: $2) }
        switch mode {
        case "switcher": showSwitcher()
        case "clipboard":
            seedClipboard()
            clipboardPanel.toggle(eventTime: ProcessInfo.processInfo.systemUptime)
        case "capture": capture.show([fixtureCapture()], windows: [CGRect(x: 200, y: 200, width: 700, height: 460)])
        case "pin":
            let screen = NSScreen.main!.visibleFrame
            pins.pin(fixtureImage(size: CGSize(width: 520, height: 320), scale: 2), scale: 2, frame: CGRect(x: screen.midX - 260, y: screen.midY - 160, width: 520, height: 320))
        case "fixture": openFixtureWindows()
        case "focus": Task { await exerciseSwitcher() }
        case "looks": Task { await exerciseLooks() }
        case "scroll": Task { await exerciseScrollCapture() }
        case "windows": Task { await listWindows() }
        case "live": Task { await exerciseLiveScroll() }
        case "record": Task { await exerciseRecording() }
        case "redaction": Task { await showRedactions() }
        case "gallery": Task { await gallery() }
        case "bench": Task { await benchmark() }
        case "monitor": Task { await exerciseMonitor() }
        case "settings": Task { await measureSettings() }
        default: NSApp.terminate(nil)
        }
    }

    private static func stateFile(_ processIdentifier: pid_t) -> URL {
        URL(fileURLWithPath: ProcessInfo.processInfo.environment["TRIO_STATE"] ?? "/tmp/trio-fixture-state").appendingPathExtension("\(processIdentifier)")
    }
    private var fixtureWindows: [NSWindow] = []
    private let hotKeys = HotKeyCenter()

    private func openFixtureWindows() {
        NSApp.setActivationPolicy(.regular)
        for (index, title) in ["Alpha", "Beta", "Gamma", "Hidden Tab", "Minimized"].enumerated() {
            let window = NSWindow(contentRect: CGRect(x: 160 + index * 50, y: 320 - index * 30, width: 420, height: 260), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            window.title = title
            window.isReleasedWhenClosed = false
            window.tabbingMode = title == "Gamma" || title == "Hidden Tab" ? .preferred : .disallowed
            fixtureWindows.append(window)
        }
        for index in [0, 1, 2, 4] { fixtureWindows[index].orderFront(nil) }
        fixtureWindows[2].addTabbedWindow(fixtureWindows[3], ordered: .above)
        fixtureWindows[2].tabGroup?.selectedWindow = fixtureWindows[2]
        fixtureWindows[4].miniaturize(nil)
        NSApp.activate()
        Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { _ in
            MainActor.assumeIsolated {
                let title = NSApp.isActive ? self.fixtureWindows.first { $0.isKeyWindow }?.title ?? "none" : "inactive"
                try? title.write(to: Self.stateFile(ProcessInfo.processInfo.processIdentifier), atomically: true, encoding: .utf8)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 300) { NSApp.terminate(nil) }
    }

    private func post(_ key: CGKeyCode, down: Bool, flags: CGEventFlags) {
        let event = CGEvent(keyboardEventSource: CGEventSource(stateID: .hidSystemState), virtualKey: key, keyDown: down)
        event?.flags = flags
        event?.post(tap: .cghidEventTap)
    }

    private func pause(_ milliseconds: UInt64) async { try? await Task.sleep(nanoseconds: milliseconds * 1_000_000) }

    /// Real mouse events clear the synthetic modifier state, so wait until nobody is using the Mac.
    private func waitForIdle() async {
        let began = ProcessInfo.processInfo.systemUptime
        while ProcessInfo.processInfo.systemUptime - began < 60 {
            let idle = [CGEventType.mouseMoved, .leftMouseDown, .scrollWheel].map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }.min() ?? 0
            if idle > 1.5 { return }
            await pause(100)
        }
    }

    private func exerciseSwitcher() async {
        var lines = ["accessibility \(AXIsProcessTrusted()), screen capture \(ScreenCapturer.isAuthorized)"]
        func check(_ label: String, _ passed: Bool, _ detail: String = "") { lines.append("\(passed ? "PASS" : "FAIL") \(label) \(detail)") }
        let original = NSWorkspace.shared.frontmostApplication
        let shortcut = Shortcut(kVK_F18, optionKey)
        hotKeys.onPress = { [weak self] _, time in self?.switcher.press(reversed: false, sameApplicationOnly: false, holding: shortcut.holdFlags, eventTime: time) }
        hotKeys.onRelease = { [weak self] _ in self?.switcher.release() }
        let began = ProcessInfo.processInfo.systemUptime
        var traces: [String] = []
        switcher.trace = { traces.append(String(format: "   %.3f ", ProcessInfo.processInfo.systemUptime - began) + $0) }
        hotKeys.apply([.switchApplicationWindows: shortcut])
        check("hot key registered", hotKeys.failed.isEmpty)
        switcher.hotKeyCodes = [UInt32(kVK_F18)]
        switcher.parksOnDoubleTap = false
        switcher.prewarm()
        registry.start()
        await pause(1_500)
        guard let fixture = NSRunningApplication.runningApplications(withBundleIdentifier: "local.trio.harness").first(where: { $0.activationPolicy == .regular }) else { return write(lines + ["FAIL fixture is not running"]) }

        let titles = registry.windows(sameApplicationOnly: false).windows.filter { $0.processIdentifier == fixture.processIdentifier }.map(\.title)
        check("separate windows, background tab hidden", Set(titles) == ["Alpha", "Beta", "Gamma", "Minimized"] && titles.count == 4, "\(titles.sorted())")

        for (round, target) in ["Alpha", "Beta", "Gamma", "Minimized", "Alpha", "Beta", "Alpha", "Beta"].enumerated() {
            if round == 5, let other = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first {
                other.activate()
                await pause(500)
            }
            await waitForIdle()
            let (windows, startsOnCurrent) = registry.windows(sameApplicationOnly: false)
            guard let index = windows.firstIndex(where: { $0.title == target && $0.processIdentifier == fixture.processIdentifier }) else { check("switch to \(target)", false, "not listed"); continue }
            let presses = startsOnCurrent ? (index == 0 ? windows.count : index) : index + 1
            let openedBefore = switcher.openCount
            post(CGKeyCode(kVK_Option), down: true, flags: .maskAlternate)
            await pause(round >= 4 ? 1 : 20)
            for _ in 0..<presses {
                post(CGKeyCode(kVK_F18), down: true, flags: [.maskAlternate, .maskSecondaryFn])
                await pause(12)
                post(CGKeyCode(kVK_F18), down: false, flags: [.maskAlternate, .maskSecondaryFn])
                await pause(12)
            }
            let opened = switcher.isActive
            if round == 0 {
                let opened = ProcessInfo.processInfo.systemUptime
                let wanted = windows.filter { !$0.isMinimized }.count
                while switcher.previewCount < wanted, ProcessInfo.processInfo.systemUptime - opened < 3 { await pause(20) }
                lines.append(String(format: "   previews settled after %.0f ms", (ProcessInfo.processInfo.systemUptime - opened) * 1_000))
                let expected = windows.filter { !$0.isMinimized }.count
                let withoutPreview = windows.filter { !$0.isMinimized && !switcher.hasPreview($0.identifier) }
                lines.append("   no preview: " + withoutPreview.map { "\($0.applicationName) \(Int($0.frame.width))x\(Int($0.frame.height)) spaces \(ServerWindow.spaces(of: $0.identifier).count) here \(!ServerWindow.spaces(of: $0.identifier).isDisjoint(with: ServerWindow.currentSpaces()))" }.joined(separator: "; "))
                check("window previews", switcher.previewCount == expected, "\(switcher.previewCount) of \(expected)")
            }
            traces.append(String(format: "   %.3f option released", ProcessInfo.processInfo.systemUptime - began))
            let released = DispatchTime.now().uptimeNanoseconds
            post(CGKeyCode(kVK_Option), down: false, flags: [])
            var state = ""
            var elapsed = 0.0
            while elapsed < 900 {
                await pause(10)
                state = (try? String(contentsOf: Self.stateFile(fixture.processIdentifier), encoding: .utf8)) ?? ""
                elapsed = Double(DispatchTime.now().uptimeNanoseconds - released) / 1e6
                if state == target { break }
            }
            await pause(250)
            state = (try? String(contentsOf: Self.stateFile(fixture.processIdentifier), encoding: .utf8)) ?? ""
            check("switch to \(target)", opened && !switcher.isActive && state == target && switcher.openCount == openedBefore + 1, "opened \(switcher.openCount - openedBefore)x, presses \(presses), focused \(state), \(Int(elapsed)) ms")
            lines += traces
            traces.removeAll()
        }
        func state() -> String { (try? String(contentsOf: Self.stateFile(fixture.processIdentifier), encoding: .utf8)) ?? "" }
        func tap(_ code: Int, _ flags: CGEventFlags = []) async {
            post(CGKeyCode(code), down: true, flags: flags)
            post(CGKeyCode(code), down: false, flags: flags)
            await pause(60)
        }
        func hold(presses: Int) async {
            post(CGKeyCode(kVK_Option), down: true, flags: .maskAlternate)
            await pause(20)
            for _ in 0..<presses {
                post(CGKeyCode(kVK_F18), down: true, flags: [.maskAlternate, .maskSecondaryFn])
                await pause(12)
                post(CGKeyCode(kVK_F18), down: false, flags: [.maskAlternate, .maskSecondaryFn])
                await pause(40)
            }
        }
        for style in SwitcherStyle.allCases {
            switcher.style = style
            let target = style == .list ? "Beta" : "Minimized"
            if style == .thumbnails { NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.activate(); await pause(500) }
            await waitForIdle()
            post(CGKeyCode(kVK_Option), down: true, flags: .maskAlternate)
            await pause(20)
            post(CGKeyCode(kVK_F18), down: true, flags: [.maskAlternate, .maskSecondaryFn])
            await pause(12)
            post(CGKeyCode(kVK_F18), down: false, flags: [.maskAlternate, .maskSecondaryFn])
            await pause(120)
            for code in style == .list ? [kVK_ANSI_B, kVK_ANSI_E, kVK_ANSI_T] : [kVK_ANSI_M, kVK_ANSI_I, kVK_ANSI_N] {
                post(CGKeyCode(code), down: true, flags: .maskAlternate)
                post(CGKeyCode(code), down: false, flags: .maskAlternate)
                await pause(30)
            }
            let query = switcher.query
            post(CGKeyCode(kVK_Option), down: false, flags: [])
            await pause(300)
            check("typing in \(style.rawValue) keeps the panel open", switcher.isActive && switcher.isParked && switcher.titles == [target], "query \(query), \(switcher.titles)")
            await tap(kVK_Return)
            await pause(600)
            check("return switches", !switcher.isActive && state() == target, "focused \(state())")
        }

        switcher.style = .list
        await waitForIdle()
        await hold(presses: 1)
        await tap(kVK_Space, .maskAlternate)
        post(CGKeyCode(kVK_Option), down: false, flags: [])
        await pause(300)
        check("space parks", switcher.isActive && switcher.isParked)
        let first = switcher.selectedTitle
        await tap(kVK_DownArrow)
        let second = switcher.selectedTitle
        await tap(kVK_Tab)
        let third = switcher.selectedTitle
        await tap(kVK_UpArrow)
        check("arrows and tab move while parked", first != second && second != third && switcher.selectedTitle == second && switcher.isActive, "\(first ?? "-") > \(second ?? "-") > \(third ?? "-")")
        for code in [kVK_ANSI_B, kVK_ANSI_E, kVK_ANSI_T] { await tap(code) }
        let editor = switcher.window.firstResponder as? NSTextView
        check("typing works while parked", switcher.query == "bet" && switcher.titles == ["Beta"], "query \(switcher.query), field \(editor?.string ?? "-"), composing \(editor?.hasMarkedText() == true), source \(editor?.inputContext?.selectedKeyboardInputSource ?? "-")")
        await tap(kVK_Escape)
        check("escape first clears the search", switcher.isActive && switcher.query.isEmpty)
        await tap(kVK_Escape)
        check("escape then closes", !switcher.isActive)

        await waitForIdle()
        switcher.parksOnDoubleTap = true
        await hold(presses: 2)
        post(CGKeyCode(kVK_Option), down: false, flags: [])
        await pause(300)
        check("a quick double tab parks in the search field", switcher.isActive && switcher.isParked && switcher.window.firstResponder is NSText)
        switcher.cancel()

        await waitForIdle()
        await hold(presses: 1)
        await pause(300)
        post(CGKeyCode(kVK_F18), down: true, flags: [.maskAlternate, .maskSecondaryFn])
        post(CGKeyCode(kVK_F18), down: false, flags: [.maskAlternate, .maskSecondaryFn])
        await pause(60)
        post(CGKeyCode(kVK_Option), down: false, flags: [])
        await pause(500)
        check("a slow second tab still switches on release", !switcher.isActive)

        NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.activate()
        await pause(500)
        await waitForIdle()
        switcher.peekDelay = 1
        await hold(presses: 1)
        for code in [kVK_ANSI_B, kVK_ANSI_E, kVK_ANSI_T] { await tap(code, .maskAlternate) }
        post(CGKeyCode(kVK_Option), down: false, flags: [])
        await pause(500)
        let early = switcher.isPeeking
        await pause(1_300)
        check("resting on a window shows it", !early && switcher.isPeeking && switcher.isActive && state() == "inactive", "\(switcher.titles), focused \(state())")
        switcher.cancel()
        await pause(100)
        check("the preview leaves with the panel", !switcher.isPeeking)
        lines.append("panel: \(LatencyMeter.shared.summary(.switcher))")
        fixture.terminate()
        original?.activate()
        await pause(200)
        write(lines)
    }

    private func cornerColor(_ image: CGImage) -> [Int] {
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        if let crop = image.cropping(to: CGRect(x: 30, y: 30, width: 8, height: 8)) { context?.draw(crop, in: CGRect(x: 0, y: 0, width: 1, height: 1)) }
        return pixel.prefix(3).map(Int.init)
    }

    private func exerciseRecording() async {
        var lines = ["screen capture \(ScreenCapturer.isAuthorized)"]
        func check(_ label: String, _ passed: Bool, _ detail: String = "") { lines.append("\(passed ? "PASS" : "FAIL") \(label) \(detail)") }
        let screen = NSScreen.main!
        let window = NSWindow(contentRect: CGRect(x: screen.visibleFrame.midX - 300, y: screen.visibleFrame.midY - 200, width: 600, height: 400), styleMask: [.borderless], backing: .buffered, defer: false)
        window.level = .floating
        window.isReleasedWhenClosed = false
        window.backgroundColor = NSColor(srgbRed: 0.2, green: 0.6, blue: 0.4, alpha: 1)
        let text = NSTextField(labelWithString: "0")
        text.font = .monospacedDigitSystemFont(ofSize: 60, weight: .bold)
        text.frame = CGRect(x: 40, y: 150, width: 520, height: 80)
        window.contentView?.addSubview(text)
        window.orderFrontRegardless()
        fixtureWindow = window
        await pause(300)
        let recorder = RecordingController(capturer: capturer)
        recorder.folder = report.deletingLastPathComponent().appendingPathComponent("recordings", isDirectory: true)
        var failure: Error?
        recorder.onFailure = { failure = $0 }

        for (label, quality, audio) in [("moving", RecordingPlan.Quality.balanced, true), ("still", .compact, false)] {
            recorder.quality = quality
            recorder.recordsAudio = audio
            recorder.begin(window.frame, on: screen)
            let asked = ProcessInfo.processInfo.systemUptime
            while recorder.state == .starting, ProcessInfo.processInfo.systemUptime - asked < 5 { await pause(10) }
            guard recorder.state == .recording else { check("\(label) starts", false, String(describing: failure)); continue }
            lines.append(String(format: "   started after %.0f ms", (ProcessInfo.processInfo.systemUptime - asked) * 1_000))
            let began = ProcessInfo.processInfo.systemUptime
            while ProcessInfo.processInfo.systemUptime - began < 4 {
                if audio { text.stringValue = String(format: "%.2f", ProcessInfo.processInfo.systemUptime - began) }
                await pause(16)
            }
            if audio {
                await snapshot("record-controls")
                capturer.hiddenWindows = { recorder.windowIdentifiers }
                if let panel = NSApp.windows.first(where: { $0.level == .popUpMenu && $0.isVisible }),
                   let still = try? await capturer.captureDisplays().first(where: { $0.screen == screen }) {
                    let area = panel.frame.insetBy(dx: 60, dy: 12)
                    let crop = still.image.cropping(to: CGRect(x: (area.minX - screen.frame.minX) * still.scale, y: (screen.frame.maxY - area.maxY) * still.scale, width: area.width * still.scale, height: area.height * still.scale))
                    let behind = try? await capturer.region(area, on: screen, excluding: recorder.windowIdentifiers)()
                    let front = try? await capturer.region(area, on: screen, excluding: [])()
                    let colours = [crop, behind, front].map { $0.map(cornerColor) ?? [] }
                    check("stills leave the recording controls out", colours[0] == colours[1] && colours[0] != colours[2], "\(colours)")
                }
                capturer.hiddenWindows = { [] }
            }
            let length = ProcessInfo.processInfo.systemUptime - began
            await withCheckedContinuation { continuation in recorder.stop { continuation.resume() } }
            guard recorder.state == .finished, let url = recorder.output else { check("\(label) saves", false, String(describing: failure)); continue }
            let asset = AVURLAsset(url: url)
            let duration = (try? await asset.load(.duration).seconds) ?? 0
            let videoTracks = (try? await asset.loadTracks(withMediaType: .video)) ?? []
            let audioTracks = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
            let size = (try? await videoTracks.first?.load(.naturalSize)) ?? .zero
            let format = try? await videoTracks.first?.load(.formatDescriptions).first
            func tag(_ key: CFString) -> String { format.flatMap { CMFormatDescriptionGetExtension($0, extensionKey: key) }.map { "\($0)" } ?? "none" }
            lines.append("   file tags: \(tag(kCMFormatDescriptionExtension_ColorPrimaries)) \(tag(kCMFormatDescriptionExtension_TransferFunction)) \(tag(kCMFormatDescriptionExtension_YCbCrMatrix)); captured: \(RecordingWriter.capturedTags)")
            let bytes = (try? Data(contentsOf: url).count) ?? 0
            let plan = RecordingPlan(size: window.frame.size, scale: screen.backingScaleFactor, quality: quality)
            check("\(label) length", abs(duration - length) < 0.4, String(format: "%.2f of %.2f s", duration, length))
            check("\(label) size", size == CGSize(width: plan.width, height: plan.height), "\(size)")
            check("\(label) audio track", audioTracks.isEmpty == !audio)
            check("\(label) is compressed", bytes > 0 && Double(bytes) * 8 < Double(plan.bitRate) * max(duration, 1) * 1.5, "\(bytes / 1_024) KB, limit \(plan.bitRate / 1_000) kbps")
            let generator = AVAssetImageGenerator(asset: asset)
            generator.requestedTimeToleranceAfter = .zero
            generator.requestedTimeToleranceBefore = .zero
            if let image = try? await generator.image(at: CMTime(seconds: 2, preferredTimescale: 600)).image {
                let shown = (try? await capturer.region(window.frame, on: screen, excluding: []))
                let reference = try? await shown?()
                let (got, wanted) = (cornerColor(image), reference.map(cornerColor) ?? [])
                let error = zip(got, wanted).map { abs($0 - $1) }.max() ?? 255
                check("\(label) colour", error <= 8, "recorded \(got), on screen \(wanted), \(image.colorSpace?.name as String? ?? "unnamed")")
                try? ImageExport.png(image, scale: 1)?.write(to: report.deletingLastPathComponent().appendingPathComponent("record-\(label).png"))
            } else { check("\(label) can be decoded", false) }
            if audio { await snapshot("record-finished") }
        }

        let files = { (try? FileManager.default.contentsOfDirectory(atPath: recorder.folder.path).count) ?? 0 }
        let before = files()
        recorder.begin(window.frame, on: screen)
        recorder.discard()
        await pause(1_500)
        check("cancelling while starting leaves nothing", recorder.state == .idle && files() == before)
        recorder.begin(window.frame, on: screen)
        while recorder.state == .starting { await pause(10) }
        await pause(500)
        recorder.discard()
        while recorder.isBusy { await pause(20) }
        await pause(1_000)
        check("discarding removes the file", recorder.state == .idle && files() == before)
        failure = nil
        recorder.begin(window.frame, on: screen)
        while recorder.state == .starting { await Task.yield() }
        recorder.discard()
        while recorder.isBusy { await pause(20) }
        await pause(1_000)
        check("discarding right after the start is silent and leaves nothing", failure == nil && recorder.state == .idle && files() == before, String(describing: failure))
        write(lines)
    }

    private func exerciseScrollCapture() async {
        var lines = ["screen capture \(ScreenCapturer.isAuthorized)"]
        func check(_ label: String, _ passed: Bool, _ detail: String = "") { lines.append("\(passed ? "PASS" : "FAIL") \(label) \(detail)") }
        let screen = NSScreen.main!
        let size = CGSize(width: 520, height: 400)
        let document = NSTextView(frame: CGRect(x: 0, y: 0, width: size.width, height: 2_000))
        document.string = (1...140).map { "第 \($0) 行　示例内容 \($0 * 7919 % 10_007)" }.joined(separator: "\n")
        document.font = .systemFont(ofSize: 14)
        document.sizeToFit()
        let scroll = NSScrollView(frame: CGRect(origin: .zero, size: size))
        scroll.documentView = document
        scroll.hasVerticalScroller = true
        let window = NSWindow(contentRect: CGRect(x: screen.visibleFrame.midX - 260, y: screen.visibleFrame.midY - 150, width: size.width, height: size.height), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = scroll
        window.level = .modalPanel
        window.isReleasedWhenClosed = false
        window.orderFrontRegardless()
        fixtureWindow = window
        await pause(400)

        func top() -> CGFloat { scroll.contentView.bounds.minY }
        let controller = ScrollCaptureController(capturer: capturer)
        var failure: Error?
        var stitched: CGImage?
        controller.onFailure = { failure = $0 }
        controller.onPin = { image, _ in stitched = image }
        var arrived = 0
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { arrived += 1; return $0 }
        defer { monitor.map(NSEvent.removeMonitor) }
        for step in 0..<10 {
            CGEvent(mouseEventSource: CGEventSource(stateID: .hidSystemState), mouseType: .mouseMoved, mouseCursorPosition: CGPoint(x: 40 + step, y: 300), mouseButton: .left)?.post(tap: .cghidEventTap)
            await pause(20)
        }
        await pause(UInt64(ProcessInfo.processInfo.environment["TRIO_SETTLE"] ?? "") ?? 300)
        controller.begin(window.convertToScreen(scroll.frame), on: screen)
        await pause(500)
        await snapshot("scroll-controls")
        let end = scroll.contentView.constrainBoundsRect(CGRect(x: 0, y: 99_999, width: size.width, height: size.height)).minY.rounded()
        func wheel(_ lines: Int32) {
            CGEvent(scrollWheelEvent2Source: CGEventSource(stateID: .hidSystemState), units: .line, wheelCount: 1, wheel1: lines, wheel2: 0, wheel3: 0)?.post(tap: .cghidEventTap)
        }
        await pause(1_000)
        lines.append("   \(arrived) events in \(controller.outcomes.count) frames")
        let centre = CGEvent(source: nil)!.location
        let stack = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []).filter { CGRect(dictionaryRepresentation: $0["kCGWindowBounds"] as! CFDictionary)!.contains(centre) }.prefix(7)
        lines.append("   under the pointer: " + stack.map { "\($0["kCGWindowLayer"]!) \($0["kCGWindowOwnerName"] ?? "")" }.joined(separator: " > "))
        check("scrolls by itself", controller.mode == .automatic && top() > 60, "\(Int(top())) points after 1.5 s")
        let inside = CGEvent(source: nil)!.location
        func click() {
            for type in [CGEventType.leftMouseDown, .leftMouseUp] { CGEvent(mouseEventSource: CGEventSource(stateID: .hidSystemState), mouseType: type, mouseCursorPosition: inside, mouseButton: .left)?.post(tap: .cghidEventTap) }
        }
        click()
        await pause(400)
        let paused = top()
        lines.append("   at pause height \(controller.height) expected \(Int((paused + 400) * 2))")
        await pause(500)
        check("click pauses", controller.mode == .paused && top() == paused)
        await snapshot("scroll-paused")
        for _ in 0..<12 { wheel(-9); await pause(16) }
        await pause(900)
        let byWheel = top()
        check("a violent wheel takes over without losing the match", controller.mode == .manual && byWheel != paused && !controller.outcomes.contains { $0.hasPrefix("lost") }, "moved \(Int(byWheel - paused))")
        click()
        await pause(200)
        CGWarpMouseCursorPosition(CGPoint(x: 20, y: 200))
        await pause(400)
        let left = top()
        await pause(500)
        check("leaving the region holds", top() == left && controller.mode == .automatic)
        CGWarpMouseCursorPosition(inside)
        let began = ProcessInfo.processInfo.systemUptime
        while controller.mode == .automatic, ProcessInfo.processInfo.systemUptime - began < 25 { await pause(50) }
        check("stops at the bottom", controller.mode == .ended && abs(top() - end) < 1, "\(controller.mode), \(Int(top())) of \(Int(end)) in \(Int(ProcessInfo.processInfo.systemUptime - began)) s")
        lines.append("   \(controller.outcomes.count) frames: " + controller.outcomes.filter { !$0.hasPrefix("extended") && !$0.hasPrefix("unchanged") }.prefix(20).joined(separator: ", "))
        let expected = Int(((end + size.height) * screen.backingScaleFactor).rounded())
        check("capture keeps running", controller.isActive && failure == nil, "\(failure.map(String.init(describing:)) ?? "")")
        check("stitched height matches the document", controller.height == expected, "\(controller.height) of \(expected)")
        if let button = NSApp.windows.first(where: { $0.level == .popUpMenu && $0.isVisible }) { key("p", code: 35, modifiers: .command, in: button) }
        await pause(500)
        check("finishing hands over the image", stitched?.height == expected && !controller.isActive)
        if let stitched { try? ImageExport.png(stitched, scale: 2)?.write(to: report.deletingLastPathComponent().appendingPathComponent("scroll-result.png")) }
        write(lines)
    }

    private func listWindows() async {
        registry.start()
        await pause(2_500)
        write(registry.windows(sameApplicationOnly: false).windows.map { "\($0.identifier) \($0.applicationName) | \($0.title) | \($0.frame)" })
    }

    /// Runs a long screenshot over a window of another app and keeps the frames around every lost match.
    private func exerciseLiveScroll() async {
        let environment = ProcessInfo.processInfo.environment
        func number(_ name: String, _ fallback: Double) -> Double { environment[name].flatMap(Double.init) ?? fallback }
        let folder = report.deletingPathExtension()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var lines: [String] = []
        let owner = pid_t(number("TRIO_PID", 0))
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let bounds = list.filter { $0["kCGWindowOwnerPID"] as? pid_t == owner && $0["kCGWindowLayer"] as? Int == 0 }
            .compactMap { CGRect(dictionaryRepresentation: $0["kCGWindowBounds"] as! CFDictionary) }.first { $0.width > 300 && $0.height > 300 }
        guard let bounds else { return write(["FAIL no window for \(owner)"]) }
        NSRunningApplication(processIdentifier: owner)?.activate(options: [])
        await pause(700)
        let insets = (environment["TRIO_INSETS"] ?? "120,20,120,20").split(separator: ",").compactMap { Double($0) }
        let area = CGRect(x: bounds.minX + insets[1], y: bounds.minY + insets[0], width: bounds.width - insets[1] - insets[3], height: bounds.height - insets[0] - insets[2])
        let region = Geometry.flipped(area, primaryHeight: NSScreen.primaryHeight)
        guard let screen = NSScreen.screens.first(where: { $0.frame.intersects(region) }) else { return write(["FAIL no screen"]) }
        let centre = CGPoint(x: area.minX + area.width * 0.6, y: area.midY)
        CGEvent(mouseEventSource: CGEventSource(stateID: .hidSystemState), mouseType: .mouseMoved, mouseCursorPosition: centre, mouseButton: .left)?.post(tap: .cghidEventTap)
        let rewinder = ScrollDriver()
        _ = rewinder.start(in: area, excluding: .null)
        var up = number("TRIO_UP", 0)
        while up > 0 {
            rewinder.scroll(by: -200)
            up -= 200
            await pause(12)
        }
        await pause(300)
        rewinder.movePointer(to: CGPoint(x: area.minX + area.width * number("TRIO_X", 0.5), y: area.minY + area.height * number("TRIO_Y", 0.5)))
        await pause(300)
        rewinder.stop()
        await pause(1_500)

        let controller = ScrollCaptureController(capturer: capturer)
        var previous: CGImage?
        var wasLost = false
        var saved = 0
        var kept: [(String, CGImage)] = []
        let began = ProcessInfo.processInfo.systemUptime
        var status = ""
        controller.onFrame = { image, outcome, position in
            let time = String(format: "%.2f", ProcessInfo.processInfo.systemUptime - began)
            let isLost = outcome == .lost
            let next = "\(outcome) \(controller.pacing)"
            if next != status, isLost || wasLost || !next.hasPrefix("extended") && !next.hasPrefix("unchanged") { lines.append("   \(time) s at \(position): \(next)") }
            status = next
            if isLost, !wasLost, let previous, saved < 12 {
                kept += [("\(saved)-before", previous), ("\(saved)-after", image)]
                saved += 1
            }
            if !isLost { previous = image }
            wasLost = isLost
        }
        var stitched: CGImage?
        var failure: Error?
        controller.onPin = { image, _ in stitched = image }
        controller.onFailure = { failure = $0 }
        controller.begin(region, on: screen)
        let limit = number("TRIO_SECONDS", 20)
        while ProcessInfo.processInfo.systemUptime - began < limit, controller.isActive, controller.mode == .automatic { await pause(50) }
        let elapsed = ProcessInfo.processInfo.systemUptime - began
        let losses = controller.outcomes.filter { $0.hasPrefix("lost") }.count
        lines.insert(String(format: "%@ after %.1f s, height %d of region %d, %d frames, %d lost, %d breaks %@", controller.pacing, elapsed, controller.height, Int(area.height * screen.backingScaleFactor), controller.outcomes.count, losses, saved, failure.map(String.init(describing:)) ?? ""), at: 0)
        if let button = NSApp.windows.first(where: { $0.level == .popUpMenu && $0.isVisible }) { key("p", code: 35, modifiers: .command, in: button) }
        await pause(1_500)
        for (name, image) in kept { try? ImageExport.png(image, scale: 1)?.write(to: folder.appendingPathComponent("\(name).png")) }
        if let stitched { try? ImageExport.png(stitched, scale: 1)?.write(to: folder.appendingPathComponent("result.png")) }
        write(lines)
    }

    private func galleryOfSwitchers() async {
        let windows = fixtureWindows(9)
        for (name, style, query, shown) in [("switcher-grid", SwitcherStyle.thumbnails, "", windows), ("switcher-list", .list, "", windows), ("switcher-search", .list, "saf", Array(windows[2...3])), ("switcher-grid-search", .thumbnails, "saf", Array(windows[2...3]))] {
            let view = SwitcherView()
            let images = Dictionary(uniqueKeysWithValues: windows.prefix(6).map { ($0.identifier, fixtureImage(size: CGSize(width: 400, height: 250), scale: 1, hue: CGFloat($0.identifier) / 9)) })
            let size = view.load(shown, images: images, available: NSScreen.main!.visibleFrame.size, style: style, capacity: windows.count)
            view.search.stringValue = query
            view.setParked(!query.isEmpty)
            view.highlight(1)
            let panel = OverlayPanel(level: .popUpMenu)
            panel.contentView = Appearance.surface(containing: view, cornerRadius: 26)
            panel.setFrame(CGRect(origin: CGPoint(x: NSScreen.main!.visibleFrame.midX - size.width / 2, y: NSScreen.main!.visibleFrame.midY - size.height / 2), size: size), display: true)
            panel.orderFrontRegardless()
            await snapshot(name)
            panel.orderOut(nil)
        }
    }

    private func showSwitcher() {
        let view = SwitcherView()
        let windows = fixtureWindows(9)
        let images = Dictionary(uniqueKeysWithValues: windows.prefix(6).map { ($0.identifier, fixtureImage(size: CGSize(width: 400, height: 250), scale: 1, hue: CGFloat($0.identifier) / 9)) })
        let size = view.load(windows, images: images, available: NSScreen.main!.visibleFrame.size)
        view.highlight(1)
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = "Switcher"
        window.titlebarAppearsTransparent = true
        window.contentView = Appearance.surface(containing: view, cornerRadius: 26)
        window.center()
        window.makeKeyAndOrderFront(nil)
        fixtureWindow = window
    }

    private func fixtureWindows(_ count: Int) -> [SwitchableWindow] {
        let samples = [
            ("com.apple.finder", "访达", "下载"), ("com.apple.finder", "访达", "项目文档"), ("com.apple.Safari", "Safari 浏览器", "Apple 开发者文档"),
            ("com.apple.Safari", "Safari 浏览器", "一个非常非常长的网页标题，用来检查截断效果是否正确"), ("com.apple.TextEdit", "文本编辑", "会议记录.txt"),
            ("com.apple.Terminal", "终端", "trio — zsh — 120×40"), ("com.apple.mail", "邮件", "收件箱"), ("com.apple.Notes", "备忘录", "购物清单"), ("com.apple.iCal", "日历", "日历"),
        ]
        return (0..<count).map { index in
            let sample = samples[index % samples.count]
            let icon = NSWorkspace.shared.urlForApplication(withBundleIdentifier: sample.0).map { NSWorkspace.shared.icon(forFile: $0.path) }
            return SwitchableWindow(identifier: CGWindowID(index + 1), processIdentifier: 0, applicationName: sample.1, icon: icon, title: sample.2, isMinimized: index == 7, frame: .zero)
        }
    }

    private func seedClipboard() {
        let texts = ["第一条示例文字", "https://developer.apple.com/design/human-interface-guidelines", "func greet(name: String) -> String {\n    \"Hello, \\(name)\"\n}", "多行文字用来检查两行显示与截断效果，这里需要足够长的内容才能看出换行之后的样子，以及末尾是否正确地省略。"]
        for (index, text) in texts.enumerated() {
            clipboard.accept(ClipboardEntry(items: [["public.utf8-plain-text": Data(text.utf8)]], sourceName: "文本编辑", createdAt: Date(timeIntervalSinceNow: Double(index - 9) * 400))!)
        }
        let png = ImageExport.png(fixtureImage(size: CGSize(width: 320, height: 200), scale: 2), scale: 2)!
        clipboard.accept(ClipboardEntry(items: [["public.png": png]], sourceName: "预览")!)
        clipboard.accept(ClipboardEntry(items: [["public.file-url": Data("file:///tmp/report.pdf".utf8)]], sourceName: "访达")!)
        clipboard.togglePin(clipboard.history.entries[3].id)
    }

    private func fixtureCapture() -> DisplayCapture {
        let screen = NSScreen.main!
        return DisplayCapture(screen: screen, image: fixtureImage(size: screen.frame.size, scale: screen.backingScaleFactor), scale: screen.backingScaleFactor)
    }

    private func fixtureImage(size: CGSize, scale: CGFloat, hue: CGFloat = 0.6) -> CGImage {
        let context = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.displayP3)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.scaleBy(x: scale, y: scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        NSColor(hue: hue, saturation: 0.25, brightness: 0.95, alpha: 1).setFill()
        CGRect(origin: .zero, size: size).fill()
        NSColor.white.setFill()
        NSBezierPath(roundedRect: CGRect(origin: .zero, size: size).insetBy(dx: size.width * 0.12, dy: size.height * 0.14), xRadius: 14, yRadius: 14).fill()
        let text = NSAttributedString(string: "示例内容 Sample 12345", attributes: [.font: NSFont.systemFont(ofSize: max(12, size.height / 18)), .foregroundColor: NSColor.darkGray])
        for row in 0..<6 { text.draw(at: CGPoint(x: size.width * 0.18, y: size.height * (0.22 + 0.1 * CGFloat(row)))) }
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()!
    }

    /// Composites only this process's windows, so shadows and edges show without the user's screen.
    private func composite(_ name: String, around rect: CGRect) async {
        await pause(400)
        guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true),
              let screen = NSScreen.main, let display = content.displays.first(where: { $0.displayID == screen.displayID }) else { return }
        let own = content.windows.filter { $0.owningApplication?.processID == ProcessInfo.processInfo.processIdentifier }
        let configuration = SCStreamConfiguration()
        configuration.sourceRect = CGRect(x: rect.minX - screen.frame.minX, y: screen.frame.maxY - rect.maxY, width: rect.width, height: rect.height)
        configuration.width = Int(rect.width * 2)
        configuration.height = Int(rect.height * 2)
        configuration.showsCursor = false
        guard let image = try? await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(display: display, including: own), configuration: configuration) else { return }
        try? ImageExport.png(image, scale: 2)?.write(to: report.deletingLastPathComponent().appendingPathComponent("\(name).png"))
    }

    private func exerciseLooks() async {
        let screen = NSScreen.main!.visibleFrame
        let backdrop = NSWindow(contentRect: screen, styleMask: [.borderless], backing: .buffered, defer: false)
        backdrop.level = .floating
        backdrop.isReleasedWhenClosed = false
        let windows = fixtureWindows(9)
        for (name, color, appearance) in [("light", NSColor(white: 0.93, alpha: 1), NSAppearance.Name.aqua), ("dark", NSColor(red: 0.13, green: 0.15, blue: 0.2, alpha: 1), .darkAqua)] {
            NSApp.appearance = NSAppearance(named: appearance)
            backdrop.backgroundColor = color
            backdrop.orderFrontRegardless()
            for style in SwitcherStyle.allCases {
                let view = SwitcherView()
                let images = Dictionary(uniqueKeysWithValues: windows.prefix(6).map { ($0.identifier, fixtureImage(size: CGSize(width: 400, height: 250), scale: 1, hue: CGFloat($0.identifier) / 9)) })
                let size = view.load(windows, images: images, available: screen.size, style: style, capacity: windows.count)
                view.highlight(1)
                view.setParked(style == .list)
                let panel = OverlayPanel(level: .popUpMenu)
                panel.contentView = Appearance.surface(containing: view, cornerRadius: 26)
                let frame = CGRect(x: (screen.midX - size.width / 2).rounded(), y: (screen.midY - size.height / 2).rounded(), width: size.width, height: size.height)
                panel.setFrame(frame, display: true)
                panel.orderFrontRegardless()
                await composite("look-\(style.rawValue)-\(name)", around: frame.insetBy(dx: -40, dy: -40))
                panel.orderOut(nil)
            }
        }
        NSApp.appearance = NSAppearance(named: .aqua)
        backdrop.backgroundColor = .white
        switcher.fixture = windows
        for style in [SwitcherStyle.thumbnails, .list] {
            switcher.style = style
            switcher.press(reversed: false, sameApplicationOnly: false, holding: [], eventTime: ProcessInfo.processInfo.systemUptime)
            if style == .list {
                switcher.type("s")
                await snapshot("shadow-parked", framing: true, only: switcher.window)
            }
            await snapshot("shadow-\(style.rawValue)", framing: true, only: switcher.window)
            switcher.cancel()
        }
        write(["PASS looks rendered"])
    }

    private func snapshot(_ name: String, framing: Bool = false, only: NSWindow? = nil) async {
        try? await Task.sleep(nanoseconds: 500_000_000)
        typealias Function = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return }
        let create = unsafeBitCast(symbol, to: Function.self)
        for (index, window) in NSApp.windows.filter({ (only == nil || $0 === only) && $0.isVisible && $0.frame.width > 60 && $0.className != "NSStatusBarWindow" }).enumerated() {
            guard let image = create(.null, CGWindowListOption.optionIncludingWindow.rawValue, UInt32(window.windowNumber), framing ? 0 : 1)?.takeRetainedValue() else { continue }
            try? ImageExport.png(image, scale: 2)?.write(to: report.deletingLastPathComponent().appendingPathComponent("\(name)-\(index).png"))
        }
    }

    private func mouse(_ type: NSEvent.EventType, _ point: CGPoint, in window: NSWindow, clicks: Int = 1) {
        let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!
        window.sendEvent(event)
    }

    private func drag(_ points: [CGPoint], in window: NSWindow) {
        mouse(.leftMouseDown, points[0], in: window)
        for point in points.dropFirst() { mouse(.leftMouseDragged, point, in: window) }
        mouse(.leftMouseUp, points[points.count - 1], in: window)
    }

    private func key(_ characters: String, code: UInt16, modifiers: NSEvent.ModifierFlags = [], in window: NSWindow) {
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
        if modifiers.contains(.command), window.performKeyEquivalent(with: event) { return }
        window.sendEvent(event)
    }

    private func panels(_ level: NSWindow.Level) -> [NSWindow] { NSApp.windows.filter { $0.isVisible && $0.level == level } }

    private func showRedactions() async {
        capture.show([fixtureCapture()], windows: [])
        guard let overlay = panels(.screenSaver).first, let canvas = canvas(in: overlay) else { return write(["FAIL overlay did not open"]) }
        drag([CGPoint(x: 260, y: 220), CGPoint(x: 700, y: 500), CGPoint(x: 1_300, y: 860)], in: overlay)
        key("6", code: 22, in: overlay)
        for (index, fill) in Redaction.Fill.allCases.enumerated() {
            let left = 300 + CGFloat(index) * 330
            canvas.setRedactionFill(fill)
            canvas.setRedactionArea(.brush)
            for (row, width) in [CGFloat(2), 4, 7].enumerated() {
                canvas.setLineWidth(width)
                drag((0..<50).map { CGPoint(x: left + CGFloat($0) * 5.6, y: 790 - CGFloat(row) * 90 + sin(CGFloat($0) / 6) * 10) }, in: overlay)
            }
            canvas.setRedactionArea(.rectangle)
            drag([CGPoint(x: left, y: 420), CGPoint(x: left + 100, y: 450), CGPoint(x: left + 280, y: 520)], in: overlay)
            drag([CGPoint(x: left, y: 350), CGPoint(x: left + 100, y: 360), CGPoint(x: left + 280, y: 380)], in: overlay)
        }
        canvas.setRedactionArea(.brush)
        canvas.setRedactionFill(.mosaic)
        await snapshot("redaction")
        write(["PASS redaction toolbar shown"])
    }

    private func canvas(in overlay: NSWindow) -> AnnotationCanvas? { overlay.contentView?.subviews.compactMap { $0 as? AnnotationCanvas }.first }

    private func gallery() async {
        var lines: [String] = []
        func check(_ label: String, _ passed: Bool) { lines.append("\(passed ? "PASS" : "FAIL") \(label)") }

        seedClipboard()
        clipboardPanel.toggle(eventTime: ProcessInfo.processInfo.systemUptime)
        panels(.popUpMenu).forEach { $0.sharingType = .readOnly }
        await snapshot("clipboard")
        check("clipboard rows fill the panel", clipboardPanel.narrowestRow > 380)
        clipboardPanel.close()
        await galleryOfSwitchers()

        switcher.fixture = fixtureWindows(4)
        func modifiers(_ flags: NSEvent.ModifierFlags) {
            switcher.window.sendEvent(NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: switcher.window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 58)!)
        }
        func press() { switcher.press(reversed: false, sameApplicationOnly: false, holding: .maskAlternate, eventTime: ProcessInfo.processInfo.systemUptime) }
        press()
        switcher.type("s")
        modifiers(.option)
        check("letters stay with the search while the modifier is held", switcher.isParked && switcher.capturesHotKeys)
        modifiers([])
        check("shortcuts work again once the parked switcher is let go", switcher.isParked && !switcher.capturesHotKeys)
        press()
        check("pressing the switcher again takes the letters back", switcher.isParked && switcher.capturesHotKeys)
        switcher.cancel()
        check("closing the switcher releases the shortcuts", !switcher.capturesHotKeys)

        switcher.parksOnDoubleTap = false
        let tapTime = ProcessInfo.processInfo.systemUptime
        switcher.press(reversed: false, sameApplicationOnly: false, holding: .maskAlternate, eventTime: tapTime)
        check("hidden switcher ignores mouse events until revealed", switcher.window.alphaValue == 0 && switcher.window.ignoresMouseEvents)
        switcher.press(reversed: false, sameApplicationOnly: false, holding: .maskAlternate, eventTime: tapTime + 0.05)
        modifiers([])
        check("quick double tab commits when double-tap parking is off", !switcher.isActive && !switcher.isParked)

        switcher.parksOnDoubleTap = true
        let reverseTime = ProcessInfo.processInfo.systemUptime
        switcher.press(reversed: false, sameApplicationOnly: false, holding: .maskAlternate, eventTime: reverseTime)
        switcher.press(reversed: true, sameApplicationOnly: false, holding: .maskAlternate, eventTime: reverseTime + 0.05)
        modifiers([])
        check("reversing on second press does not park", !switcher.isActive && !switcher.isParked)
        switcher.parksOnDoubleTap = false

        press()
        key(" ", code: UInt16(kVK_Space), modifiers: [], in: switcher.window)
        check("unmodified key after releasing modifier commits instead of parking", !switcher.isActive && !switcher.isParked)

        press()
        await pause(90)
        check("already-released modifier commits before revealing panel", !switcher.isActive && switcher.window.alphaValue == 0)

        switcher.press(reversed: false, sameApplicationOnly: false, holding: [], eventTime: ProcessInfo.processInfo.systemUptime)
        await pause(120)
        check("revealed switcher accepts mouse events", switcher.window.alphaValue == 1 && !switcher.window.ignoresMouseEvents)
        switcher.cancel()

        switcher.peekDelay = 0.4
        switcher.nextPeekDelay = 0.2
        press()
        switcher.park()
        await pause(250)
        let early = switcher.currentPeekDelay
        await pause(400)
        check("the first preview shortens the wait for the next", early == 0.4 && switcher.currentPeekDelay == 0.2)
        switcher.cancel()
        press()
        switcher.park()
        check("the next round starts with the full wait", switcher.currentPeekDelay == 0.4)
        switcher.cancel()
        switcher.peekDelay = 0

        let defaults = HotKeyAction.defaults
        check("the reversed switcher counts as taken", HotKeyAction.isTaken(Shortcut(kVK_Tab, optionKey | shiftKey), for: .record, in: defaults))
        check("a switcher whose reverse is in use is refused", HotKeyAction.isTaken(Shortcut(kVK_ANSI_B, optionKey), for: .switchWindows, in: defaults.merging([.record: Shortcut(kVK_ANSI_B, optionKey | shiftKey)]) { $1 }))
        check("free and unchanged shortcuts are accepted", !HotKeyAction.isTaken(Shortcut(kVK_ANSI_B, optionKey), for: .record, in: defaults) && defaults.allSatisfy { !HotKeyAction.isTaken($0.value, for: $0.key, in: defaults) })

        capture.show([fixtureCapture()], windows: [CGRect(x: 200, y: 200, width: 700, height: 460)])
        guard let overlay = panels(.screenSaver).first else { return write(["FAIL overlay did not open"]) }
        mouse(.mouseMoved, CGPoint(x: 400, y: 400), in: overlay)
        await snapshot("capture-hover")
        mouse(.leftMouseDown, CGPoint(x: 400, y: 400), in: overlay)
        mouse(.leftMouseUp, CGPoint(x: 400, y: 400), in: overlay)
        await snapshot("capture-window")
        key("\u{1B}", code: 53, in: overlay)
        check("escape closes overlay", panels(.screenSaver).isEmpty)

        capture.show([fixtureCapture()], windows: [])
        guard let overlay = panels(.screenSaver).first else { return write(["FAIL overlay did not reopen"]) }
        drag([CGPoint(x: 300, y: 260), CGPoint(x: 700, y: 500), CGPoint(x: 1_000, y: 700)], in: overlay)
        let strokes: [(String, UInt16, [CGPoint])] = [
            ("1", 18, [CGPoint(x: 330, y: 560), CGPoint(x: 480, y: 660)]),
            ("2", 19, [CGPoint(x: 510, y: 560), CGPoint(x: 660, y: 660)]),
            ("3", 20, [CGPoint(x: 700, y: 560), CGPoint(x: 850, y: 660)]),
            ("4", 21, (0..<30).map { CGPoint(x: 330 + CGFloat($0) * 6, y: 500 + sin(CGFloat($0) / 3) * 20) }),
            ("5", 23, [CGPoint(x: 560, y: 480), CGPoint(x: 700, y: 482), CGPoint(x: 820, y: 480)]),
            ("6", 22, (0..<40).map { CGPoint(x: 335 + CGFloat($0) * 6, y: 375 + sin(CGFloat($0) / 2) * 14) }),
            ("8", 28, [CGPoint(x: 900, y: 600)]),
            ("8", 28, [CGPoint(x: 940, y: 600)]),
        ]
        var active = ""
        canvas(in: overlay)?.setRedactionArea(.brush)
        canvas(in: overlay)?.setRedactionFill(.mosaic)
        for (tool, code, points) in strokes {
            if tool != active { key(tool, code: code, in: overlay) }
            active = tool
            drag(points, in: overlay)
        }
        key("7", code: 26, in: overlay)
        mouse(.leftMouseDown, CGPoint(x: 660, y: 360), in: overlay)
        mouse(.leftMouseUp, CGPoint(x: 660, y: 360), in: overlay)
        (overlay.firstResponder as? NSText)?.insertText("标注文字 Text")
        await snapshot("capture-annotated")
        key("\r", code: 36, in: overlay)
        if let canvas = overlay.contentView?.subviews.compactMap({ $0 as? AnnotationCanvas }).first {
            canvas.setArrowStyle(ArrowStyle())
            func arrow() -> (CGPoint, ArrowStyle)? {
                canvas.document.annotations.compactMap { if case .arrow(let start, _, let style) = $0.shape { (start, style) } else { nil } }.first
            }
            let before = arrow()?.0 ?? .zero
            key("v", code: 9, in: overlay)
            check("clicking empty space selects nothing", canvas.selectedAnnotation == nil)
            drag([CGPoint(x: 775, y: 610), CGPoint(x: 790, y: 600), CGPoint(x: 805, y: 580)], in: overlay)
            check("arrow can be selected and moved", canvas.selectedAnnotation != nil && arrow()?.0 == CGPoint(x: before.x + 30, y: before.y - 30))
            canvas.setArrowStyle(ArrowStyle(body: .tapered, hasStartHead: true))
            check("style applies to the selected arrow", arrow()?.1 == ArrowStyle(body: .tapered, hasStartHead: true))
            await snapshot("capture-selected")
            key("z", code: 6, modifiers: .command, in: overlay)
            key("z", code: 6, modifiers: .command, in: overlay)
            check("undo restores position and style", arrow().map { $0.0 == before && $0.1 == ArrowStyle() } == true)
            let count = canvas.document.annotations.count
            drag([CGPoint(x: 775, y: 610), CGPoint(x: 775, y: 610)], in: overlay)
            key("\u{7F}", code: 51, in: overlay)
            check("delete removes the selected annotation", canvas.document.annotations.count == count - 1 && !panels(.screenSaver).isEmpty)
            key("3", code: 20, in: overlay)
            for (index, body) in ArrowStyle.Body.allCases.enumerated() {
                for (offset, both) in [false, true].enumerated() {
                    canvas.setArrowStyle(ArrowStyle(body: body, hasStartHead: both))
                    drag([CGPoint(x: 700 + offset * 140, y: 660 - index * 34), CGPoint(x: 760 + offset * 140, y: 660 - index * 34), CGPoint(x: 820 + offset * 140, y: 660 - index * 34)], in: overlay)
                }
            }
            canvas.setArrowStyle(ArrowStyle())
            await snapshot("capture-arrows")
            key("7", code: 26, in: overlay)
            mouse(.leftMouseDown, CGPoint(x: 560, y: 300), in: overlay)
            mouse(.leftMouseUp, CGPoint(x: 560, y: 300), in: overlay)
        } else { check("canvas found", false) }
        key("p", code: 35, modifiers: .command, in: overlay)
        check("text editing keeps shortcuts from ending the capture", !panels(.screenSaver).isEmpty)
        key("\r", code: 36, in: overlay)
        key("p", code: 35, modifiers: .command, in: overlay)
        check("pinning closes overlay", panels(.screenSaver).isEmpty)
        check("pin created at selection size", pins.count == 1 && panels(.floating).first?.frame.size == CGSize(width: 700, height: 440))
        await snapshot("pin")
        if let pin = panels(.floating).first {
            let rightClick = NSEvent.mouseEvent(with: .rightMouseDown, location: CGPoint(x: 40, y: 40), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: pin.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            let closedMenu = pin.contentView?.menu(for: rightClick)
            let closedTools = closedMenu?.item(withTitle: "标注工具")?.submenu
            check("pin right-click menu offers toolbar and tools", closedMenu?.item(withTitle: "显示工具栏") != nil && closedTools?.item(withTitle: "选择和移动") != nil && closedTools?.item(withTitle: "箭头") != nil)
            if let closedTools, let pointerIndex = closedTools.items.firstIndex(where: { $0.title == "选择和移动" }) {
                closedTools.performActionForItem(at: pointerIndex)
            }
            let pointerToolbar = panels(.floating).first { $0 !== pin }
            check("picking pointer from right-click opens sized toolbar", panels(.floating).count == 2 && (pointerToolbar?.frame.width ?? 0) > 300 && canvas(in: pin)?.tool == nil)
            let activeMenu = pin.contentView?.menu(for: rightClick)
            let activeTools = activeMenu?.item(withTitle: "标注工具")?.submenu
            check("right-click works while annotating and marks active tool", activeMenu?.item(withTitle: "隐藏工具栏") != nil && activeTools?.item(withTitle: "选择和移动")?.state == .on)
            if let activeTools, let arrowIndex = activeTools.items.firstIndex(where: { $0.title == "箭头" }) {
                activeTools.performActionForItem(at: arrowIndex)
            }
            check("right-click switches tool in place", panels(.floating).count == 2 && canvas(in: pin)?.tool == .arrow)
            drag([CGPoint(x: 60, y: 60), CGPoint(x: 160, y: 120)], in: pin)
            let dirtyMenu = pin.contentView?.menu(for: rightClick)
            check("right-click offers commit and discard once annotated", dirtyMenu?.item(withTitle: "完成并隐藏工具栏") != nil && dirtyMenu?.item(withTitle: "放弃标注") != nil)
            if let dirtyMenu, let commitIndex = dirtyMenu.items.firstIndex(where: { $0.title == "完成并隐藏工具栏" }) {
                dirtyMenu.performActionForItem(at: commitIndex)
            }
            check("right-click commit closes toolbar and keeps pin", pins.count == 1 && panels(.floating).count == 1)
            if let reopenedMenu = pin.contentView?.menu(for: rightClick), let showIndex = reopenedMenu.items.firstIndex(where: { $0.title == "显示工具栏" }) {
                reopenedMenu.performActionForItem(at: showIndex)
            }
            check("right-click can reopen toolbar after committing", panels(.floating).count == 2 && canvas(in: pin)?.tool == .rectangle)
            await snapshot("pin-annotating")
            key("\u{1B}", code: 53, in: pin)
            check("first escape only leaves the tool", pins.count == 1 && panels(.floating).count == 2)
            key("\u{1B}", code: 53, in: pin)
            check("next escape leaves annotation", pins.count == 1 && panels(.floating).count == 1)
            key(" ", code: 49, in: pin)
            check("pin toolbar opens", panels(.floating).count == 2)
            key("\u{1B}", code: 53, in: pin)
            key("\u{1B}", code: 53, in: pin)
            key("\u{1B}", code: 53, in: pin)
            check("last escape closes pin", pins.count == 0)
        }
        capture.show([fixtureCapture()], windows: [], immediateOutcome: .pin)
        if let overlay = panels(.screenSaver).first {
            drag([CGPoint(x: 300, y: 300), CGPoint(x: 500, y: 400), CGPoint(x: 600, y: 500)], in: overlay)
            check("capture-and-pin pins on release", panels(.screenSaver).isEmpty && pins.count == 1)
            if let pin = panels(.floating).first {
                let rightClick = NSEvent.mouseEvent(with: .rightMouseDown, location: CGPoint(x: 40, y: 40), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: pin.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
                if let menu = pin.contentView?.menu(for: rightClick), let showIndex = menu.items.firstIndex(where: { $0.title == "显示工具栏" }) {
                    menu.performActionForItem(at: showIndex)
                }
                check("capture-and-pin pin can open toolbar from right-click", panels(.floating).count == 2)
            }
        }
        write(lines)
    }

    private func write(_ lines: [String]) {
        try? lines.joined(separator: "\n").write(to: report, atomically: true, encoding: .utf8)
        NSApp.terminate(nil)
    }

    private func measure(_ label: String, count: Int, _ body: () -> Void) -> String {
        var samples: [Double] = []
        for _ in 0..<count {
            let start = DispatchTime.now().uptimeNanoseconds
            body()
            samples.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
        }
        let first = samples[0]
        samples.sort()
        return String(format: "%@: first %.2f, median %.2f, p95 %.2f, max %.2f ms", label, first, samples[count / 2], samples[Int(Double(count - 1) * 0.95)], samples[count - 1])
    }

    private func benchmark() async {
        switcher.prewarm()
        clipboardPanel.prewarm()
        try? await Task.sleep(nanoseconds: 300_000_000)
        seedClipboard()
        for index in 0..<100 { clipboard.accept(ClipboardEntry(items: [["public.utf8-plain-text": Data("条目 \(index)".utf8)]], sourceName: "文本编辑")!) }
        for _ in 0..<40 {
            clipboardPanel.toggle(eventTime: ProcessInfo.processInfo.systemUptime)
            try? await Task.sleep(nanoseconds: 40_000_000)
            clipboardPanel.close()
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        for _ in 0..<40 {
            switcher.press(reversed: false, sameApplicationOnly: false, holding: [], eventTime: ProcessInfo.processInfo.systemUptime)
            switcher.cancel()
            try? await Task.sleep(nanoseconds: 40_000_000)
        }
        let view = SwitcherView()
        let windows = fixtureWindows(40)
        let shot = fixtureCapture()
        let annotations = (0..<20).map { Annotation(shape: .rectangle(CGRect(x: $0 * 10, y: $0 * 10, width: 200, height: 100)), color: .palette[0], width: 4) }
            + [Annotation(shape: .redaction(Redaction(area: .rectangle(CGRect(x: 100, y: 100, width: 400, height: 300)), fill: .mosaic, palette: PaletteSampler.fallback, seed: 1)), color: .palette[0], width: 4)]
        var stitcher = ScrollStitcher(shot.image)
        let next = shot.image.cropping(to: CGRect(x: 0, y: 60, width: shot.image.width, height: shot.image.height - 60)).flatMap { crop -> CGImage? in
            let context = CGContext(data: nil, width: shot.image.width, height: shot.image.height, bitsPerComponent: 8, bytesPerRow: 0, space: shot.image.colorSpace!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            context?.draw(crop, in: CGRect(x: 0, y: 60, width: crop.width, height: crop.height))
            return context?.makeImage()
        }!
        write([
            "clipboard panel (100+ entries): \(LatencyMeter.shared.summary(.clipboard))",
            "switcher panel (live window list): \(LatencyMeter.shared.summary(.switcher))",
            measure("switcher layout, 40 windows", count: 50) { _ = view.load(windows, images: [:], available: CGSize(width: 1_800, height: 1_100)) },
            measure("window enumeration", count: 50) { _ = registry.windows(sameApplicationOnly: false) },
            measure("clipboard search", count: 50) { _ = clipboard.history.matching("条目 9") },
            measure("flatten full display \(shot.image.width)x\(shot.image.height)", count: 10) { _ = AnnotationRenderer.flatten(shot.image, pointSize: shot.screen.frame.size, crop: CGRect(origin: .zero, size: shot.screen.frame.size), annotations: annotations) },
            measure("scroll frame matching \(shot.image.width)x\(shot.image.height)", count: 10) { if stitcher?.add(next) == .lost { stitcher = nil } },
            measure("switcher search, 40 windows", count: 50) { _ = windows.filter { SearchKey([$0.title, $0.applicationName]).matches("saf") } },
            measure("PNG encode full display (background)", count: 5) { _ = ImageExport.png(shot.image, scale: shot.scale) },
        ])
    }

    /// An open settings window that nobody touches should cost nothing.
    private func measureSettings() async {
        let status = SystemStatus(isIsolated: true)
        let hotKeys = HotKeyCenter()
        var lines = ["permission missing: \(status.isMissingPermission)"]
        for page in SettingsView.Page.allCases {
            let view = SettingsView(page: page, preferences: preferences, status: status, hotKeys: hotKeys) {}
            let window = NSWindow(contentViewController: NSHostingController(rootView: view))
            window.setContentSize(SettingsView.size)
            window.isReleasedWhenClosed = false
            window.orderFrontRegardless()
            await snapshot("settings-\(page)", only: window)
            await pause(3_000)
            let start = clock()
            await pause(10_000)
            let share = Double(clock() - start) / Double(CLOCKS_PER_SEC) / 10 * 100
            lines.append(String(format: "%@ %@: %.2f%% CPU", share < 0.5 ? "PASS" : "FAIL", page.title, share))
            window.close()
        }
        write(lines)
    }

    private func exerciseMonitor() async {
        board.clearContents()
        let monitor = PasteboardMonitor(board: board) { [weak self] entry in self?.received.append(entry) }
        monitor.configure(.init(isEnabled: true, filtersSecrets: true, excluded: ["test.vault"]))
        monitor.applicationActivated("test.editor")
        monitor.start()
        self.monitor = monitor
        var lines: [String] = []

        func attempt(_ label: String, expected: Int, _ write: () -> Void) async {
            received.removeAll()
            board.clearContents()
            write()
            try? await Task.sleep(nanoseconds: 700_000_000)
            lines.append("\(received.count == expected ? "PASS" : "FAIL") \(label): \(received.count) recorded")
        }

        await attempt("plain text", expected: 1) { board.setString("ordinary words", forType: .string) }
        await attempt("concealed type", expected: 0) {
            board.setString("ordinary words", forType: .string)
            board.setString("", forType: .init("org.nspasteboard.ConcealedType"))
        }
        await attempt("secret pattern", expected: 0) { board.setString("AKIAIOSFODNN7EXAMPLE", forType: .string) }
        await attempt("own write", expected: 0) {
            board.setString("ordinary words", forType: .string)
            board.setData(Data(), forType: .init(ClipboardPolicy.ownMarkerType))
        }
        await attempt("oversized", expected: 0) { board.setData(Data(count: 21 << 20), forType: .png) }
        await attempt("excluded app, switched away right after copying", expected: 0) {
            monitor.applicationActivated("test.vault")
            board.setString("vault words", forType: .string)
            monitor.applicationActivated("test.editor")
        }
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        await attempt("source declared as a password manager", expected: 0) {
            board.setString("ordinary words", forType: .string)
            board.setString("test.vault.helper", forType: .init("org.nspasteboard.source"))
        }
        await attempt("content from another device", expected: 0) {
            board.setString("ordinary words", forType: .string)
            board.setData(Data(), forType: .init("com.apple.is-remote-clipboard"))
        }
        await attempt("token hidden in HTML", expected: 0) {
            board.setString("click", forType: .string)
            board.setString("<a href='https://x.test/?t=ghp_abcdefghijklmnopqrstuvwxyz0123456789'>click</a>", forType: .html)
        }
        await attempt("recording resumes afterwards", expected: 1) { board.setString("later words", forType: .string) }
        let tiff = NSBitmapImageRep(cgImage: fixtureImage(size: CGSize(width: 50, height: 50), scale: 1)).tiffRepresentation!
        await attempt("TIFF image", expected: 1) { board.setData(tiff, forType: .tiff) }
        lines.append("\(received.first?.items.first?.keys.sorted() == ["public.png"] ? "PASS" : "FAIL") TIFF stored as PNG")
        await attempt("text with an image", expected: 1) {
            board.setString("caption", forType: .string)
            board.setData(tiff, forType: .tiff)
        }
        lines.append("\(received.first?.items.first?.keys.sorted() == ["public.png", "public.utf8-plain-text"] ? "PASS" : "FAIL") text and image are both kept")
        await attempt("blank text with an image", expected: 1) {
            board.setString(" \n", forType: .string)
            board.setData(tiff, forType: .tiff)
        }
        lines.append("\(received.first?.kind == .image ? "PASS" : "FAIL") blank text does not hide the image")
        await attempt("text with an oversized image", expected: 1) {
            board.setString("caption", forType: .string)
            board.setData(Data(count: 21 << 20), forType: .png)
        }
        lines.append("\(received.first?.items.first?.keys.sorted() == ["public.utf8-plain-text"] ? "PASS" : "FAIL") oversized image is left out, text is kept")
        await attempt("page with a token attribute", expected: 1) {
            board.setString("click", forType: .string)
            board.setString("<a data-token='a1b2c3d4e5f6a7b8' href='https://x.test/?token=a1b2c3d4e5f6a7b8'>click</a>", forType: .html)
        }
        await attempt("copied while polling stalled for 6 s", expected: 1) {
            board.setString("late words", forType: .string)
            Thread.sleep(forTimeInterval: 6)
        }
        await attempt("excluded app during a 12 s stall", expected: 0) {
            monitor.applicationActivated("test.vault")
            board.setString("vault words", forType: .string)
            monitor.applicationActivated("test.editor")
            Thread.sleep(forTimeInterval: 12)
            monitor.applicationActivated("test.other")
        }
        board.releaseGlobally()
        write(lines)
    }
}
#endif
