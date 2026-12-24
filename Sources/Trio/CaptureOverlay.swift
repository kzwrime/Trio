import AppKit
import Carbon.HIToolbox
import TrioCore

private extension ResizeHandle {
    var cursor: NSCursor {
        guard #available(macOS 15.0, *) else { return .crosshair }
        let position: NSCursor.FrameResizePosition = switch self {
        case .topLeft: .topLeft
        case .top: .top
        case .topRight: .topRight
        case .right: .right
        case .bottomRight: .bottomRight
        case .bottom: .bottom
        case .bottomLeft: .bottomLeft
        case .left: .left
        }
        return .frameResize(position: position, directions: .all)
    }
}

@MainActor
private final class LoupeView: NSView {
    private let image: CGImage
    private let scale: CGFloat
    private let picture = CALayer()
    private let crosshair = CAShapeLayer()
    private let label = NSTextField.label(size: 11, weight: .medium, color: .white)
    private(set) var hex = ""
    private static let samples = 17
    private static let side: CGFloat = 136

    init(image: CGImage, scale: CGFloat) {
        self.image = image
        self.scale = scale
        super.init(frame: NSRect(x: 0, y: 0, width: Self.side, height: Self.side + 38))
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.masksToBounds = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.8).cgColor
        layer?.borderColor = NSColor.black.withAlphaComponent(0.35).cgColor
        layer?.borderWidth = 1
        picture.frame = CGRect(x: 0, y: 38, width: Self.side, height: Self.side)
        picture.magnificationFilter = .nearest
        picture.contentsGravity = .resize
        let cell = Self.side / CGFloat(Self.samples)
        crosshair.path = CGPath(rect: CGRect(x: cell * CGFloat(Self.samples / 2), y: 38 + cell * CGFloat(Self.samples / 2), width: cell, height: cell), transform: nil)
        crosshair.strokeColor = NSColor.controlAccentColor.cgColor
        crosshair.fillColor = nil
        crosshair.lineWidth = 1.5
        layer?.addSublayer(picture)
        layer?.addSublayer(crosshair)
        label.maximumNumberOfLines = 2
        label.alignment = .center
        label.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        label.frame = NSRect(x: 4, y: 4, width: Self.side - 8, height: 30)
        addSubview(label)
    }

    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func update(at point: CGPoint, inside bounds: CGRect) {
        let column = min(max(Int(point.x * scale), 0), image.width - 1)
        let row = min(max(image.height - 1 - Int(point.y * scale), 0), image.height - 1)
        let half = Self.samples / 2
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let info = CGImageAlphaInfo.premultipliedLast.rawValue
        if let context = CGContext(data: nil, width: Self.samples, height: Self.samples, bitsPerComponent: 8, bytesPerRow: Self.samples * 4, space: space, bitmapInfo: info) {
            let area = CGRect(x: column - half, y: row - half, width: Self.samples, height: Self.samples)
            let visible = area.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
            if let crop = image.cropping(to: visible) {
                context.interpolationQuality = .none
                context.draw(crop, in: CGRect(x: visible.minX - area.minX, y: area.maxY - visible.maxY, width: visible.width, height: visible.height))
            }
            if let data = context.data {
                let pixel = data.advanced(by: half * Self.samples * 4 + half * 4).assumingMemoryBound(to: UInt8.self)
                hex = String(format: "#%02X%02X%02X", pixel[0], pixel[1], pixel[2])
            }
            picture.contents = context.makeImage()
        }
        label.stringValue = "\(column), \(row)\n\(hex)  C 拷贝"
        var origin = CGPoint(x: point.x + 20, y: point.y - frame.height - 20)
        if origin.x + frame.width > bounds.maxX { origin.x = point.x - frame.width - 20 }
        if origin.y < bounds.minY { origin.y = point.y + 20 }
        setFrameOrigin(origin)
    }
}

enum CaptureOutcome { case cancel, copy, save, pin, scroll, record }

