import AppKit
import Carbon.HIToolbox
import TrioCore

enum AnnotationTool: Int, CaseIterable {
    case rectangle, ellipse, arrow, pen, highlighter, redact, text, badge

    var symbol: String {
        switch self {
        case .rectangle: "rectangle"
        case .ellipse: "circle"
        case .arrow: "arrow.up.right"
        case .pen: "scribble.variable"
        case .highlighter: "highlighter"
        case .redact: "checkerboard.rectangle"
        case .text: "t.square"
        case .badge: "1.circle"
        }
    }

    var title: String {
        switch self {
        case .rectangle: "矩形"
        case .ellipse: "椭圆"
        case .arrow: "箭头"
        case .pen: "画笔"
        case .highlighter: "荧光笔"
        case .redact: "打码"
        case .text: "文字"
        case .badge: "序号"
        }
    }
}

enum RedactionArea: String, CaseIterable {
    case brush, rectangle

    var symbol: String { self == .brush ? "scribble" : "rectangle.dashed" }
    var title: String { self == .brush ? "笔绘" : "方形" }
}

extension Redaction.Fill {
    var symbol: String {
        switch self {
        case .mosaic: "square.grid.3x3.fill"
        case .solid: "square.fill"
        }
    }

    var title: String {
        switch self {
        case .mosaic: "马赛克"
        case .solid: "实心"
        }
    }
}

extension ArrowStyle.Body {
    var title: String {
        switch self {
        case .filled: "实心箭头"
        case .open: "线条箭头"
        case .dashed: "虚线箭头"
        case .tapered: "渐粗箭头"
        }
    }

    @MainActor var icon: NSImage {
        let image = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { _ in
            NSColor.black.setStroke()
            NSColor.black.setFill()
            let (tail, tip) = (NSPoint(x: 3.2, y: 3.2), NSPoint(x: 12.8, y: 12.8))
            func line(_ points: [NSPoint], closed: Bool = false) -> NSBezierPath {
                let path = NSBezierPath()
                path.move(to: points[0])
                points.dropFirst().forEach { path.line(to: $0) }
                if closed { path.close() }
                path.lineWidth = 1.3
                path.lineCapStyle = .round
                path.lineJoinStyle = .round
                return path
            }
            let head = line([NSPoint(x: 7.4, y: 12.8), tip, NSPoint(x: 12.8, y: 7.4)], closed: self != .open)
            switch self {
            case .open: line([tail, tip]).stroke()
            case .filled: line([tail, NSPoint(x: 10.2, y: 10.2)]).stroke()
            case .dashed:
                let shaft = line([tail, NSPoint(x: 9.2, y: 9.2)])
                shaft.setLineDash([1.2, 2.8], count: 2, phase: 0)
                shaft.stroke()
            case .tapered: line([tail, NSPoint(x: 9, y: 11), NSPoint(x: 11, y: 9)], closed: true).fill()
            }
            if self != .open { head.fill(); head.lineWidth = 0.8 }
            head.stroke()
            return true
        }
        image.isTemplate = true
        return image
    }
}

extension AnnotationTool {
    init(_ shape: Annotation.Shape) {
        self = switch shape {
        case .rectangle: .rectangle
        case .ellipse: .ellipse
        case .arrow: .arrow
        case .pen: .pen
        case .highlighter: .highlighter
        case .redaction: .redact
        case .text: .text
        case .badge: .badge
        }
    }
}

