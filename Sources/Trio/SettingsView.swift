import AppKit
import Carbon.HIToolbox
import ServiceManagement
import SwiftUI
import TrioCore
import UniformTypeIdentifiers

@MainActor
final class SystemStatus: ObservableObject {
    @Published private(set) var accessibility = false
    @Published private(set) var screenCapture = false
    @Published private(set) var pasteboardAllowed = true
    @Published private(set) var launchesAtLogin = false
    var isMissingPermission: Bool { !accessibility || !screenCapture || !pasteboardAllowed }
    let isIsolated: Bool

    init(isIsolated: Bool) {
        self.isIsolated = isIsolated
        refresh()
    }

    func refresh() {
        refreshPermissions()
        update(\.launchesAtLogin, to: SMAppService.mainApp.status == .enabled)
    }

    func refreshPermissions() {
        update(\.accessibility, to: AXIsProcessTrusted())
        update(\.screenCapture, to: CGPreflightScreenCaptureAccess())
        if #available(macOS 15.4, *) {
            let behavior = NSPasteboard.general.accessBehavior
            update(\.pasteboardAllowed, to: behavior != .ask && behavior != .alwaysDeny)
        }
    }

    /// Publishing an unchanged value would still redraw every settings page.
    private func update(_ property: ReferenceWritableKeyPath<SystemStatus, Bool>, to value: Bool) {
        if self[keyPath: property] != value { self[keyPath: property] = value }
    }

    func requestAccessibility() {
        AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
    }

    func requestScreenCapture() {
        if !CGRequestScreenCaptureAccess() { open("Privacy_ScreenCapture") }
    }

    func open(_ pane: String) {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
    }

    func setLaunchesAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            NSApp.presentError(error)
        }
        refresh()
    }

    func relaunch() {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { _, error in
            DispatchQueue.main.async {
                if let error { NSApp.presentError(error) } else { NSApp.terminate(nil) }
            }
        }
    }
}

/// Shared by all rows, so starting on one row ends the recording on another.
@MainActor
final class ShortcutRecording: ObservableObject {
    @Published private(set) var action: HotKeyAction?
    private var monitor: Any?

    func start(_ action: HotKeyAction, preferences: Preferences, hotKeys: HotKeyCenter) {
        stop(hotKeys)
        hotKeys.suspend()
        self.action = action
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if Int(event.keyCode) == kVK_Escape { self?.stop(hotKeys); return nil }
            let shortcut = Shortcut(event: event)
            let isValid = shortcut.hasPrimaryModifier || (shortcut.isFunctionKey && !action.requiresHold)
            guard isValid, !HotKeyAction.isTaken(shortcut, for: action, in: preferences.shortcuts), !shortcut.isSystemSwitcher else { NSSound.beep(); return nil }
            self?.stop(hotKeys)
            preferences.shortcuts[action] = shortcut
            return nil
        }
    }

    func stop(_ hotKeys: HotKeyCenter) {
        guard let monitor else { return }
        NSEvent.removeMonitor(monitor)
        self.monitor = nil
        action = nil
        hotKeys.resume()
    }
}

private struct ShortcutRecorder: View {
    let action: HotKeyAction
    @ObservedObject var preferences: Preferences
    @ObservedObject var recording: ShortcutRecording
    let hotKeys: HotKeyCenter
    private var isRecording: Bool { recording.action == action }

    var body: some View {
        LabeledContent {
            HStack(spacing: 8) {
                if hotKeys.failed.contains(action) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).help("此快捷键被占用，未能注册")
                }
                Button(isRecording ? "按下快捷键…" : preferences.shortcuts[action]?.label ?? "无") {
                    if isRecording { recording.stop(hotKeys) } else { recording.start(action, preferences: preferences, hotKeys: hotKeys) }
                }
                    .monospacedDigit()
                    .frame(minWidth: 96, alignment: .trailing)
            }
        } label: { Text(action.title) }
    }
}

private struct PermissionRow: View {
    let title: String
    let detail: String
    let isGranted: Bool
    let action: () -> Void