@MainActor
private final class CaptureOverlayView: NSView {
    private enum Drag { case selecting(CGPoint), moving(CGPoint, CGRect), resizing(ResizeHandle, CGRect) }

    private let capture: DisplayCapture
    private let targets: [CGRect]
    private let dim = CAShapeLayer()
    private let border = CAShapeLayer()
    private let handles = CAShapeLayer()
    private let sizeLabel = NSTextField.label(size: 11, weight: .medium, color: .white)
    private let loupe: LoupeView
    private let canvas: AnnotationCanvas
    private var toolbar: AnnotationToolbar!
    private var toolbarSurface: NSView!
    private var selection: CGRect?
    private var hover: CGRect
    private var drag: Drag?
    var onOutcome: ((CaptureOutcome) -> Void)?
    var onBeginSelection: (() -> Bool)?
    var canTakeFocus: (() -> Bool)?
    var immediateOutcome: CaptureOutcome?
    var hasSelection: Bool { selection != nil }
    var hasAnnotations: Bool { !canvas.document.isEmpty }

    init(capture: DisplayCapture, targets: [CGRect]) {
        self.capture = capture
        self.targets = targets
        let size = capture.screen.frame.size
        hover = CGRect(origin: .zero, size: size)
        loupe = LoupeView(image: capture.image, scale: capture.scale)
        canvas = AnnotationCanvas(image: capture.image, pointSize: size)
        super.init(frame: CGRect(origin: .zero, size: size))
        wantsLayer = true
        layer?.contents = capture.image
        layer?.contentsGravity = .resize
        dim.fillColor = NSColor.black.withAlphaComponent(0.42).cgColor
        dim.fillRule = .evenOdd
        border.fillColor = nil
        border.strokeColor = NSColor.controlAccentColor.cgColor
        border.lineWidth = 1.5
        handles.fillColor = NSColor.white.cgColor
        handles.strokeColor = NSColor.controlAccentColor.cgColor
        handles.lineWidth = 1.5
        for shape in [dim, border, handles] {
            shape.actions = ["path": NSNull()]
            shape.frame = bounds
            shape.contentsScale = capture.screen.backingScaleFactor
            layer?.addSublayer(shape)
        }
        addSubview(canvas)
        sizeLabel.wantsLayer = true
        sizeLabel.alignment = .center
        sizeLabel.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.7).cgColor
        sizeLabel.layer?.cornerRadius = 6
        sizeLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        addSubview(sizeLabel)
        addSubview(loupe)
        toolbar = AnnotationToolbar(canvas: canvas, actions: [
            .init(symbol: "xmark", title: "取消（esc）") { [weak self] in self?.onOutcome?(.cancel) },
            .init(symbol: "scroll", title: "滚动长截图（⌘L），请在标注之前使用", isAvailable: { [weak canvas] in canvas?.document.isEmpty == true }) { [weak self] in self?.onOutcome?(.scroll) },
            .init(symbol: "record.circle", title: "录制这个区域（⌘R），请在标注之前使用", isAvailable: { [weak canvas] in canvas?.document.isEmpty == true }) { [weak self] in self?.onOutcome?(.record) },
            .init(symbol: "square.and.arrow.down", title: "保存（⌘S）") { [weak self] in self?.onOutcome?(.save) },
            .init(symbol: "pin", title: "贴到屏幕（⌘P 或 F3）") { [weak self] in self?.onOutcome?(.pin) },
            .init(symbol: "doc.on.doc", title: "拷贝（↩）", tint: .controlAccentColor) { [weak self] in self?.onOutcome?(.copy) },
        ])
        toolbar.onLayoutChange = { [weak self] in self?.refresh() }
        toolbarSurface = Appearance.surface(containing: toolbar, cornerRadius: 16)
        toolbarSurface.isHidden = true
        addSubview(toolbarSurface)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        refresh()
    }

    required init?(coder: NSCoder) { nil }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    var selectedRect: CGRect? { selection }

    var result: (image: CGImage, rect: CGRect)? {
        guard let selection, let image = canvas.flattened(crop: selection) else { return nil }
        return (image, selection)
    }

    func clearSelection() {
        guard selection != nil else { return }
        selection = nil
        canvas.tool = nil
        canvas.reset()
        refresh()
    }

    func pointerMoved(to point: CGPoint) {
        guard selection == nil, drag == nil else { return updateCursor(point) }
        hover = targets.first { $0.contains(point) }?.intersection(bounds) ?? bounds
        loupe.isHidden = !bounds.contains(point)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        loupe.update(at: point, inside: bounds)
        refresh()
        CATransaction.commit()
        NSCursor.crosshair.set()
    }

    override func mouseMoved(with event: NSEvent) { pointerMoved(to: convert(event.locationInWindow, from: nil)) }
    override func mouseEntered(with event: NSEvent) { if selection == nil, canTakeFocus?() != false { window?.makeKey() } }
    override func mouseExited(with event: NSEvent) { loupe.isHidden = true }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if selection == nil, onBeginSelection?() == false { return NSSound.beep() }
        canvas.commitText()
        canvas.deselect()
        window?.makeKey()
        if let selection {
            if let handle = ResizeHandle.hit(point, in: selection, tolerance: 8) {
                drag = .resizing(handle, selection)
            } else if selection.contains(point) {
                if event.clickCount == 2 { onOutcome?(.copy) } else { drag = .moving(point, selection) }
            } else if canvas.document.isEmpty {
                self.selection = nil
                drag = .selecting(point)
                refresh()
            }
        } else {
            drag = .selecting(point)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let location = convert(event.locationInWindow, from: nil)
        let point = CGPoint(x: min(max(location.x, 0), bounds.maxX), y: min(max(location.y, 0), bounds.maxY))
        switch drag {
        case .selecting(let start):
            guard selection != nil || hypot(point.x - start.x, point.y - start.y) > 3 else { return }
            selection = Geometry.rect(from: start, to: point, square: event.modifierFlags.contains(.shift)).intersection(bounds)
            loupe.isHidden = false
            loupe.update(at: point, inside: bounds)
        case .moving(let start, let original):
            selection = Geometry.clamp(original.offsetBy(dx: point.x - start.x, dy: point.y - start.y), inside: bounds)
        case .resizing(let handle, let original):
            selection = handle.resize(original, to: point)
        case nil: return
        }
        refresh()
    }

    override func mouseUp(with event: NSEvent) {
        guard let drag else { return }
        self.drag = nil
        if case .selecting = drag, selection == nil { selection = hover }
        if let current = selection, current.width < 2 || current.height < 2 { selection = nil }
        loupe.isHidden = selection != nil
        refresh()
        updateCursor(convert(event.locationInWindow, from: nil))
        if let immediateOutcome, selection != nil { onOutcome?(immediateOutcome) }
    }

    override func rightMouseDown(with event: NSEvent) {
        if selection != nil, canvas.document.isEmpty { clearSelection() } else { onOutcome?(.cancel) }
    }

    override func keyDown(with event: NSEvent) {
        if canvas.handleSelectionKey(event) { return }
        let command = event.modifierFlags.contains(.command)
        let character = event.charactersIgnoringModifiers?.lowercased() ?? ""
        switch Int(event.keyCode) {
        case kVK_Escape:
            if let tool = canvas.tool { toolbar.toggle(tool) } else { onOutcome?(.cancel) }
        case kVK_Return, kVK_ANSI_KeypadEnter: if selection != nil { onOutcome?(.copy) }
        case kVK_F3: if selection != nil { onOutcome?(.pin) }
        case kVK_LeftArrow: nudge(-1, 0, event)
        case kVK_RightArrow: nudge(1, 0, event)
        case kVK_UpArrow: nudge(0, 1, event)
        case kVK_DownArrow: nudge(0, -1, event)
        default:
            if !command, character == "c", selection == nil {
                NSPasteboard.general.prepareForNewContents(with: .currentHostOnly)
                NSPasteboard.general.setString(loupe.hex, forType: .string)
                onOutcome?(.cancel)
            } else if !command, character == "v", selection != nil {
                toolbar.select(nil)
            } else if !command, selection != nil, let number = Int(character), let tool = AnnotationTool(rawValue: number - 1) {
                toolbar.toggle(tool)
            }
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.modifierFlags.contains(.command), !(window?.firstResponder is NSText), selection != nil else { return false }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "c": onOutcome?(.copy)
        case "s": onOutcome?(.save)
        case "p": onOutcome?(.pin)
        case "r": if hasAnnotations { NSSound.beep() } else { onOutcome?(.record) }
        case "l": if hasAnnotations { NSSound.beep() } else { onOutcome?(.scroll) }
        case "z": if event.modifierFlags.contains(.shift) { canvas.redo() } else { canvas.undo() }
        default: return false
        }
        return true
    }

    private func nudge(_ horizontal: CGFloat, _ vertical: CGFloat, _ event: NSEvent) {
        guard let current = selection else { return }
        let step = 1 / capture.scale * (event.modifierFlags.contains(.option) ? 10 : 1)
        if event.modifierFlags.contains(.shift) {
            var resized = current
            resized.size.width = max(2, resized.width + horizontal * step)
            resized.size.height = max(2, resized.height - vertical * step)
            resized.origin.y = current.maxY - resized.height
            selection = resized.intersection(bounds)
        } else {
            selection = Geometry.clamp(current.offsetBy(dx: horizontal * step, dy: vertical * step), inside: bounds)
        }
        refresh()
    }

    private func updateCursor(_ point: CGPoint) {
        guard let selection, canvas.tool == nil || !selection.contains(point) else { return }
        if canvas.hasAnnotation(at: point) {
            NSCursor.pointingHand.set()
        } else if let handle = ResizeHandle.hit(point, in: selection, tolerance: 8) {
            handle.cursor.set()
        } else if selection.contains(point) {
            NSCursor.openHand.set()
        } else {
            NSCursor.arrow.set()
        }
    }

    private func refresh() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let rect = selection ?? hover
        let mask = CGMutablePath()
        mask.addRect(bounds)
        mask.addRect(rect)
        dim.path = mask
        border.path = CGPath(rect: rect, transform: nil)
        let isSettled = selection != nil && drag == nil
        let dots = CGMutablePath()
        if selection != nil {
            for handle in ResizeHandle.allCases {
                let center = handle.position(in: rect)
                dots.addEllipse(in: CGRect(x: center.x - 4, y: center.y - 4, width: 8, height: 8))
            }
        }
        handles.path = dots
        canvas.isHidden = selection == nil
        if let selection { canvas.place(over: selection) }

        sizeLabel.stringValue = "\(Int((rect.width * capture.scale).rounded())) × \(Int((rect.height * capture.scale).rounded()))"
        let labelSize = NSSize(width: sizeLabel.intrinsicContentSize.width + 14, height: sizeLabel.intrinsicContentSize.height + 2)
        let labelY = rect.maxY + 6 + labelSize.height <= bounds.maxY ? rect.maxY + 6 : rect.maxY - labelSize.height - 6
        sizeLabel.frame = NSRect(origin: NSPoint(x: max(rect.minX, 4), y: labelY), size: labelSize)

        toolbarSurface.isHidden = !isSettled
        guard isSettled else { return }
        let size = toolbar.preferredSize
        var origin = CGPoint(x: rect.maxX - size.width, y: rect.minY - size.height - 10)
        if origin.y < 4 { origin.y = rect.maxY + 10 }
        if origin.y + size.height > bounds.maxY - 4 { origin.y = rect.minY + 10 }
        origin.x = min(max(origin.x, 4), bounds.maxX - size.width - 4)
        toolbarSurface.frame = CGRect(origin: origin, size: size)
        toolbar.frame = CGRect(origin: .zero, size: size)
    }
}