@MainActor
final class AnnotationCanvas: NSView, NSTextFieldDelegate {
    let image: CGImage
    let pointSize: CGSize
    private(set) var document = AnnotationDocument()
    private var draft: Annotation?
    private var start = CGPoint.zero
    private var editor: NSTextField?
    private var selected: Int?
    private var moved: Annotation?
    private var isMoving = false
    var tool: AnnotationTool? {
        didSet {
            commitText()
            deselect()
            window?.invalidateCursorRects(for: self)
        }
    }
    private(set) var color = AnnotationColor.palette[0]
    private(set) var lineWidth: CGFloat = 4
    private(set) var arrowStyle = AnnotationCanvas.savedArrowStyle {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(arrowStyle), forKey: "arrowStyle") }
    }
    private static var savedArrowStyle: ArrowStyle {
        UserDefaults.standard.data(forKey: "arrowStyle").flatMap { try? JSONDecoder().decode(ArrowStyle.self, from: $0) } ?? ArrowStyle()
    }
    private(set) var redactionArea = UserDefaults.standard.string(forKey: "redactionArea").flatMap(RedactionArea.init) ?? .brush {
        didSet { UserDefaults.standard.set(redactionArea.rawValue, forKey: "redactionArea") }
    }
    private(set) var redactionFill = UserDefaults.standard.string(forKey: "redactionFill").flatMap(Redaction.Fill.init) ?? .mosaic {
        didSet { UserDefaults.standard.set(redactionFill.rawValue, forKey: "redactionFill") }
    }
    private var rendered: CGImage?
    var onChange: (() -> Void)?

    init(image: CGImage, pointSize: CGSize) {
        self.image = image
        self.pointSize = pointSize
        super.init(frame: .zero)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { nil }

    override var acceptsFirstResponder: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard tool == nil, let superview else { return super.hitTest(point) }
        return bounds.contains(convert(point, from: superview)) && hasAnnotation(at: convert(point, from: superview)) ? self : nil
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { if let tool { addCursorRect(bounds, cursor: tool == .text ? .iBeam : .crosshair) } }

    func place(over rect: CGRect) {
        if rect != bounds { rendered = nil }
        frame = rect
        bounds = rect
        needsDisplay = true
    }

    func flattened(crop: CGRect) -> CGImage? {
        commitText()
        commitDraft()
        commitMove()
        return AnnotationRenderer.flatten(image, pointSize: pointSize, crop: crop, annotations: document.annotations)
    }

    var selectedAnnotation: Annotation? { selected.map { document.annotations[$0] } }
    var hasEdits: Bool { !document.isEmpty || editor?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false }
    func hasAnnotation(at point: CGPoint) -> Bool { document.index(at: point) != nil }

    func deselect() {
        commitMove()
        guard selected != nil else { return }
        selected = nil
        changed()
    }

    private func select(_ index: Int?) {
        commitMove()
        selected = index
        if let annotation = selectedAnnotation {
            color = annotation.color
            lineWidth = annotation.width
            if case .arrow(_, _, let style) = annotation.shape { arrowStyle = style }
            if case .redaction(let redaction) = annotation.shape { redactionFill = redaction.fill }
        }
        changed()
    }

    private func commitMove() {
        isMoving = false
        guard let selected, let moved else { return }
        self.moved = nil
        document.replace(at: selected, with: moved)
    }

    func setColor(_ newColor: AnnotationColor) {
        commitText()
        color = newColor
        updateSelected { $0.color = newColor }
    }

    func setLineWidth(_ newWidth: CGFloat) {
        commitText()
        lineWidth = newWidth
        updateSelected { $0.width = newWidth }
    }

    func setArrowStyle(_ newStyle: ArrowStyle) {
        arrowStyle = newStyle
        updateSelected { if case .arrow(let start, let end, _) = $0.shape { $0.shape = .arrow(from: start, to: end, style: newStyle) } }
    }

    func setRedactionArea(_ area: RedactionArea) {
        redactionArea = area
        changed()
    }

    func setRedactionFill(_ fill: Redaction.Fill) {
        redactionFill = fill
        updateSelected {
            guard case .redaction(var redaction) = $0.shape else { return }
            redaction.fill = fill
            $0.shape = .redaction(redaction)
            if fill != .solid, redaction.palette.isEmpty {
                $0 = resolvePalette(for: $0, excluding: document.annotations)
            }
        }
    }

    private func updateSelected(_ change: (inout Annotation) -> Void) {
        commitMove()
        if let selected, var annotation = selectedAnnotation {
            change(&annotation)
            document.replace(at: selected, with: annotation)
        }
        changed()
    }

    func handleSelectionKey(_ event: NSEvent) -> Bool {
        guard let selected else { return false }
        let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
        let offset: CGPoint
        switch Int(event.keyCode) {
        case kVK_Escape: deselect(); return true
        case kVK_Delete, kVK_ForwardDelete:
            commitMove()
            self.selected = nil
            document.remove(at: selected)
            changed()
            return true
        case kVK_LeftArrow: offset = CGPoint(x: -step, y: 0)
        case kVK_RightArrow: offset = CGPoint(x: step, y: 0)
        case kVK_UpArrow: offset = CGPoint(x: 0, y: step)
        case kVK_DownArrow: offset = CGPoint(x: 0, y: -step)
        default: return false
        }
        updateSelected { $0 = $0.moved(by: offset) }
        return true
    }

    func reset() {
        draft = nil
        moved = nil
        isMoving = false
        selected = nil
        editor?.removeFromSuperview()
        editor = nil
        document = AnnotationDocument()
        changed()
    }

    func undo() { commitText(); deselect(); document.undo(); changed() }
    func redo() { deselect(); document.redo(); changed() }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        var annotations = document.annotations
        if let selected, let moved {
            annotations[selected] = moved
            AnnotationRenderer.draw(resolved(annotations), in: context)
        } else if !annotations.isEmpty {
            if rendered == nil { rendered = renderCommitted(matching: context) }
            if let rendered { context.draw(rendered, in: bounds) } else { AnnotationRenderer.draw(resolved(annotations), in: context) }
        }
        if let draft { AnnotationRenderer.draw([resolvePalette(for: draft, excluding: document.annotations)], in: context) }
        guard let selected else { return }
        let outline = NSBezierPath(roundedRect: annotations[selected].bounds.insetBy(dx: -4, dy: -4), xRadius: 4, yRadius: 4)
        outline.lineWidth = 1.5
        NSColor.white.setStroke()
        outline.stroke()
        outline.setLineDash([4, 3], count: 2, phase: 0)
        NSColor.controlAccentColor.setStroke()
        outline.stroke()
    }

    private func resolved(_ annotations: [Annotation]) -> [Annotation] {
        PaletteSampler.resolve(annotations, in: image, pointSize: pointSize, crop: bounds)
    }

    private func resolvePalette(for annotation: Annotation, excluding existing: [Annotation]) -> Annotation {
        guard case .redaction(let redaction) = annotation.shape, redaction.fill != .solid, redaction.palette.isEmpty else { return annotation }
        return resolved(existing + [annotation]).last ?? annotation
    }

    /// Finished annotations are drawn once, so dragging a new one stays fast however many there are.
    private func renderCommitted(matching context: CGContext) -> CGImage? {
        let scale = context.convertToDeviceSpace(CGSize(width: 1, height: 1))
        let size = CGSize(width: (bounds.width * abs(scale.width)).rounded(.up), height: (bounds.height * abs(scale.height)).rounded(.up))
        guard size.width >= 1, size.height >= 1, let space = window?.colorSpace?.cgColorSpace ?? CGColorSpace(name: CGColorSpace.sRGB),
              let bitmap = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        bitmap.scaleBy(x: size.width / bounds.width, y: size.height / bounds.height)
        bitmap.translateBy(x: -bounds.minX, y: -bounds.minY)
        AnnotationRenderer.draw(resolved(document.annotations), in: bitmap)
        return bitmap.makeImage()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        rendered = nil
    }

    override func setFrameSize(_ newSize: NSSize) {
        if newSize != frame.size { rendered = nil }
        super.setFrameSize(newSize)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let wasEditing = editor != nil
        commitText()
        start = point
        guard let tool, !event.modifierFlags.contains(.command) else {
            select(document.index(at: point))
            isMoving = selected != nil
            return
        }
        deselect()
        switch tool {
        case .rectangle: draft = make(.rectangle(CGRect(origin: point, size: .zero)))
        case .ellipse: draft = make(.ellipse(CGRect(origin: point, size: .zero)))
        case .arrow: draft = make(.arrow(from: point, to: point, style: arrowStyle))
        case .pen: draft = make(.pen([point]))
        case .highlighter: draft = make(.highlighter([point]))
        case .redact:
            let area: Redaction.Area = redactionArea == .brush ? .stroke([point]) : .rectangle(CGRect(origin: point, size: .zero))
            draft = make(.redaction(Redaction(area: area, fill: redactionFill, palette: [], seed: .random(in: .min ... .max))))
            needsDisplay = true
        case .text: if !wasEditing { beginText(at: point) }
        case .badge:
            document.add(make(.badge(document.nextBadge, center: point)))
            changed()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        var point = convert(event.locationInWindow, from: nil)
        if isMoving, let original = selectedAnnotation {
            moved = original.moved(by: CGPoint(x: point.x - start.x, y: point.y - start.y))
            needsDisplay = true
            return
        }
        guard let shape = draft?.shape else { return }
        let constrained = event.modifierFlags.contains(.shift)
        switch shape {
        case .rectangle: draft?.shape = .rectangle(Geometry.rect(from: start, to: point, square: constrained))
        case .ellipse: draft?.shape = .ellipse(Geometry.rect(from: start, to: point, square: constrained))
        case .redaction(var redaction):
            draft = nil
            switch redaction.area {
            case .rectangle: redaction.area = .rectangle(Geometry.rect(from: start, to: point, square: constrained))
            case .stroke(let points): redaction.area = .stroke(constrained ? [start, CGPoint(x: point.x, y: start.y)] : points + [point])
            }
            draft = make(.redaction(redaction))
        case .arrow:
            if constrained {
                let length = hypot(point.x - start.x, point.y - start.y)
                let angle = (atan2(point.y - start.y, point.x - start.x) / (.pi / 4)).rounded() * (.pi / 4)
                point = CGPoint(x: start.x + cos(angle) * length, y: start.y + sin(angle) * length)
            }
            draft?.shape = .arrow(from: start, to: point, style: arrowStyle)
        case .pen(var points):
            draft = nil
            points.append(point)
            draft = make(.pen(points))
        case .highlighter(var points):
            draft = nil
            points = constrained ? [start, CGPoint(x: point.x, y: start.y)] : points + [point]
            draft = make(.highlighter(points))
        case .text, .badge: break
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        commitDraft()
        if isMoving {
            commitMove()
            changed()
        }
    }

    private func commitDraft() {
        guard let finished = draft else { return }
        draft = nil
        if finished.isMeaningful {
            document.add(resolvePalette(for: finished, excluding: document.annotations))
        }
        changed()
    }

    private func make(_ shape: Annotation.Shape) -> Annotation { Annotation(shape: shape, color: color, width: lineWidth) }

    private func changed() {
        rendered = nil
        needsDisplay = true
        onChange?()
    }

    private func beginText(at point: CGPoint) {
        let field = NSTextField()
        let font = NSFont.boldSystemFont(ofSize: Annotation.fontSize(for: lineWidth))
        let height = ceil(font.ascender - font.descender) + 6
        field.font = font
        field.textColor = NSColor(cgColor: color.cgColor())
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.placeholderString = "输入文字"
        field.delegate = self
        field.frame = CGRect(x: point.x, y: point.y - height / 2, width: max(120, bounds.maxX - point.x), height: height)
        addSubview(field)
        editor = field
        window?.makeKey()
        window?.makeFirstResponder(field)
    }

    func commitText() {
        guard let field = editor else { return }
        editor = nil
        let font = field.font ?? .boldSystemFont(ofSize: 20)
        let origin = CGPoint(x: field.frame.minX + 2, y: field.frame.maxY - ceil(font.ascender))
        document.add(Annotation(shape: .text(field.stringValue, origin: origin), color: color, width: lineWidth))
        window?.makeFirstResponder(superview)
        field.removeFromSuperview()
        changed()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.insertNewline(_:)) || selector == #selector(NSResponder.cancelOperation(_:)) {
            if selector == #selector(NSResponder.cancelOperation(_:)) { control.stringValue = "" }
            commitText()
            return true
        }
        return false
    }
}

