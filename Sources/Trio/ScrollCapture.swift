import AppKit
import Carbon.HIToolbox
import TrioCore

private actor StitchWorker {
    private var stitcher: ScrollStitcher?

    func add(_ image: CGImage, expected: Int, acceptsChange: Bool) -> (outcome: ScrollStitcher.Outcome, height: Int, position: Int) {
        guard stitcher != nil else {
            stitcher = ScrollStitcher(image)
            return (.unchanged, image.height, 0)
        }
        let outcome = stitcher!.add(image, expected: expected, acceptsChange: acceptsChange)
        return (outcome, stitcher!.height, stitcher!.position)
    }

    func image() -> CGImage? { stitcher?.image() }
}

@MainActor
final class ScrollCaptureController {
    private enum Outcome { case copy, save, pin }

    private static let panelSize = NSSize(width: 420, height: 44)
    private let capturer: ScreenCapturer
    private let frame = OverlayPanel(level: .statusBar, shadow: false)
    private let controls = OverlayPanel(level: .popUpMenu)
    private let label = NSTextField.label(size: 12, weight: .medium)
    private let dim = CAShapeLayer()
    private let border = CAShapeLayer()
    private let driver = ScrollDriver()
    private var pacer = ScrollPacer(viewport: 1)
    private var playButton: ToolbarButton!
    private var worker = StitchWorker()
    private var task: Task<Void, Never>?
    private var scale: CGFloat = 1
    private var isFinishing = false
    private var isInterrupted = false
    private var requested: CGFloat = 0
    private var remainingSpots: [CGPoint] = []
    private var pointer: CGPoint?
    private(set) var isActive = false
    private(set) var height = 0
    private var lastOutcome = ScrollStitcher.Outcome.unchanged
    #if DEBUG
    private(set) var outcomes: [String] = []
    var onFrame: ((CGImage, ScrollStitcher.Outcome, Int) -> Void)?
    var pacing: String { "\(pacer.mode)\(pacer.isBlocked ? " blocked" : "")\(pacer.isRecovering ? " recovering" : "")" }
    #endif
    var mode: ScrollPacer.Mode { pacer.mode }
    var startsAutomatically = true
    var onPin: ((CGImage, CGFloat) -> Void)?
    var onFailure: ((Error) -> Void)?

    init(capturer: ScreenCapturer) {
        self.capturer = capturer
        buildInterface()
        driver.onScroll = { [weak self] in
            self?.pacer.userScrolled(by: $0)
            self?.updateStatus()
        }
        driver.onClick = { [weak self] in self?.togglePlaying() }
    }

    func begin(_ rect: CGRect, on screen: NSScreen) {
        guard !isActive else { return }
        isActive = true
        isFinishing = false
        isInterrupted = false
        requested = 0
        pointer = nil
        worker = StitchWorker()
        scale = screen.backingScaleFactor
        height = 0
        let region = CGRect(
            x: (rect.minX * scale).rounded() / scale, y: (rect.minY * scale).rounded() / scale,
            width: (rect.width * scale).rounded() / scale, height: (rect.height * scale).rounded() / scale
        )
        lastOutcome = .unchanged
        pacer = ScrollPacer(viewport: region.height, startsAutomatically: startsAutomatically)
        place(around: region, on: screen)
        let target = Geometry.flipped(region, primaryHeight: NSScreen.primaryHeight)
        _ = driver.start(in: target, excluding: Geometry.flipped(controls.frame, primaryHeight: NSScreen.primaryHeight))
        updateStatus()
        task = Task { [weak self] in await self?.capture(region, on: screen) }
    }

    func cancel() { if isActive { end() } }

    private func capture(_ region: CGRect, on screen: NSScreen) async {
        do {
            let excluded = Set(NSApp.windows.filter { $0 is OverlayPanel && $0.isVisible }.map { CGWindowID($0.windowNumber) })
            let grab = try await capturer.region(region, on: screen, excluding: excluded)
            var failures = 0
            var isFirst = true
            while !Task.isCancelled {
                let image: CGImage
                do {
                    image = try await grab()
                    failures = 0
                } catch {
                    failures += 1
                    guard failures < 4 else { throw error }
                    try await Task.sleep(nanoseconds: 200_000_000)
                    continue
                }
                guard !Task.isCancelled else { return }
                let expected = Int((requested * scale).rounded())
                requested = 0
                let result = await worker.add(image, expected: expected, acceptsChange: pacer.acceptsChange(at: ProcessInfo.processInfo.systemUptime))
                guard !Task.isCancelled else { return }
                height = result.height
                #if DEBUG
                outcomes.append("\(result.outcome) \(result.height)")
                onFrame?(image, result.outcome, result.position)
                #endif
                lastOutcome = result.outcome
                if result.outcome == .full {
                    driver.stop()
                    return updateStatus()
                }
                if isFirst {
                    isFirst = false
                    placePointer(in: region)
                }
                drive(position: result.position)
                updateStatus()
                try await Task.sleep(nanoseconds: 8_000_000)
            }
        } catch {
            guard !Task.isCancelled else { return }
            if height > 0 { return interrupt() }
            end()
            onFailure?(error)
        }
    }