@MainActor
final class CaptureController {
    private let capturer: ScreenCapturer
    private var panels: [OverlayPanel] = []
    private var isCapturing = false
    var onPin: ((CGImage, CGFloat, CGRect) -> Void)?
    var onScroll: ((CGRect, NSScreen) -> Void)?
    var onRecord: ((CGRect, NSScreen) -> Void)?
    var onFailure: ((Error) -> Void)?

    init(capturer: ScreenCapturer) { self.capturer = capturer }

    func begin(eventTime: TimeInterval, immediateOutcome: CaptureOutcome? = nil) {
        guard panels.isEmpty, !isCapturing else { return }
        isCapturing = true
        let windows = ServerWindow.list(onScreenOnly: true).map { Geometry.flipped($0.frame, primaryHeight: NSScreen.primaryHeight) }
        Task {
            defer { isCapturing = false }
            do {
                show(try await capturer.captureDisplays(), windows: windows, immediateOutcome: immediateOutcome)
                LatencyMeter.shared.record(.capture, since: eventTime)
            } catch {
                onFailure?(error)
            }
        }
    }

    func show(_ captures: [DisplayCapture], windows: [CGRect], immediateOutcome: CaptureOutcome? = nil) {
        for capture in captures {
            let frame = capture.screen.frame
            let view = CaptureOverlayView(capture: capture, targets: windows.map { $0.offsetBy(dx: -frame.minX, dy: -frame.minY) })
            let panel = OverlayPanel(level: .screenSaver, shadow: false)
            panel.isOpaque = true
            panel.acceptsMouseMovedEvents = true
            panel.contentView = view
            panel.setFrame(frame, display: true)
            view.onOutcome = { [weak self, weak view] in self?.finish($0, view: view, capture: capture) }
            view.onBeginSelection = { [weak self, weak view] in
                let others = self?.panels.compactMap { $0.contentView as? CaptureOverlayView }.filter { $0 !== view } ?? []
                guard !others.contains(where: \.hasAnnotations) else { return false }
                others.forEach { $0.clearSelection() }
                return true
            }
            view.canTakeFocus = { [weak self] in
                self?.panels.contains { ($0.contentView as? CaptureOverlayView)?.hasSelection == true } != true
            }
            view.immediateOutcome = immediateOutcome
            panels.append(panel)
        }
        let mouse = NSEvent.mouseLocation
        for panel in panels {
            panel.orderFrontRegardless()
            if NSMouseInRect(mouse, panel.frame, false) { panel.makeKey() }
            panel.makeFirstResponder(panel.contentView)
            (panel.contentView as? CaptureOverlayView)?.pointerMoved(to: CGPoint(x: mouse.x - panel.frame.minX, y: mouse.y - panel.frame.minY))
        }
    }