@MainActor
final class ToolbarButton: NSButton {
    static let side: CGFloat = 28
    private let handler: () -> Void
    private var isHovered = false { didSet { refresh() } }
    var isActive = false { didSet { refresh() } }
    override var isEnabled: Bool { didSet { refresh() } }

    convenience init(symbol: String, title: String, tint: NSColor = .labelColor, pointSize: CGFloat = 13, handler: @escaping () -> Void) {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)?.withSymbolConfiguration(.init(pointSize: pointSize, weight: .medium))
        self.init(image: image, title: title, tint: tint, handler: handler)
    }

    init(image: NSImage?, title: String, tint: NSColor = .labelColor, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(frame: NSRect(x: 0, y: 0, width: Self.side, height: Self.side))
        self.image = image
        isBordered = false
        imagePosition = .imageOnly
        imageScaling = .scaleNone
        toolTip = title
        contentTintColor = tint
        setAccessibilityLabel(title)
        target = self
        action = #selector(performHandler)
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.cornerCurve = .continuous
        refusesFirstResponder = true
        widthAnchor.constraint(equalToConstant: Self.side).isActive = true
        heightAnchor.constraint(equalToConstant: Self.side).isActive = true
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    func setSymbol(_ symbol: String, title: String) {
        guard toolTip != title else { return }
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)?.withSymbolConfiguration(.init(pointSize: 13, weight: .medium))
        toolTip = title
        setAccessibilityLabel(title)
    }

    required init?(coder: NSCoder) { nil }
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }
    override func viewDidHide() { super.viewDidHide(); isHovered = false }
    @objc private func performHandler() { handler() }

    private func refresh() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = isActive ? NSColor.controlAccentColor.withAlphaComponent(0.22).cgColor
                : isHovered && isEnabled ? NSColor.labelColor.withAlphaComponent(0.08).cgColor : nil
        }
    }
}

