import AppKit
import Carbon.HIToolbox
import TrioCore

@MainActor
private final class PinView: NSView {
    private(set) var image: CGImage
    let imageScale: CGFloat
    private let naturalSize: CGSize
    private var zoom: CGFloat = 1
    private var canvas: AnnotationCanvas?
    private var toolbar: AnnotationToolbar?
    private var toolbarPanel: OverlayPanel?
    var onClose: (() -> Void)?
    var onIgnoreMouse: (() -> Void)?

    init(image: CGImage, scale: CGFloat, size: CGSize) {
        self.image = image
        imageScale = scale
        naturalSize = size
        super.init(frame: CGRect(origin: .zero, size: size))
        wantsLayer = true
        layer?.contents = Self.displayable(image)
        layer?.contentsGravity = .resize
        layer?.minificationFilter = .trilinear
        layer?.cornerRadius = 4
        layer?.masksToBounds = true
        layer?.borderColor = NSColor.separatorColor.cgColor
        layer?.borderWidth = 0.5
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("贴图")
    }

    required init?(coder: NSCoder) { nil }

    private static func displayable(_ image: CGImage) -> CGImage {
        let limit = 8_192
        let longest = max(image.width, image.height)
        guard longest > limit else { return image }
        let factor = CGFloat(limit) / CGFloat(longest)
        let width = max(1, Int(CGFloat(image.width) * factor))
        let height = max(1, Int(CGFloat(image.height) * factor))
        let space = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return image }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage() ?? image
    }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        window?.makeKeyAndOrderFront(nil)
        canvas?.deselect()
        if event.clickCount == 2, canvas == nil { onClose?() } else { window?.performDrag(with: event) }
    }

    override func scrollWheel(with event: NSEvent) {
        guard canvas == nil, event.momentumPhase.isEmpty else { return }
        let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY * 0.004 : event.scrollingDeltaY * 0.05
        if event.modifierFlags.contains(.option) {
            window?.alphaValue = min(1, max(0.15, (window?.alphaValue ?? 1) + delta))
        } else {
            setZoom(zoom * (1 + delta), around: NSEvent.mouseLocation)
        }
    }

    override func magnify(with event: NSEvent) { if canvas == nil { setZoom(zoom * (1 + event.magnification), around: NSEvent.mouseLocation) } }

    private func setZoom(_ requested: CGFloat, around anchor: CGPoint) {
        guard let window else { return }
        let minimum = min(1, 40 / min(naturalSize.width, naturalSize.height))
        zoom = min(max(requested, minimum), 8)
        let size = CGSize(width: (naturalSize.width * zoom).rounded(), height: (naturalSize.height * zoom).rounded())
        let old = window.frame
        let relative = CGPoint(x: (anchor.x - old.minX) / old.width, y: (anchor.y - old.minY) / old.height)
        window.setFrame(CGRect(x: anchor.x - relative.x * size.width, y: anchor.y - relative.y * size.height, width: size.width, height: size.height), display: true)
    }

    override func keyDown(with event: NSEvent) {
        if canvas?.handleSelectionKey(event) == true { return }
        switch Int(event.keyCode) {
        case kVK_ANSI_V: if canvas != nil { toolbar?.select(nil) }
        case kVK_Escape: if canvas != nil { stepBack() } else { onClose?() }
        case kVK_Space: if canvas == nil { annotate() }
        case kVK_Return: if canvas != nil { finishAnnotating(keep: true) }
        default:
            guard canvas != nil, let number = event.charactersIgnoringModifiers.flatMap(Int.init), let tool = AnnotationTool(rawValue: number - 1) else { return }
            toolbar?.toggle(tool)
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.modifierFlags.contains(.command), !(window?.firstResponder is NSText) else { return false }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "c": copyImage()
        case "s": saveImage()
        case "w": onClose?()
        case "0": actualSize()
        case "z": if event.modifierFlags.contains(.shift) { canvas?.redo() } else { canvas?.undo() }
        default: return false
        }
        return true
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard canvas == nil else { return nil }
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = .command) {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            item.target = self
        }
        add("标记", #selector(annotate), " ", [])
        add("拷贝", #selector(copyImage), "c")
        add("保存…", #selector(saveImage), "s")
        menu.addItem(.separator())
        add("实际大小", #selector(actualSize), "0")
        add("鼠标穿透", #selector(ignoreMouse))
        menu.addItem(.separator())
        add("关闭", #selector(close), "w")
        return menu
    }

    @objc private func copyImage() { if bakeIfNeeded() { ImageExport.copy(image, scale: imageScale) } }
    @objc private func saveImage() { if bakeIfNeeded() { ImageExport.save(image, scale: imageScale) } }
    @objc private func close() { onClose?() }
    @objc private func ignoreMouse() { window?.ignoresMouseEvents = true; onIgnoreMouse?() }
    @objc private func actualSize() {
        guard let window else { return }
        window.alphaValue = 1
        setZoom(1, around: CGPoint(x: window.frame.midX, y: window.frame.midY))
    }

    private func bakeIfNeeded() -> Bool { canvas == nil || finishAnnotating(keep: true) }

    private func stepBack() {
        guard let canvas else { return }
        if let tool = canvas.tool { toolbar?.toggle(tool) } else { discardAnnotations() }
    }

    private func discardAnnotations() {
        if canvas?.document.isEmpty == false {
            let alert = NSAlert()
            alert.messageText = "放弃这次标记？"
            alert.informativeText = "打码和标注都会移除，露出原图。"
            alert.addButton(withTitle: "继续编辑")
            alert.addButton(withTitle: "放弃").hasDestructiveAction = true
            NSApp.activate()
            guard alert.runModal() == .alertSecondButtonReturn else { return }
        }
        finishAnnotating(keep: false)
    }

    @objc func annotate() {
        guard canvas == nil, let window else { return }
        let canvas = AnnotationCanvas(image: image, pointSize: naturalSize)
        canvas.frame = bounds
        canvas.bounds = CGRect(origin: .zero, size: naturalSize)
        addSubview(canvas)
        let toolbar = AnnotationToolbar(canvas: canvas, actions: [
            .init(symbol: "xmark", title: "放弃标记（esc）") { [weak self] in self?.discardAnnotations() },
            .init(symbol: "checkmark", title: "完成（↩）", tint: .controlAccentColor) { [weak self] in self?.finishAnnotating(keep: true) },
        ])
        let panel = OverlayPanel(level: .floating)
        panel.contentView = Appearance.surface(containing: toolbar, cornerRadius: 16)
        panel.becomesKeyOnlyIfNeeded = true
        toolbar.onLayoutChange = { [weak self] in self?.placeToolbar() }
        self.canvas = canvas
        self.toolbar = toolbar
        toolbarPanel = panel
        toolbar.toggle(.rectangle)
        window.addChildWindow(panel, ordered: .above)
        window.makeKey()
    }

    private func placeToolbar() {
        guard let window, let toolbar, let toolbarPanel else { return }
        let size = toolbar.preferredSize
        let visible = (window.screen ?? .underMouse).visibleFrame
        var origin = CGPoint(x: window.frame.midX - size.width / 2, y: window.frame.minY - size.height - 10)
        if origin.y < visible.minY { origin.y = min(window.frame.maxY + 10, visible.maxY - size.height) }
        origin.x = min(max(origin.x, visible.minX + 4), visible.maxX - size.width - 4)
        toolbarPanel.setFrame(CGRect(origin: origin, size: size), display: true)
        toolbar.frame = CGRect(origin: .zero, size: size)
    }

    @discardableResult
    func finishAnnotating(keep: Bool) -> Bool {
        guard let canvas else { return true }
        if keep {
            guard let result = canvas.flattened(crop: CGRect(origin: .zero, size: naturalSize)) else {
                NSSound.beep()
                return false
            }
            image = result
            layer?.contents = Self.displayable(result)
        }
        canvas.removeFromSuperview()
        if let toolbarPanel {
            window?.removeChildWindow(toolbarPanel)
            toolbarPanel.orderOut(nil)
        }
        self.canvas = nil
        toolbar = nil
        toolbarPanel = nil
        window?.makeFirstResponder(self)
        return true
    }
}

@MainActor
final class PinController {
    private var panels: [OverlayPanel] = []
    var count: Int { panels.count }
    var hasClickThrough: Bool { panels.contains(where: \.ignoresMouseEvents) }

    func pin(_ image: CGImage, scale: CGFloat, frame: CGRect) {
        let panel = OverlayPanel(level: .floating)
        let view = PinView(image: image, scale: scale, size: frame.size)
        panel.contentView = view
        panel.setFrame(frame, display: true)
        view.onClose = { [weak self, weak panel] in if let panel { self?.close(panel) } }
        panels.append(panel)
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(view)
    }

    func pinFitted(_ image: CGImage, scale: CGFloat) {
        _ = pin(NSImage(cgImage: image, size: NSSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)))
    }

    func pinPasteboard() -> Bool {
        let board = NSPasteboard.general
        let isPrivate = ClipboardPolicy.isConcealed(types: (board.types ?? []).map(\.rawValue))
        if isPrivate { return false }
        if let url = (board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL])?.first, let image = NSImage(contentsOf: url), image.isValid {
            return pin(image)
        }
        if let data = board.data(forType: .png) ?? board.data(forType: .tiff), let image = NSImage(data: data) { return pin(image) }
        if let text = board.string(forType: .string) { return pin(text) }
        return false
    }

    func pin(_ entry: ClipboardEntry) -> Bool {
        if let data = entry.imageData, let image = NSImage(data: data) { return pin(image) }
        if let url = entry.fileURLs.first { return NSImage(contentsOf: url).map(pin) ?? pin(entry.preview) }
        return entry.plainText.map(pin) ?? false
    }

    func closeAll() { panels.forEach(close) }
    func disableClickThrough() { panels.forEach { $0.ignoresMouseEvents = false } }

    private func close(_ panel: OverlayPanel) {
        (panel.contentView as? PinView)?.finishAnnotating(keep: false)
        panel.orderOut(nil)
        panels.removeAll { $0 === panel }
    }

    private func pin(_ image: NSImage) -> Bool {
        guard let bitmap = image.cgImage(forProposedRect: nil, context: nil, hints: nil), image.size.width > 0, image.size.height > 0 else { return false }
        let visible = NSScreen.underMouse.visibleFrame
        let fit = min(1, visible.width * 0.8 / image.size.width, visible.height * 0.8 / image.size.height)
        let size = CGSize(width: max(1, (image.size.width * fit).rounded()), height: max(1, (image.size.height * fit).rounded()))
        pin(bitmap, scale: CGFloat(bitmap.width) / size.width, frame: centered(size))
        return true
    }

    private func pin(_ text: String) -> Bool {
        let text = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(5_000))
        guard !text.isEmpty else { return false }
        let attributed = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.black])
        let options: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
        let limit = CGSize(width: 480, height: NSScreen.underMouse.visibleFrame.height * 0.8 - 28)
        let measured = attributed.boundingRect(with: limit, options: options)
        let size = CGSize(width: ceil(min(measured.width, limit.width)) + 32, height: ceil(min(measured.height, limit.height)) + 28)
        let scale: CGFloat = 2
        guard let context = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        context.scaleBy(x: scale, y: scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        NSColor.white.setFill()
        CGRect(origin: .zero, size: size).fill()
        attributed.draw(with: CGRect(x: 16, y: 14, width: size.width - 32, height: size.height - 28), options: options)
        NSGraphicsContext.restoreGraphicsState()
        guard let image = context.makeImage() else { return false }
        pin(image, scale: scale, frame: centered(size))
        return true
    }

    private func centered(_ size: CGSize) -> CGRect {
        let visible = NSScreen.underMouse.visibleFrame
        let offset = CGFloat(panels.count % 8) * 24
        return CGRect(x: (visible.midX - size.width / 2 + offset).rounded(), y: (visible.midY - size.height / 2 - offset).rounded(), width: size.width, height: size.height)
    }
}