    var body: some View {
        LabeledContent {
            if isGranted {
                Label("已允许", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else {
                Button("允许…", action: action)
            }
        } label: {
            Text(title)
            Text(detail)
        }
    }
}

struct SettingsView: View {
    enum Page: CaseIterable {
        case general, capture, clipboard, performance

        var title: String {
            switch self {
            case .general: "通用"
            case .capture: "截图与录屏"
            case .clipboard: "剪贴板"
            case .performance: "性能"
            }
        }

        var symbol: String {
            switch self {
            case .general: "gearshape"
            case .capture: "camera.viewfinder"
            case .clipboard: "lock.shield"
            case .performance: "gauge.with.needle"
            }
        }
    }

    static let size = NSSize(width: 540, height: 580)
    let page: Page
    @ObservedObject var preferences: Preferences
    @ObservedObject var status: SystemStatus
    @ObservedObject var latency = LatencyMeter.shared
    @StateObject private var recording = ShortcutRecording()
    let hotKeys: HotKeyCenter
    let clearClipboard: () -> Void

    var body: some View {
        Group {
            switch page {
            case .general: general
            case .capture: capture
            case .clipboard: clipboard
            case .performance: diagnostics
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var general: some View {
        Form {
            Section("权限") {
                PermissionRow(title: "辅助功能", detail: status.accessibility ? "切换到指定窗口，并在选中后直接粘贴。" : "窗口切换器必需。如果系统设置里已打开但这里仍未允许，请先用“−”移除 Trio，再重新添加。", isGranted: status.accessibility, action: status.requestAccessibility)
                PermissionRow(title: "屏幕录制", detail: "截图和窗口预览。允许后需要重新启动 Trio。", isGranted: status.screenCapture, action: status.requestScreenCapture)
                if !status.pasteboardAllowed {
                    PermissionRow(title: "从其他 App 粘贴", detail: "请设为“允许”，否则系统会反复询问。", isGranted: false) { status.open("Privacy_Pasteboard") }
                }
                if !status.accessibility || !status.screenCapture { Button("重新启动 Trio", action: status.relaunch) }
            }
            Section("切换器") {
                Picker("样式", selection: $preferences.switcherStyle) {
                    ForEach(SwitcherStyle.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                Toggle(isOn: $preferences.parksOnDoubleTap) {
                    Text("快速连按两下停在搜索框")
                    Text("开启后，快速连按两下松手会停在搜索框；关闭时会直接切换到第三个窗口。按空格随时可以停住。")
                }
                Toggle(isOn: $preferences.peeksWindows) {
                    Text("停留时预览窗口")
                    Text("在窗口原来的位置显示半透明画面，不会切换过去。共享屏幕时，对方也可能看到。")
                }
                if preferences.peeksWindows {
                    LabeledContent("停留多久") { delayField("停留多久", $preferences.peekDelay) }
                    LabeledContent {
                        delayField("再次预览的停留时间", $preferences.nextPeekDelay)
                    } label: {
                        Text("再次预览的停留时间")
                        Text("同一次切换中，出现过一次预览后，看其他窗口只需停留这么久。")
                    }
                }
            }
            Section("快捷键") {
                ForEach(HotKeyAction.configurable, id: \.self) { ShortcutRecorder(action: $0, preferences: preferences, recording: recording, hotKeys: hotKeys) }
            }
            Section {
                Toggle("登录时启动", isOn: Binding(get: { status.launchesAtLogin }, set: status.setLaunchesAtLogin))
            }
        }
        .formStyle(.grouped)
        .task(id: status.isMissingPermission) {
            while status.isMissingPermission, !Task.isCancelled {
                status.refreshPermissions()
                try? await Task.sleep(for: .seconds(1))
            }
        }
        .onDisappear { recording.stop(hotKeys) }
    }

    private func delayField(_ title: String, _ value: Binding<Double>) -> some View {
        HStack(spacing: 6) {
            TextField(title, value: value, format: .number.precision(.fractionLength(1)))
                .labelsHidden()
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .frame(width: 52)
            Text("秒")
            Stepper(title, value: value, in: Preferences.peekDelays, step: 0.1).labelsHidden()
        }
    }

    private var capture: some View {
        Form {
            Section("延时截图") {
                Picker("等待", selection: $preferences.captureDelay) {
                    ForEach([3, 5, 10], id: \.self) { Text("\($0) 秒").tag($0) }
                }
            }
            Section("滚动长截图") {
                Toggle(isOn: $preferences.scrollsAutomatically) {
                    Text("自动滚动")
                    Text("滚动鼠标可随时接管，单击画面暂停或继续。需要辅助功能权限。")
                }
            }
            Section {
                Picker("画质", selection: $preferences.recordingQuality) {
                    ForEach(RecordingPlan.Quality.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                Toggle(isOn: $preferences.recordsAudio) {
                    Text("录制系统声音")
                    Text("不包含麦克风。")
                }
            } header: { Text("录屏") } footer: {
                Text("使用 HEVC 压缩，长边最多 1280、1920 或 3840 像素。保存在“影片”文件夹的 Trio 中，磁盘剩余不足 1 GB 时自动停止并保存。")
            }
        }
        .formStyle(.grouped)
    }

    private var clipboard: some View {
        Form {
            Section {
                Toggle("记录剪贴板", isOn: $preferences.recordsClipboard).disabled(!status.isIsolated)
                Toggle(isOn: $preferences.filtersSecrets) {
                    Text("不记录疑似密钥")
                    Text("识别私钥、令牌、银行卡号和高强度密码。规则无法覆盖所有情况。")
                }
                Toggle(isOn: $preferences.recordsRemote) {
                    Text("记录来自其他设备的内容")
                    Text("通过通用剪贴板从 iPhone、iPad 或其他 Mac 传来的内容。")
                }
                Picker("自动删除", selection: $preferences.lifetimeHours) {
                    Text("1 小时后").tag(1)
                    Text("8 小时后").tag(8)
                    Text("24 小时后").tag(24)
                }
                Toggle("锁定屏幕时清空", isOn: $preferences.clearsOnLock)
            } footer: {
                Text("历史只保存在内存中，退出后消失。已固定的项目不会自动删除。")
            }
            Section {
                Toggle(isOn: $preferences.persistsPins) {
                    Text("重启后保留固定项目")
                    Text("使用 AES-256 加密后写入磁盘，密钥保存在钥匙串中。")
                }
            }
            Section("不记录这些 App") {
                Text("已内置常见密码管理器").foregroundStyle(.secondary)
                ForEach(preferences.excludedApplications, id: \.self) { identifier in
                    LabeledContent(name(of: identifier)) {
                        Button("移除") { preferences.excludedApplications.removeAll { $0 == identifier } }
                    }
                }
                Button("添加 App…", action: addApplication)
            }
            Section {
                LabeledContent("直接联网") {
                    if status.isIsolated {
                        Label("已禁止", systemImage: "network.slash").foregroundStyle(.green)
                    } else {
                        Label("隔离失败，已停止记录", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
                    }
                }
                Button("清空全部历史", role: .destructive, action: clearClipboard)
            }
        }
        .formStyle(.grouped)
    }

    private var diagnostics: some View {
        Form {
            Section {
                ForEach(LatencyMeter.Metric.allCases, id: \.self) { metric in
                    LabeledContent(metric.rawValue) { Text(latency.summary(metric)).monospacedDigit() }
                }
            } footer: {
                Text("从系统收到快捷键，到界面内容提交显示。切换器会再等 60 ms 才显现，快速轻按时不会闪烁。")
            }
        }
        .formStyle(.grouped)
    }

    private func name(of identifier: String) -> String {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier).map { FileManager.default.displayName(atPath: $0.path) } ?? identifier
    }

    private func addApplication() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.begin { response in
            guard response == .OK, let url = panel.url, let identifier = Bundle(url: url)?.bundleIdentifier, !preferences.excludedApplications.contains(identifier) else { return }
            preferences.excludedApplications.append(identifier)
        }
    }
}