/// A colour well: a dot with a hairline edge, ringed when chosen.
@MainActor
private func colorDot(_ color: AnnotationColor) -> NSImage {
    NSImage(size: NSSize(width: 14, height: 14), flipped: false) { rect in
        let dot = NSBezierPath(ovalIn: rect.insetBy(dx: 0.75, dy: 0.75))
        NSColor(cgColor: color.cgColor())?.setFill()
        dot.fill()
        NSColor.labelColor.withAlphaComponent(0.25).setStroke()
        dot.lineWidth = 0.75
        dot.stroke()
        return true
    }
}

@MainActor
final class AnnotationToolbar: NSView {
    struct Action {
        let symbol: String
        let title: String
        var tint: NSColor = .labelColor
        var isAvailable: (() -> Bool)?
        let handler: () -> Void
    }

    private let canvas: AnnotationCanvas
    private let stack = NSStackView()
    private let options = NSStackView()
    private var selectButton: ToolbarButton!
    private var toolButtons: [AnnotationTool: ToolbarButton] = [:]
    private var colorButtons: [ToolbarButton] = []
    private var widthButtons: [(CGFloat, ToolbarButton)] = []
    private var areaButtons: [RedactionArea: ToolbarButton] = [:]
    private var fillButtons: [Redaction.Fill: ToolbarButton] = [:]
    private var areaSeparator: NSView!
    private var colorSeparator: NSView!
    private var arrowButtons: [ArrowStyle.Body: ToolbarButton] = [:]
    private var startHeadButton: ToolbarButton!
    private var endHeadButton: ToolbarButton!
    private var arrowSeparator: NSView!
    private var widthSeparator: NSView!
    private var undoButton: ToolbarButton!
    private var redoButton: ToolbarButton!
    private var actionButtons: [(Action, ToolbarButton)] = []
    private var layoutState: [Bool] = []
    var onLayoutChange: (() -> Void)?
    var preferredSize: NSSize { stack.fittingSize }
    var expandedHeight: CGFloat {
        max(preferredSize.height, stack.edgeInsets.top + stack.edgeInsets.bottom + ToolbarButton.side * 2 + stack.spacing)
    }