    /// Stops scrolling but keeps what has been stitched, so nothing is lost when the screen locks or changes.
    func interrupt() {
        guard isActive, !isFinishing else { return }
        guard height > 0 else { return end() }
        task?.cancel()
        driver.stop()
        isInterrupted = true
        updateStatus()
    }

    func accessibilityRevoked() { if driver.isRunning { interrupt() } }

    /// Dragging a region leaves the pointer in its corner, often above a side bar or an input field that does not scroll.
    private func placePointer(in region: CGRect) {
        guard driver.isRunning, startsAutomatically else { return }
        let target = Geometry.flipped(region, primaryHeight: NSScreen.primaryHeight)
        remainingSpots = [(0.5, 0.5), (0.7, 0.35), (0.3, 0.35), (0.85, 0.6), (0.5, 0.5)].map { CGPoint(x: target.minX + target.width * $0.0, y: target.minY + target.height * $0.1) }
        tryNextSpot()
    }

    private func tryNextSpot() {
        guard !remainingSpots.isEmpty else { return }
        let spot = remainingSpots.removeFirst()
        driver.movePointer(to: spot)
        pointer = spot
    }

    /// Leaves the pointer alone once the user has moved it.
    private func leaveDeadSpot() {
        guard let pointer, !remainingSpots.isEmpty, let location = CGEvent(source: nil)?.location else { return }
        guard hypot(location.x - pointer.x, location.y - pointer.y) < 3 else { return remainingSpots = [] }
        tryNextSpot()
        pacer.restartWaiting()
    }

    private func drive(position: Int) {
        guard driver.isRunning else { return }
        guard driver.isPointerInside else { return pacer.hold() }
        let now = ProcessInfo.processInfo.systemUptime
        let step = pacer.next(offset: CGFloat(position) / scale, isLost: lastOutcome == .lost, at: now)
        driver.scroll(by: step)
        requested += step
        if pacer.isStuck(at: now) { leaveDeadSpot() }
    }

    private func togglePlaying() {
        guard isActive, !isFinishing, driver.isRunning else { return }
        pacer.toggle()
        updateStatus()
    }

    private func updateStatus() {
        guard isActive, !isFinishing else { return }
        let isPlaying = driver.isRunning && pacer.mode == .automatic && lastOutcome != .full
        playButton.isHidden = !driver.isRunning
        playButton.setSymbol(isPlaying ? "pause.fill" : "play.fill", title: isPlaying ? "暂停（单击画面）" : "自动滚动（单击画面）")
        let length = "\(height) 像素"
        if isInterrupted { return show("已中断，保留 \(length)", isWarning: true) }
        switch lastOutcome {
        case .full: return show("已达到长度上限，请完成", isWarning: true)
        case .lost: return pacer.isRecovering ? show("正在往回对齐…", isWarning: false) : show("接不上了，请往回滚一点", isWarning: true)
        case .unchanged, .extended: break
        }
        guard driver.isRunning else { return show(height > 0 ? "向下滚动 · \(length)" : "请向下滚动", isWarning: false) }
        switch pacer.mode {
        case .automatic where !driver.isPointerInside: show("移回画面继续 · \(length)", isWarning: false)
        case .automatic: show("自动滚动 · \(length)", isWarning: false)
        case .manual: show("手动滚动 · \(length)", isWarning: false)
        case .paused where pacer.isBlocked: show("这里无法对齐，请手动滚动", isWarning: true)
        case .paused: show("已暂停 · \(length)", isWarning: false)
        case .ended: show(pacer.hasMoved ? "似乎到底了 · \(length)" : "这里没有滚动，可手动试试", isWarning: false)
        }
    }

