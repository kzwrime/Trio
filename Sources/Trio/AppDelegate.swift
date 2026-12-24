import AppKit
import Combine
import SwiftUI
import TrioCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    private let isIsolated: Bool
    private let preferences = Preferences()
    private let hotKeys = HotKeyCenter()
    private let registry = WindowRegistry()
    private let capturer = ScreenCapturer()
    private let pins = PinController()
    private lazy var status = SystemStatus(isIsolated: isIsolated)
    private lazy var clipboard = ClipboardService(preferences: preferences, isIsolated: isIsolated)
    private lazy var switcher = SwitcherController(registry: registry, capturer: capturer)
    private lazy var clipboardPanel = ClipboardPanelController(service: clipboard)
    private lazy var capture = CaptureController(capturer: capturer)
    private lazy var scrollCapture = ScrollCaptureController(capturer: capturer)
    private lazy var recording = RecordingController(capturer: capturer)
    private let countdown = CountdownController()
    private var statusItem: NSStatusItem!
    private var settingsWindow: NSWindow?
    private var permissionTimer: Timer?
    private var persistence: AnyCancellable?

    init(isIsolated: Bool) {
        self.isIsolated = isIsolated
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMainMenu()
        buildStatusItem()
        _ = switcher
        clipboardPanel.onPin = { [weak self] in self?.reportPin(self?.pins.pin($0) ?? false) }
        capture.onPin = { [weak self] in self?.pins.pin($0, scale: $1, frame: $2) }
        capture.onScroll = { [weak self] rect, screen in
            guard let self else { return }
            self.scrollCapture.startsAutomatically = self.preferences.scrollsAutomatically
            self.scrollCapture.begin(rect, on: screen)
        }
        capture.onRecord = { [weak self] rect, screen in
            guard let self else { return }
            self.recording.quality = self.preferences.recordingQuality
            self.recording.recordsAudio = self.preferences.recordsAudio
            self.recording.begin(rect, on: screen)
        }
        capturer.hiddenWindows = { [weak self] in self?.recording.windowIdentifiers ?? [] }
        recording.onStateChange = { [weak self] in self?.updateStatusIcon() }
        recording.onFailure = { [weak self] in self?.handleCaptureFailure($0) }
        scrollCapture.onPin = { [weak self] in self?.pins.pinFitted($0, scale: $1) }
        scrollCapture.onFailure = { [weak self] error in self?.handleCaptureFailure(error) }
        clipboard.onVaultFailure = { [weak self] in self?.reportFailure($0) }
        capture.onFailure = { [weak self] error in self?.handleCaptureFailure(error) }
        preferences.onShortcutsChange = { [weak self] in self?.applyShortcuts() }
        preferences.onClipboardChange = { [weak self] in
            self?.clipboard.applyPreferences()
            self?.updateStatusIcon()
        }
        persistence = preferences.$persistsPins.dropFirst().removeDuplicates().receive(on: DispatchQueue.main).sink { [weak self] _ in self?.clipboard.persistenceChanged() }
        hotKeys.onPress = { [weak self] in self?.handle($0, eventTime: $1) }
        hotKeys.onRelease = { [weak self] action in if action.requiresHold || action == .switchWindowsReversed { self?.switcher.release() } }
        applyShortcuts()
        registry.start()
        capturer.warm()
        observeSystem()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.switcher.style = self.preferences.switcherStyle
            self.switcher.prewarm()
            self.clipboardPanel.prewarm()
        }
        if !AXIsProcessTrusted() || !ScreenCapturer.isAuthorized { showSettings() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showSettings()
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard recording.isBusy else { return .terminateNow }
        var hasReplied = false
        func reply() {
            guard !hasReplied else { return }
            hasReplied = true
            sender.reply(toApplicationShouldTerminate: true)
        }
        recording.stop { reply() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { reply() }
        return .terminateLater
    }

    private func applyShortcuts() {
        hotKeys.apply(preferences.shortcuts)
        if !hotKeys.failed.isEmpty { showSettings() }
    }

    private func reportFailure(_ message: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = message
        NSApp.activate()
        alert.runModal()
    }

    private func handle(_ action: HotKeyAction, eventTime: TimeInterval) {
        if switcher.capturesHotKeys, !action.requiresHold, action != .switchWindowsReversed {
            if let shortcut = preferences.shortcuts[action] { switcher.type(KeyboardLayout.character(for: UInt16(shortcut.keyCode))) }
            return
        }
        switch action {
        case .switchWindows, .switchWindowsReversed, .switchApplicationWindows:
            let base: HotKeyAction = action == .switchApplicationWindows ? action : .switchWindows
            guard let shortcut = preferences.shortcuts[base] else { return }
            guard AXIsProcessTrusted() else {
                registry.stop()
                showSettings()
                status.requestAccessibility()
                return
            }
            registry.start()
            clipboardPanel.close()
            switcher.style = preferences.switcherStyle
            switcher.peekDelay = preferences.peeksWindows && !recording.isBusy ? preferences.peekDelay : 0
            switcher.nextPeekDelay = preferences.nextPeekDelay
            switcher.parksOnDoubleTap = preferences.parksOnDoubleTap
            switcher.hotKeyCodes = Set([HotKeyAction.switchWindows, .switchApplicationWindows].compactMap { preferences.shortcuts[$0]?.keyCode })
            switcher.press(reversed: action == .switchWindowsReversed, sameApplicationOnly: action == .switchApplicationWindows, holding: shortcut.holdFlags, eventTime: eventTime)
        case .clipboard: clipboardPanel.toggle(eventTime: eventTime)
        case .capture:
            countdown.cancel()
            if !scrollCapture.isActive { capture.begin(eventTime: eventTime) }
        case .captureAndPin:
            countdown.cancel()
            if !scrollCapture.isActive { capture.begin(eventTime: eventTime, immediateOutcome: .pin) }
        case .captureDelayed: if countdown.isActive { countdown.cancel() } else { captureLater(preferences.captureDelay) }
        case .record: toggleRecordingScreen()
        case .pinClipboard: pinClipboard()
        }
    }

    private func captureLater(_ seconds: Int) {
        guard !scrollCapture.isActive else { return }
        countdown.start(seconds: seconds) { [weak self] in
            guard let self, !self.scrollCapture.isActive else { return NSSound.beep() }
            self.capture.begin(eventTime: ProcessInfo.processInfo.systemUptime)
        }
        recording.exclude(countdown.window)
    }

    private func toggleRecordingScreen() {
        if recording.isBusy { return recording.stop() }
        if !scrollCapture.isActive { capture.begin(eventTime: ProcessInfo.processInfo.systemUptime, immediateOutcome: .record) }
    }

    private func observeSystem() {
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if AXIsProcessTrusted() { self.registry.start() } else {
                    self.registry.stop()
                    self.scrollCapture.accessibilityRevoked()
                }
            }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.capturer.invalidate()
                self?.scrollCapture.interrupt()
            }
        }
        DistributedNotificationCenter.default().addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.clipboardPanel.close()
                self.scrollCapture.interrupt()
                self.countdown.cancel()
                self.switcher.cancel()
                if self.preferences.clearsOnLock { self.clipboard.clear() }
            }
        }
    }

    private func handleCaptureFailure(_ error: Error) {
        if case ScreenCapturer.Failure.unauthorized = error {
            showSettings()
            status.requestScreenCapture()
        } else {
            NSApp.activate()
            NSApp.presentError(error)
        }
    }

    private func buildStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu
        updateStatusIcon()
    }

    private func updateStatusIcon() {
        let symbol = recording.isBusy ? "record.circle.fill" : clipboard.isRecording ? "square.on.square" : "square.on.square.dashed"
        statusItem.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Trio")
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ title: String, _ action: Selector, _ symbol: String? = nil, enabled: Bool = true) {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
            item.isEnabled = enabled
            if let symbol { item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
        }
        func label(_ action: HotKeyAction) -> String { "\(action.title)　\(preferences.shortcuts[action]?.label ?? "")" }
        add(label(.capture), #selector(menuCapture), "camera.viewfinder")
        let delayed = menu.addItem(withTitle: label(.captureDelayed), action: nil, keyEquivalent: "")
        delayed.image = NSImage(systemSymbolName: "timer", accessibilityDescription: nil)
        let delays = NSMenu()
        for seconds in [3, 5, 10] {
            let item = delays.addItem(withTitle: "\(seconds) 秒后", action: #selector(menuCaptureLater(_:)), keyEquivalent: "")
            item.tag = seconds
            item.target = self
        }
        delayed.submenu = delays
        let recordTitle = "\(recording.isBusy ? "停止录屏" : "录屏")　\(preferences.shortcuts[.record]?.label ?? "")"
        add(recordTitle, #selector(menuRecord), recording.isBusy ? "stop.circle" : "record.circle")
        add(label(.captureAndPin), #selector(menuCaptureAndPin), "pin.square")
        add(label(.clipboard), #selector(menuClipboard), "list.clipboard")
        add(label(.pinClipboard), #selector(pinClipboard), "pin")
        menu.addItem(.separator())
        add(preferences.recordsClipboard ? "暂停记录剪贴板" : "继续记录剪贴板", #selector(toggleRecording), enabled: isIsolated)
        add("清空剪贴板历史", #selector(clearHistory), enabled: !clipboard.history.entries.isEmpty)
        if pins.count > 0 {
            menu.addItem(.separator())
            if pins.hasClickThrough { add("取消贴图鼠标穿透", #selector(disableClickThrough)) }
            add("关闭全部贴图（\(pins.count)）", #selector(closePins))
        }
        menu.addItem(.separator())
        add("设置…", #selector(showSettings))
        add("退出 Trio", #selector(quit))
    }

    private func buildMainMenu() {
        let main = NSMenu()
        let application = NSMenu()
        application.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        application.addItem(withTitle: "退出 Trio", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let edit = NSMenu(title: "编辑")
        edit.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        for submenu in [application, edit] {
            let item = NSMenuItem()
            item.submenu = submenu
            main.addItem(item)
        }
        NSApp.mainMenu = main
    }

    private func reportPin(_ succeeded: Bool) { if !succeeded { NSSound.beep() } }

    @objc private func menuCapture() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.handle(.capture, eventTime: ProcessInfo.processInfo.systemUptime) }
    }
    @objc private func menuCaptureAndPin() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.handle(.captureAndPin, eventTime: ProcessInfo.processInfo.systemUptime) }
    }
    @objc private func menuCaptureLater(_ item: NSMenuItem) { captureLater(item.tag) }
    @objc private func menuRecord() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.toggleRecordingScreen() }
    }
    @objc private func menuClipboard() {
        DispatchQueue.main.async { [weak self] in self?.clipboardPanel.toggle(eventTime: ProcessInfo.processInfo.systemUptime) }
    }
    @objc private func pinClipboard() { reportPin(pins.pinPasteboard()) }
    @objc private func toggleRecording() { preferences.recordsClipboard.toggle() }
    @objc private func clearHistory() { clipboard.clear() }
    @objc private func disableClickThrough() { pins.disableClickThrough() }
    @objc private func closePins() { pins.closeAll() }
    @objc private func quit() { NSApp.terminate(nil) }

    @objc func showSettings() {
        if settingsWindow == nil {
            let tabs = NSTabViewController()
            tabs.tabStyle = .toolbar
            for page in SettingsView.Page.allCases {
                let view = SettingsView(page: page, preferences: preferences, status: status, hotKeys: hotKeys) { [weak self] in self?.clipboard.clear(includingPinned: true) }
                let controller = NSHostingController(rootView: view)
                controller.title = page.title
                controller.sizingOptions = []
                controller.preferredContentSize = SettingsView.size
                let item = NSTabViewItem(viewController: controller)
                item.label = page.title
                item.image = NSImage(systemSymbolName: page.symbol, accessibilityDescription: page.title)
                tabs.addTabViewItem(item)
            }
            let window = NSWindow(contentViewController: tabs)
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.toolbarStyle = .preference
            window.setContentSize(SettingsView.size)
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            settingsWindow = window
        }
        status.refresh()
        NSApp.activate()
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    func windowDidBecomeKey(_ notification: Notification) { status.refresh() }
    func windowWillClose(_ notification: Notification) { settingsWindow = nil }
}