    init(canvas: AnnotationCanvas, actions: [Action]) {
        self.canvas = canvas
        super.init(frame: .zero)
        let tools = NSStackView()
        for row in [tools, options] {
            row.spacing = 2
            row.detachesHiddenViews = true
        }
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.edgeInsets = NSEdgeInsets(top: 6, left: 8, bottom: 6, right: 8)
        stack.detachesHiddenViews = true

        selectButton = ToolbarButton(symbol: "cursorarrow", title: "选择和移动（V，或按住 ⌘ 拖动）") { [weak self] in self?.select(nil) }
        tools.addArrangedSubview(selectButton)
        for tool in AnnotationTool.allCases {
            let button = ToolbarButton(symbol: tool.symbol, title: "\(tool.title)（\(tool.rawValue + 1)）") { [weak self] in self?.toggle(tool) }
            toolButtons[tool] = button
            tools.addArrangedSubview(button)
        }
        tools.addArrangedSubview(separator())
        undoButton = ToolbarButton(symbol: "arrow.uturn.backward", title: "撤销（⌘Z）") { [weak self] in self?.canvas.undo() }
        redoButton = ToolbarButton(symbol: "arrow.uturn.forward", title: "重做（⇧⌘Z）") { [weak self] in self?.canvas.redo() }
        tools.addArrangedSubview(undoButton)
        tools.addArrangedSubview(redoButton)
        tools.addArrangedSubview(separator())
        for action in actions {
            let button = ToolbarButton(symbol: action.symbol, title: action.title, tint: action.tint, handler: action.handler)
            actionButtons.append((action, button))
            tools.addArrangedSubview(button)
        }
        buildOptions()
        stack.addArrangedSubview(tools)
        stack.addArrangedSubview(options)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo: leadingAnchor), stack.topAnchor.constraint(equalTo: topAnchor)])
        canvas.onChange = { [weak self] in self?.refresh() }
        refresh()
    }

    required init?(coder: NSCoder) { nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func buildOptions() {
        for area in RedactionArea.allCases {
            let button = ToolbarButton(symbol: area.symbol, title: "形状：\(area.title)") { [weak self] in self?.canvas.setRedactionArea(area) }
            areaButtons[area] = button
            options.addArrangedSubview(button)
        }
        areaSeparator = separator()
        options.addArrangedSubview(areaSeparator)
        for fill in Redaction.Fill.allCases {
            let button = ToolbarButton(symbol: fill.symbol, title: "填充：\(fill.title)") { [weak self] in self?.canvas.setRedactionFill(fill) }
            fillButtons[fill] = button
            options.addArrangedSubview(button)
        }
        for body in ArrowStyle.Body.allCases {
            let button = ToolbarButton(image: body.icon, title: body.title) { [weak self] in self?.updateArrow { $0.body = body } }
            arrowButtons[body] = button
            options.addArrangedSubview(button)
        }
        arrowSeparator = separator()
        options.addArrangedSubview(arrowSeparator)
        startHeadButton = ToolbarButton(symbol: "arrow.left", title: "起点箭头") { [weak self] in self?.updateArrow { $0.hasStartHead.toggle() } }
        endHeadButton = ToolbarButton(symbol: "arrow.right", title: "终点箭头") { [weak self] in self?.updateArrow { $0.hasEndHead.toggle() } }
        options.addArrangedSubview(startHeadButton)
        options.addArrangedSubview(endHeadButton)
        widthSeparator = separator()
        options.addArrangedSubview(widthSeparator)
        for (index, width) in [CGFloat(2), 4, 7].enumerated() {
            let button = ToolbarButton(symbol: "circle.fill", title: ["细", "中", "粗"][index]) { [weak self] in self?.canvas.setLineWidth(width) }
            button.image = button.image?.withSymbolConfiguration(.init(pointSize: 4 + CGFloat(index) * 3, weight: .regular))
            widthButtons.append((width, button))
            options.addArrangedSubview(button)
        }
        colorSeparator = separator()
        options.addArrangedSubview(colorSeparator)
        for (index, color) in AnnotationColor.palette.enumerated() {
            let title = ["红色", "黄色", "绿色", "蓝色", "黑色", "白色"][index]
            let button = ToolbarButton(image: colorDot(color), title: title) { [weak self] in self?.canvas.setColor(color) }
            colorButtons.append(button)
            options.addArrangedSubview(button)
        }
    }

    func toggle(_ tool: AnnotationTool) { select(canvas.tool == tool ? nil : tool) }

    func select(_ tool: AnnotationTool?) {
        canvas.tool = tool
        refresh()
    }

    private func updateArrow(_ change: (inout ArrowStyle) -> Void) {
        var style = canvas.arrowStyle
        change(&style)
        canvas.setArrowStyle(style)
    }

    private func refresh() {
        let selection = canvas.selectedAnnotation
        let kind = selection.map { AnnotationTool($0.shape) } ?? canvas.tool
        let isRedacting = kind == .redact
        var isStroke = canvas.redactionArea == .brush
        if case .redaction(let redaction) = selection?.shape, case .rectangle = redaction.area { isStroke = false } else if selection != nil { isStroke = true }
        selectButton.isActive = canvas.tool == nil
        for (tool, button) in toolButtons { button.isActive = canvas.tool == tool }
        for (index, button) in colorButtons.enumerated() {
            button.isActive = canvas.color == AnnotationColor.palette[index]
            button.isHidden = isRedacting && canvas.redactionFill != .solid
        }
        for (width, button) in widthButtons {
            button.isActive = canvas.lineWidth == width
            button.isHidden = isRedacting && !isStroke
        }
        for (area, button) in areaButtons {
            button.isActive = canvas.redactionArea == area
            button.isHidden = !isRedacting || selection != nil
        }
        areaSeparator.isHidden = !isRedacting || selection != nil
        for (fill, button) in fillButtons {
            button.isActive = canvas.redactionFill == fill
            button.isHidden = !isRedacting
        }
        for (body, button) in arrowButtons {
            button.isActive = canvas.arrowStyle.body == body
            button.isHidden = kind != .arrow
        }
        startHeadButton.isActive = canvas.arrowStyle.hasStartHead
        endHeadButton.isActive = canvas.arrowStyle.hasEndHead
        for view in [startHeadButton, endHeadButton, arrowSeparator] as [NSView] { view.isHidden = kind != .arrow }
        widthSeparator.isHidden = !(kind == .arrow || (isRedacting && isStroke))
        colorSeparator.isHidden = isRedacting && canvas.redactionFill != .solid
        options.isHidden = kind == nil
        undoButton.isEnabled = canvas.document.canUndo
        redoButton.isEnabled = canvas.document.canRedo
        for (action, button) in actionButtons { button.isEnabled = action.isAvailable?() ?? true }

        let state = [options.isHidden] + options.arrangedSubviews.map(\.isHidden)
        guard state != layoutState else { return }
        layoutState = state
        onLayoutChange?()
    }

    private func separator() -> NSView {
        let line = NSBox()
        line.boxType = .custom
        line.borderWidth = 0
        line.fillColor = .separatorColor
        line.widthAnchor.constraint(equalToConstant: 1).isActive = true
        line.heightAnchor.constraint(equalToConstant: 18).isActive = true
        let container = NSStackView(views: [line])
        container.edgeInsets = NSEdgeInsets(top: 0, left: 5, bottom: 0, right: 5)
        return container
    }
}