    private func finish(_ outcome: CaptureOutcome, view: CaptureOverlayView?, capture: DisplayCapture) {
        if outcome == .scroll || outcome == .record {
            guard let rect = view?.selectedRect else { return NSSound.beep() }
            panels.forEach { $0.orderOut(nil) }
            panels.removeAll()
            NSCursor.arrow.set()
            let begin = outcome == .scroll ? onScroll : onRecord
            begin?(rect.offsetBy(dx: capture.screen.frame.minX, dy: capture.screen.frame.minY), capture.screen)
            return
        }
        let result = outcome == .cancel ? nil : view?.result
        if outcome != .cancel, result == nil { return NSSound.beep() }
        panels.forEach { $0.orderOut(nil) }
        NSCursor.arrow.set()
        if outcome == .save, let result {
            let key = view?.window
            return ImageExport.save(result.image, scale: capture.scale) { [weak self] succeeded in
                guard let self else { return }
                if succeeded { return self.panels.removeAll() }
                self.panels.forEach { $0.orderFrontRegardless() }
                key?.makeKey()
            }
        }
        panels.removeAll()
        guard let result else { return }
        switch outcome {
        case .copy: ImageExport.copy(result.image, scale: capture.scale)
        case .pin: onPin?(result.image, capture.scale, result.rect.offsetBy(dx: capture.screen.frame.minX, dy: capture.screen.frame.minY))
        case .save, .cancel, .scroll, .record: break
        }
    }
}
