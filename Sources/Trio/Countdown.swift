import AppKit

/// Counts down in a corner of the screen, leaving time to open a menu or arrange windows.
@MainActor
final class CountdownController {
    private static let size = NSSize(width: 148, height: 112)
    private let panel = OverlayPanel(level: .popUpMenu)
    private let label = NSTextField.label(size: 44, weight: .semibold)
    private let hint = NSTextField.label("单击取消", size: 11, color: .secondaryLabelColor)
    private var timer: Timer?
    private var remaining = 0
    private var completion: (() -> Void)?
    var window: NSWindow { panel }
    var isActive: Bool { timer != nil }

    private final class ClickView: NSView {
        var onClick: (() -> Void)?
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { onClick?() }
        override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    }

    init() {
        let content = ClickView(frame: NSRect(origin: .zero, size: Self.size))
        content.onClick = { [weak self] in self?.cancel() }
        label.font = .monospacedDigitSystemFont(ofSize: 44, weight: .semibold)
        label.alignment = .center
        hint.alignment = .center
        label.frame = NSRect(x: 0, y: 36, width: Self.size.width, height: 56)
        hint.frame = NSRect(x: 0, y: 16, width: Self.size.width, height: 15)
        content.addSubview(label)
        content.addSubview(hint)
        panel.contentView = Appearance.surface(containing: content, cornerRadius: 26)
        panel.becomesKeyOnlyIfNeeded = true
    }

    func start(seconds: Int, completion: @escaping () -> Void) {
        cancel()
        remaining = seconds
        self.completion = completion
        label.stringValue = "\(seconds)"
        let visible = NSScreen.underMouse.visibleFrame
        let origin = NSPoint(x: visible.maxX - Self.size.width - 24, y: visible.maxY - Self.size.height - 24)
        panel.setFrame(NSRect(origin: origin, size: Self.size), display: true)
        panel.orderFrontRegardless()
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func cancel() {
        timer?.invalidate()
        timer = nil
        completion = nil
        panel.orderOut(nil)
    }

    private func tick() {
        remaining -= 1
        guard remaining <= 0 else { return label.stringValue = "\(remaining)" }
        let finished = completion
        cancel()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { finished?() }
    }
}
