import AppKit
import os
import TrioCore

enum Log {
    static let general = Logger(subsystem: "local.trio.app", category: "general")
}

@MainActor
final class LatencyMeter: ObservableObject {
    enum Metric: String, CaseIterable {
        case switcher = "窗口切换器"
        case clipboard = "剪贴板面板"
        case capture = "截图画面就绪"
    }

    static let shared = LatencyMeter()
    @Published private(set) var samples: [Metric: [Double]] = [:]

    func record(_ metric: Metric, since eventTime: TimeInterval) {
        CATransaction.flush()
        let milliseconds = (ProcessInfo.processInfo.systemUptime - eventTime) * 1_000
        samples[metric, default: []].append(milliseconds)
        if samples[metric]!.count > 200 { samples[metric]!.removeFirst() }
    }

    func summary(_ metric: Metric) -> String {
        guard let values = samples[metric]?.sorted(), let last = samples[metric]?.last else { return "尚无数据" }
        return String(format: "最近 %.1f ms · 中位 %.1f ms · 最大 %.1f ms（%d 次）", last, values[values.count / 2], values[values.count - 1], values.count)
    }
}

final class OverlayPanel: NSPanel {
    var onKeyDown: ((NSEvent) -> Bool)?
    var onKeyPreview: ((NSEvent) -> Bool)?
    var onKeyEquivalent: ((NSEvent) -> Bool)?
    var onResignKey: (() -> Void)?
    var onFlagsChanged: ((NSEvent) -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(level: NSWindow.Level, shadow: Bool = true) {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        self.level = level
        isOpaque = false
        backgroundColor = .clear
        hasShadow = shadow
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
    }

    func prewarm() {
        alphaValue = 0
        ignoresMouseEvents = true
        orderFrontRegardless()
        displayIfNeeded()
        CATransaction.flush()
        orderOut(nil)
        ignoresMouseEvents = false
        alphaValue = 1
    }

    /// Lets the owner see keys and modifiers before a focused text field does.
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, onKeyPreview?(event) == true { return }
        if event.type == .flagsChanged { onFlagsChanged?(event) }
        super.sendEvent(event)
    }

    override func keyDown(with event: NSEvent) {
        if onKeyDown?(event) != true { super.keyDown(with: event) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if onKeyEquivalent?(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func resignKey() {
        super.resignKey()
        onResignKey?()
    }
}

enum Appearance {
    /// The one selection colour used by every list in the app.
    static var selection: NSColor { .controlAccentColor.withAlphaComponent(0.2) }

    @MainActor
    static func surface(containing content: NSView, cornerRadius: CGFloat) -> NSView {
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.cornerRadius = cornerRadius
            glass.contentView = content
            // A key window outlines its shadow. Around bare glass that outline is square, so clip to the rounded shape.
            let clip = NSView()
            clip.wantsLayer = true
            clip.layer?.cornerRadius = cornerRadius
            clip.layer?.masksToBounds = true
            glass.frame = clip.bounds
            glass.autoresizingMask = [.width, .height]
            clip.addSubview(glass)
            return clip
        }
        let effect = NSVisualEffectView()
        effect.material = .popover
        effect.state = .active
        effect.blendingMode = .behindWindow
        let side = cornerRadius * 2 + 1
        let mask = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius).fill()
            return true
        }
        mask.capInsets = NSEdgeInsets(top: cornerRadius, left: cornerRadius, bottom: cornerRadius, right: cornerRadius)
        mask.resizingMode = .stretch
        effect.maskImage = mask
        content.frame = effect.bounds
        content.autoresizingMask = [.width, .height]
        effect.addSubview(content)
        return effect
    }
}

extension NSScreen {
    static var underMouse: NSScreen {
        let availableScreens = screens
        if let index = Geometry.screenIndex(for: NSEvent.mouseLocation, in: availableScreens.map(\.frame)) {
            return availableScreens[index]
        }
        return main ?? availableScreens[0]
    }

    static var primaryHeight: CGFloat { screens.first?.frame.height ?? 0 }

    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }
}

extension NSTextField {
    static func label(_ text: String = "", size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor = .labelColor) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = .systemFont(ofSize: size, weight: weight)
        field.textColor = color
        field.lineBreakMode = .byTruncatingTail
        field.maximumNumberOfLines = 1
        return field
    }
}
