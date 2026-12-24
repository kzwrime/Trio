import AppKit
import ScreenCaptureKit
import TrioCore

extension RecordingPlan.Quality {
    var title: String {
        switch self {
        case .compact: "小文件"
        case .balanced: "均衡"
        case .sharp: "清晰"
        }
    }
}

@MainActor
final class RecordingController {
    enum State { case idle, starting, recording, finishing, finished }
    enum Failure: LocalizedError {
        case noSpace, incomplete(URL)
        var errorDescription: String? {
            switch self {
            case .noSpace: "磁盘剩余空间不足 1 GB，无法开始录屏。"
            case .incomplete(let url): "录屏没有正常收尾，已录下的部分保留在：\(url.path)"
            }
        }
    }

    private static let panelSize = NSSize(width: 300, height: 44)
    private let capturer: ScreenCapturer
    private let frame = OverlayPanel(level: .statusBar, shadow: false)
    private let controls = OverlayPanel(level: .popUpMenu)
    private let border = CAShapeLayer()
    private let dot = NSView()
    private let label = NSTextField.label(size: 12, weight: .medium)
    private var recordingButtons: [NSView] = []
    private var finishedButtons: [NSView] = []
    private var stream: SCStream?
    private var writer: RecordingWriter?
    private var session = 0
    private var timer: Timer?
    private var dismissal: Timer?
    private var began: TimeInterval = 0
    private var completions: [() -> Void] = []
    private var excluded: [NSWindow] = []
    private var region: (rect: CGRect, screen: NSScreen)?
    private var activity: NSObjectProtocol?
    private var note = "已保存"
    private(set) var output: URL?
    var folder = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0].appendingPathComponent("Trio", isDirectory: true)
    var quality = RecordingPlan.Quality.balanced
    var recordsAudio = false
    private(set) var state = State.idle { didSet { onStateChange?() } }
    var windowIdentifiers: Set<CGWindowID> { Set([frame, controls].filter(\.isVisible).map { CGWindowID($0.windowNumber) }) }
    var isBusy: Bool { state == .starting || state == .recording || state == .finishing }
    var onStateChange: (() -> Void)?
    var onFailure: ((Error) -> Void)?

    init(capturer: ScreenCapturer) {
        self.capturer = capturer
        buildInterface()
    }

    func begin(_ rect: CGRect, on screen: NSScreen) {
        guard !isBusy else { return }
        dismiss()
        session += 1
        note = "已保存"
        state = .starting
        let scale = screen.backingScaleFactor
        let region = CGRect(
            x: (rect.minX * scale).rounded() / scale, y: (rect.minY * scale).rounded() / scale,
            width: (rect.width * scale).rounded() / scale, height: (rect.height * scale).rounded() / scale
        )
        label.stringValue = "准备中…"
        show(isFinished: false)
        place(around: region, on: screen)
        Task { [session] in await start(region, on: screen, session: session) }
    }

    private func start(_ region: CGRect, on screen: NSScreen, session: Int) async {
        var newWriter: RecordingWriter?
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            guard hasSpace else { throw Failure.noSpace }
            let plan = RecordingPlan(size: region.size, scale: screen.backingScaleFactor, quality: quality)
            let recordsAudio = recordsAudio
            let excluded = Set(([frame, controls] + excluded).map { CGWindowID($0.windowNumber) })
            let (filter, configuration) = try await capturer.recording(region, on: screen, excluding: excluded, plan: plan, recordsAudio: recordsAudio)
            guard self.session == session else { return }
            let writer = try RecordingWriter(url: newFile(), plan: plan, recordsAudio: recordsAudio) { [weak self] in
                DispatchQueue.main.async { 
                    guard let self, self.session == session else { return }
                    self.note = "已中断并保存"
                    self.stop()
                }
            }
            newWriter = writer
            let stream = SCStream(filter: filter, configuration: configuration, delegate: writer)
            try stream.addStreamOutput(writer, type: .screen, sampleHandlerQueue: writer.queue)
            if recordsAudio { try stream.addStreamOutput(writer, type: .audio, sampleHandlerQueue: writer.queue) }
            try await stream.startCapture()
            guard self.session == session else {
                try? await stream.stopCapture()
                return await writer.discard()
            }
            self.stream = stream
            self.writer = writer
            began = ProcessInfo.processInfo.systemUptime
            self.region = (region, screen)
            activity = ProcessInfo.processInfo.beginActivity(options: [.idleDisplaySleepDisabled, .userInitiated], reason: "录屏")
            state = .recording
            let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
            tick()
        } catch {
            await newWriter?.discard()
            guard self.session == session else { return }
            end()
            onFailure?(error)
        }
    }

    /// Stops and keeps the file. The completion runs once nothing is left to save.
    func stop(completion: (() -> Void)? = nil) {
        guard isBusy else { completion?(); return }
        if let completion { completions.append(completion) }
        if state == .starting { return discard() }
        guard state == .recording, let writer else { return }
        beginFinishing("正在保存…")
        Task {
            await stopCapture()
            do {
                try await writer.finish()
                stream = nil
                self.writer = nil
                output = writer.url
                endActivity()
                state = .finished
                showResult(writer.url)
            } catch {
                end()
                onFailure?(Failure.incomplete(writer.url))
            }
            complete()
        }
    }

    /// Stops and deletes the file for good, without going through the Trash.
    func discard() {
        if state == .recording, let writer {
            beginFinishing("正在删除…")
            Task {
                await stopCapture()
                await writer.discard()
                end()
                complete()
            }
            return
        }
        guard state == .starting else { return }
        end()
        complete()
    }

    private func beginFinishing(_ message: String) {
        state = .finishing
        timer?.invalidate()
        label.stringValue = message
        recordingButtons.forEach { $0.isHidden = true }
        frame.orderOut(nil)
    }

    /// Keeps a window that appeared after the start, such as the countdown, out of the video.
    func exclude(_ window: NSWindow) {
        if !excluded.contains(window) { excluded.append(window) }
        guard state == .recording, let stream, let region else { return }
        let identifiers = Set(([frame, controls] + excluded).map { CGWindowID($0.windowNumber) })
        Task {
            guard let filter = try? await capturer.filter(for: region.screen, excluding: identifiers) else { return }
            try? await stream.updateContentFilter(filter)
        }
    }

    /// The system call has been known to hang; the file matters more than a clean stop.
    private func stopCapture() async {
        guard let stream else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            var isDone = false
            func finish() {
                guard !isDone else { return }
                isDone = true
                continuation.resume()
            }
            Task { @MainActor in
                try? await stream.stopCapture()
                finish()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { finish() }
        }
    }

    private var hasSpace: Bool {
        let values = try? URL(fileURLWithPath: folder.path).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        return RecordingPlan.hasSpace(importantUsage: values?.volumeAvailableCapacityForImportantUsage, available: values?.volumeAvailableCapacity.map(Int64.init))
    }

    private func endActivity() {
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        region = nil
    }

    private func complete() {
        let waiting = completions
        completions = []
        waiting.forEach { $0() }
    }

    private func end() {
        session += 1
        timer?.invalidate()
        endActivity()
        stream = nil
        writer = nil
        frame.orderOut(nil)
        controls.orderOut(nil)
        state = .idle
    }

    private func dismiss() {
        dismissal?.invalidate()
        guard state == .finished else { return }
        controls.orderOut(nil)
        state = .idle
    }

    private func tick() {
        let seconds = Int(ProcessInfo.processInfo.systemUptime - began)
        let time = String(format: "%02d:%02d", seconds / 60 % 60, seconds % 60)
        label.stringValue = seconds >= 3_600 ? "\(seconds / 3_600):\(time)" : time
        dot.alphaValue = dot.alphaValue == 1 && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0.35 : 1
        if !hasSpace {
            note = "空间不足，已保存"
            stop()
        }
    }

    private func newFile() -> URL {
        let name = "录屏 \(ImageExport.timestamp())"
        var url = folder.appendingPathComponent("\(name).mp4")
        var count = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(name) \(count).mp4")
            count += 1
        }
        return url
    }

    private func showResult(_ url: URL) {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        label.stringValue = "\(note) · \(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))"
        show(isFinished: true)
        dismissal = Timer.scheduledTimer(withTimeInterval: 12, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.dismiss() } }
    }

    private func reveal() {
        if let output { NSWorkspace.shared.activateFileViewerSelecting([output]) }
        dismiss()
    }

    private func copyFile() {
        if let output {
            let board = NSPasteboard.general
            board.prepareForNewContents(with: .currentHostOnly)
            if !board.writeObjects([output as NSURL]) { NSSound.beep() }
        }
        dismiss()
    }

    private func trash() {
        if let output {
            NSWorkspace.shared.recycle([output]) { _, error in
                DispatchQueue.main.async { if let error { NSApp.presentError(error) } }
            }
        }
        dismiss()
    }

    private func show(isFinished: Bool) {
        recordingButtons.forEach { $0.isHidden = isFinished }
        finishedButtons.forEach { $0.isHidden = !isFinished }
        dot.isHidden = isFinished
    }

    private func buildInterface() {
        let overlay = NSView()
        overlay.wantsLayer = true
        border.fillColor = nil
        border.lineWidth = 2
        border.strokeColor = NSColor.systemRed.cgColor
        overlay.layer?.addSublayer(border)
        frame.contentView = overlay
        frame.ignoresMouseEvents = true

        dot.wantsLayer = true
        dot.layer?.backgroundColor = NSColor.systemRed.cgColor
        dot.layer?.cornerRadius = 5
        NSLayoutConstraint.activate([dot.widthAnchor.constraint(equalToConstant: 10), dot.heightAnchor.constraint(equalToConstant: 10)])
        label.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        recordingButtons = [
            ToolbarButton(symbol: "trash", title: "放弃录制，彻底删除") { [weak self] in self?.discard() },
            ToolbarButton(symbol: "stop.fill", title: "停止并保存", tint: .systemRed) { [weak self] in self?.stop() },
        ]
        finishedButtons = [
            ToolbarButton(symbol: "trash", title: "移到废纸篓") { [weak self] in self?.trash() },
            ToolbarButton(symbol: "doc.on.doc", title: "拷贝文件") { [weak self] in self?.copyFile() },
            ToolbarButton(symbol: "folder", title: "在访达中显示", tint: .controlAccentColor) { [weak self] in self?.reveal() },
            ToolbarButton(symbol: "xmark", title: "关闭") { [weak self] in self?.dismiss() },
        ]
        let stack = NSStackView(views: [dot, label] + recordingButtons + finishedButtons)
        stack.spacing = 2
        stack.distribution = .fill
        stack.edgeInsets = NSEdgeInsets(top: 6, left: 16, bottom: 6, right: 8)
        stack.setCustomSpacing(8, after: dot)
        stack.frame = NSRect(origin: .zero, size: Self.panelSize)
        controls.contentView = Appearance.surface(containing: stack, cornerRadius: 16)
        controls.becomesKeyOnlyIfNeeded = true
    }

    private func place(around region: CGRect, on screen: NSScreen) {
        frame.setFrame(screen.frame, display: false)
        border.frame = CGRect(origin: .zero, size: screen.frame.size)
        border.contentsScale = screen.backingScaleFactor
        border.path = CGPath(rect: region.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY).insetBy(dx: -1, dy: -1), transform: nil)
        border.isHidden = region.width >= screen.frame.width - 1 && region.height >= screen.frame.height - 1
        frame.orderFrontRegardless()
        controls.setFrame(Geometry.panelFrame(size: Self.panelSize, around: region, in: screen.visibleFrame), display: true)
        controls.orderFrontRegardless()
    }
}