    private func finish(_ outcome: Outcome) {
        guard isActive, !isFinishing else { return }
        isFinishing = true
        task?.cancel()
        driver.stop()
        show("正在合成…", isWarning: false)
        Task { [worker, scale] in
            guard let image = await worker.image() else {
                NSSound.beep()
                return end()
            }
            guard isActive else { return }
            switch outcome {
            case .copy:
                end()
                ImageExport.copyInBackground(image, scale: scale)
            case .pin:
                end()
                onPin?(image, scale)
            case .save:
                frame.orderOut(nil)
                controls.orderOut(nil)
                ImageExport.save(image, scale: scale) { [weak self] succeeded in
                    guard let self, !succeeded else { self?.end(); return }
                    self.isFinishing = false
                    self.playButton.isHidden = true
                    self.show("已停止滚动，共 \(image.height) 像素", isWarning: false)
                    self.controls.makeKeyAndOrderFront(nil)
                }
            }
        }
    }

    private func end() {
        task?.cancel()
        task = nil
        driver.stop()
        isActive = false
        frame.orderOut(nil)
        controls.orderOut(nil)
        worker = StitchWorker()
    }

    private func show(_ text: String, isWarning: Bool) {
        if label.stringValue != text { label.stringValue = text }
        label.textColor = isWarning ? .systemOrange : .labelColor
    }

    private func buildInterface() {
        let overlay = NSView()
        overlay.wantsLayer = true
        dim.fillColor = NSColor.black.withAlphaComponent(0.25).cgColor
        dim.fillRule = .evenOdd
        border.fillColor = nil
        border.lineWidth = 2
        for shape in [dim, border] {
            shape.actions = ["path": NSNull()]
            overlay.layer?.addSublayer(shape)
        }
        frame.contentView = overlay
        frame.ignoresMouseEvents = true

        let stack = NSStackView()
        stack.spacing = 2
        stack.distribution = .fill
        stack.edgeInsets = NSEdgeInsets(top: 6, left: 14, bottom: 6, right: 8)
        stack.addArrangedSubview(label)
        stack.setCustomSpacing(8, after: label)
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        playButton = ToolbarButton(symbol: "pause.fill", title: "暂停") { [weak self] in self?.togglePlaying() }
        for button in [
            playButton!,
            ToolbarButton(symbol: "xmark", title: "取消（esc）") { [weak self] in self?.cancel() },
            ToolbarButton(symbol: "square.and.arrow.down", title: "保存（⌘S）") { [weak self] in self?.finish(.save) },
            ToolbarButton(symbol: "pin", title: "贴到屏幕（⌘P）") { [weak self] in self?.finish(.pin) },
            ToolbarButton(symbol: "doc.on.doc", title: "拷贝（↩）", tint: .controlAccentColor) { [weak self] in self?.finish(.copy) },
        ] { stack.addArrangedSubview(button) }
        stack.frame = NSRect(origin: .zero, size: Self.panelSize)
        controls.contentView = Appearance.surface(containing: stack, cornerRadius: 16)
        controls.onKeyDown = { [weak self] event in
            switch Int(event.keyCode) {
            case kVK_Escape: self?.cancel()
            case kVK_Return, kVK_ANSI_KeypadEnter: self?.finish(.copy)
            case kVK_Space: self?.togglePlaying()
            default: return false
            }
            return true
        }
        controls.onKeyEquivalent = { [weak self] event in
            guard event.modifierFlags.contains(.command) else { return false }
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "c": self?.finish(.copy)
            case "s": self?.finish(.save)
            case "p": self?.finish(.pin)
            default: return false
            }
            return true
        }
    }

    private func place(around region: CGRect, on screen: NSScreen) {
        frame.setFrame(screen.frame, display: false)
        let local = region.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY)
        let bounds = CGRect(origin: .zero, size: screen.frame.size)
        let mask = CGMutablePath()
        mask.addRect(bounds)
        mask.addRect(local)
        for shape in [dim, border] {
            shape.frame = bounds
            shape.contentsScale = screen.backingScaleFactor
        }
        dim.path = mask
        border.path = CGPath(rect: local.insetBy(dx: -1, dy: -1), transform: nil)
        border.strokeColor = NSColor.controlAccentColor.cgColor
        frame.orderFrontRegardless()

        controls.setFrame(Geometry.panelFrame(size: Self.panelSize, around: region, in: screen.visibleFrame), display: true)
        controls.makeKeyAndOrderFront(nil)
    }
}
