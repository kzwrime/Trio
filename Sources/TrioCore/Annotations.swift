import CoreGraphics
import CoreText
import Foundation

public struct AnnotationColor: Equatable {
    public let red, green, blue: CGFloat

    public init(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    public func cgColor(alpha: CGFloat = 1) -> CGColor { CGColor(srgbRed: red, green: green, blue: blue, alpha: alpha) }

    public static let palette = [
        AnnotationColor(1, 0.23, 0.19), AnnotationColor(1, 0.8, 0), AnnotationColor(0.2, 0.78, 0.35),
        AnnotationColor(0, 0.48, 1), AnnotationColor(0, 0, 0), AnnotationColor(1, 1, 1),
    ]
}

public struct ArrowStyle: Equatable, Codable {
    public enum Body: String, CaseIterable, Codable { case filled, open, dashed, tapered }

    public var body: Body
    public var hasStartHead: Bool
    public var hasEndHead: Bool

    public init(body: Body = .filled, hasStartHead: Bool = false, hasEndHead: Bool = true) {
        self.body = body
        self.hasStartHead = hasStartHead
        self.hasEndHead = hasEndHead
    }
}

public struct Redaction: Equatable {
    public enum Area: Equatable {
        case stroke([CGPoint])
        case rectangle(CGRect)
    }

    public enum Fill: String, CaseIterable, Codable { case ink, mosaic, solid }

    public var area: Area
    public var fill: Fill
    public var palette: [AnnotationColor]
    public var seed: UInt64

    public init(area: Area, fill: Fill, palette: [AnnotationColor], seed: UInt64) {
        self.area = area
        self.fill = fill
        self.palette = palette
        self.seed = seed
    }
}

public struct Annotation: Equatable {
    public enum Shape: Equatable {
        case rectangle(CGRect)
        case ellipse(CGRect)
        case arrow(from: CGPoint, to: CGPoint, style: ArrowStyle)
        case pen([CGPoint])
        case highlighter([CGPoint])
        case redaction(Redaction)
        case text(String, origin: CGPoint)
        case badge(Int, center: CGPoint)
    }

    public var shape: Shape
    public var color: AnnotationColor
    public var width: CGFloat

    public init(shape: Shape, color: AnnotationColor, width: CGFloat) {
        self.shape = shape
        self.color = color
        self.width = width
    }

    public static func fontSize(for width: CGFloat) -> CGFloat { 10 + width * 3 }
    public static func redactionWidth(for width: CGFloat) -> CGFloat { 18 + width * 6 }

    public var isMeaningful: Bool {
        switch shape {
        case .rectangle(let rect), .ellipse(let rect): rect.width >= 3 || rect.height >= 3
        case .arrow(let start, let end, _): hypot(end.x - start.x, end.y - start.y) >= 4
        case .pen(let points), .highlighter(let points): points.count > 1
        case .text(let text, _): !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .redaction(let redaction):
            switch redaction.area {
            case .stroke(let points): !points.isEmpty
            case .rectangle(let rect): rect.width >= 3 && rect.height >= 3
            }
        case .badge: true
        }
    }

    private var badgeRadius: CGFloat { 8 + width * 1.5 }

    public var bounds: CGRect {
        switch shape {
        case .rectangle(let rect), .ellipse(let rect): return rect.insetBy(dx: -width / 2, dy: -width / 2)
        case .arrow(let start, let end, _):
            let reach = max(width, AnnotationRenderer.arrowHead(for: width) * 0.5)
            return Self.enclosing([start, end]).insetBy(dx: -reach, dy: -reach)
        case .pen(let points): return Self.enclosing(points).insetBy(dx: -width / 2, dy: -width / 2)
        case .highlighter(let points): return Self.enclosing(points).insetBy(dx: -width * 2.5, dy: -width * 2.5)
        case .redaction(let redaction):
            switch redaction.area {
            case .rectangle(let rect): return rect
            case .stroke(let points):
                let reach = Self.redactionWidth(for: width) / 2
                return Self.enclosing(points).insetBy(dx: -reach, dy: -reach)
            }
        case .text(let text, let origin):
            let line = AnnotationRenderer.textLine(text, color: color, width: width)
            return CTLineGetBoundsWithOptions(line, []).offsetBy(dx: origin.x, dy: origin.y)
        case .badge(_, let center):
            return CGRect(x: center.x - badgeRadius, y: center.y - badgeRadius, width: badgeRadius * 2, height: badgeRadius * 2)
        }
    }

    public func contains(_ point: CGPoint, tolerance: CGFloat = 5) -> Bool {
        let reach = tolerance + width / 2
        switch shape {
        case .rectangle(let rect):
            return rect.insetBy(dx: -reach, dy: -reach).contains(point) && !(rect.width > reach * 2 && rect.height > reach * 2 && rect.insetBy(dx: reach, dy: reach).contains(point))
        case .ellipse(let rect):
            func isInside(_ inset: CGFloat) -> Bool {
                let horizontal = rect.width / 2 - inset
                let vertical = rect.height / 2 - inset
                guard horizontal > 0, vertical > 0 else { return false }
                return pow((point.x - rect.midX) / horizontal, 2) + pow((point.y - rect.midY) / vertical, 2) <= 1
            }
            return isInside(-reach) && !isInside(reach)
        case .arrow(let start, let end, _): return Self.distance(from: point, to: [start, end]) <= reach + 2
        case .pen(let points): return Self.distance(from: point, to: points) <= reach
        case .highlighter(let points): return Self.distance(from: point, to: points) <= width * 2.5 + tolerance
        case .redaction(let redaction):
            if case .stroke(let points) = redaction.area { return Self.distance(from: point, to: points) <= Self.redactionWidth(for: width) / 2 }
            return bounds.contains(point)
        case .badge: return bounds.contains(point)
        case .text: return bounds.insetBy(dx: -tolerance, dy: -tolerance).contains(point)
        }
    }

    /// Whether a redaction could paint over this point, including the ragged ends of ink.
    func mayCover(_ point: CGPoint, margin: CGFloat) -> Bool {
        guard case .redaction(let redaction) = shape else { return false }
        switch redaction.area {
        case .rectangle(let rect): return rect.insetBy(dx: -margin - 20, dy: -margin - 4).contains(point)
        case .stroke(let points):
            let brush = Self.redactionWidth(for: width)
            return bounds.insetBy(dx: -margin - brush, dy: -margin - brush).contains(point) && Self.distance(from: point, to: points) <= brush * 0.95 + margin
        }
    }

    public func moved(by offset: CGPoint) -> Annotation {
        func move(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x + offset.x, y: point.y + offset.y) }
        var copy = self
        copy.shape = switch shape {
        case .rectangle(let rect): .rectangle(rect.offsetBy(dx: offset.x, dy: offset.y))
        case .ellipse(let rect): .ellipse(rect.offsetBy(dx: offset.x, dy: offset.y))
        case .arrow(let start, let end, let style): .arrow(from: move(start), to: move(end), style: style)
        case .pen(let points): .pen(points.map(move))
        case .highlighter(let points): .highlighter(points.map(move))
        case .redaction(var redaction): {
            switch redaction.area {
            case .stroke(let points): redaction.area = .stroke(points.map(move))
            case .rectangle(let rect): redaction.area = .rectangle(rect.offsetBy(dx: offset.x, dy: offset.y))
            }
            return .redaction(redaction)
        }()
        case .text(let text, let origin): .text(text, origin: move(origin))
        case .badge(let number, let center): .badge(number, center: move(center))
        }
        return copy
    }

    private static func enclosing(_ points: [CGPoint]) -> CGRect {
        guard let first = points.first else { return .null }
        return points.reduce(CGRect(origin: first, size: .zero)) { $0.union(CGRect(origin: $1, size: .zero)) }
    }

    private static func distance(from point: CGPoint, to path: [CGPoint]) -> CGFloat {
        guard let first = path.first else { return .infinity }
        var nearest = hypot(point.x - first.x, point.y - first.y)
        for (start, end) in zip(path, path.dropFirst()) {
            let delta = CGPoint(x: end.x - start.x, y: end.y - start.y)
            let squared = delta.x * delta.x + delta.y * delta.y
            let progress = squared == 0 ? 0 : min(max(((point.x - start.x) * delta.x + (point.y - start.y) * delta.y) / squared, 0), 1)
            nearest = min(nearest, hypot(point.x - start.x - delta.x * progress, point.y - start.y - delta.y * progress))
        }
        return nearest
    }
}

public struct AnnotationDocument {
    public private(set) var annotations: [Annotation] = []
    private var undoStack: [[Annotation]] = []
    private var redoStack: [[Annotation]] = []

    public init() {}

    public var isEmpty: Bool { annotations.isEmpty }
    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }
    public var nextBadge: Int { (annotations.compactMap { if case .badge(let number, _) = $0.shape { number } else { nil } }.max() ?? 0) + 1 }

    public func index(at point: CGPoint) -> Int? { annotations.lastIndex { $0.contains(point) } }

    public mutating func add(_ annotation: Annotation) {
        guard annotation.isMeaningful else { return }
        record { $0.append(annotation) }
    }

    public mutating func replace(at index: Int, with annotation: Annotation) {
        guard annotations.indices.contains(index), annotations[index] != annotation else { return }
        record { $0[index] = annotation }
    }

    public mutating func remove(at index: Int) {
        guard annotations.indices.contains(index) else { return }
        record { $0.remove(at: index) }
    }

    public mutating func undo() {
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(annotations)
        annotations = previous
    }

    public mutating func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(annotations)
        annotations = next
    }

    private mutating func record(_ change: (inout [Annotation]) -> Void) {
        undoStack.append(annotations)
        redoStack.removeAll()
        change(&annotations)
    }
}

struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58476D1CE4E5B9
        value = (value ^ (value >> 27)) &* 0x94D049BB133111EB
        return value ^ (value >> 31)
    }
}

public enum AnnotationRenderer {
    public static func draw(_ annotations: [Annotation], in context: CGContext) {
        for annotation in annotations { draw(annotation, in: context) }
    }

    public static func flatten(_ image: CGImage, pointSize: CGSize, crop: CGRect, annotations: [Annotation]) -> CGImage? {
        guard pointSize.width > 0, pointSize.height > 0 else { return nil }
        let scale = CGSize(width: CGFloat(image.width) / pointSize.width, height: CGFloat(image.height) / pointSize.height)
        let pixels = Geometry.pixelCrop(crop, imageHeight: image.height, scale: scale)
            .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard pixels.width >= 1, pixels.height >= 1, let cropped = image.cropping(to: pixels) else { return nil }
        guard let context = makeContext(width: cropped.width, height: cropped.height, colorSpace: image.colorSpace) else { return nil }
        context.draw(cropped, in: CGRect(x: 0, y: 0, width: cropped.width, height: cropped.height))
        context.scaleBy(x: scale.width, y: scale.height)
        context.translateBy(x: -pixels.minX / scale.width, y: -(CGFloat(image.height) - pixels.maxY) / scale.height)
        draw(PaletteSampler.resolve(annotations, in: image, pointSize: pointSize, crop: crop), in: context)
        return context.makeImage()
    }

    public static func textLine(_ text: String, color: AnnotationColor, width: CGFloat) -> CTLine {
        let font = CTFontCreateUIFontForLanguage(.emphasizedSystem, Annotation.fontSize(for: width), nil)!
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color.cgColor(),
        ]
        return CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
    }

    private static func makeContext(width: Int, height: Int, colorSpace: CGColorSpace?) -> CGContext? {
        let info = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        let space = colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        return CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: info)
            ?? CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info)
    }

    private static func draw(_ annotation: Annotation, in context: CGContext) {
        context.saveGState()
        defer { context.restoreGState() }
        context.setStrokeColor(annotation.color.cgColor())
        context.setFillColor(annotation.color.cgColor())
        context.setLineWidth(annotation.width)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        switch annotation.shape {
        case .rectangle(let rect):
            context.stroke(rect)
        case .ellipse(let rect):
            context.strokeEllipse(in: rect)
        case .arrow(let start, let end, let style):
            drawArrow(from: start, to: end, width: annotation.width, style: style, in: context)
        case .pen(let points):
            addSmoothPath(points, to: context)
            context.strokePath()
        case .highlighter(let points):
            context.setStrokeColor(annotation.color.cgColor(alpha: 0.4))
            context.setLineWidth(annotation.width * 5)
            addSmoothPath(points, to: context)
            context.strokePath()
        case .redaction(let redaction):
            RedactionRenderer.draw(redaction, width: Annotation.redactionWidth(for: annotation.width), solid: annotation.color, in: context)
        case .text(let text, let origin):
            context.textMatrix = .identity
            context.textPosition = origin
            CTLineDraw(textLine(text, color: annotation.color, width: annotation.width), context)
        case .badge(let number, let center):
            let radius = 8 + annotation.width * 1.5
            context.fillEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
            let luminance = 0.299 * annotation.color.red + 0.587 * annotation.color.green + 0.114 * annotation.color.blue
            let foreground = luminance > 0.65 ? AnnotationColor(0, 0, 0) : AnnotationColor(1, 1, 1)
            let line = textLine(String(number), color: foreground, width: (radius * 1.15 - 10) / 3)
            context.textMatrix = .identity
            context.textPosition = .zero
            let bounds = CTLineGetImageBounds(line, context)
            context.textPosition = CGPoint(x: center.x - bounds.midX, y: center.y - bounds.midY)
            CTLineDraw(line, context)
        }
    }

    static func arrowHead(for width: CGFloat) -> CGFloat { 8 + width * 3.2 }

    private static func drawArrow(from start: CGPoint, to end: CGPoint, width: CGFloat, style: ArrowStyle, in context: CGContext) {
        let length = hypot(end.x - start.x, end.y - start.y)
        guard length > 0 else { return }
        let head = min(length * (style.hasStartHead && style.hasEndHead ? 0.5 : 1), arrowHead(for: width))
        let direction = CGPoint(x: (end.x - start.x) / length, y: (end.y - start.y) / length)
        func along(_ point: CGPoint, _ distance: CGFloat, side: CGFloat = 0) -> CGPoint {
            CGPoint(x: point.x + direction.x * distance - direction.y * side, y: point.y + direction.y * distance + direction.x * side)
        }
        let inset = style.body == .open ? 0 : head * 0.8
        let shaftStart = style.hasStartHead ? along(start, inset) : start
        let shaftEnd = style.hasEndHead ? along(end, -inset) : end
        if style.body == .tapered {
            let thick = width * 0.75
            let thin = width * 0.15
            let startSide = style.hasStartHead ? thick : thin
            let endSide = style.hasEndHead || !style.hasStartHead ? thick : thin
            context.addLines(between: [along(shaftStart, 0, side: startSide), along(shaftEnd, 0, side: endSide), along(shaftEnd, 0, side: -endSide), along(shaftStart, 0, side: -startSide)])
            context.closePath()
            context.fillPath()
        } else {
            if style.body == .dashed { context.setLineDash(phase: 0, lengths: [width * 1.6, width * 2.6]) }
            context.addLines(between: [shaftStart, shaftEnd])
            context.strokePath()
            context.setLineDash(phase: 0, lengths: [])
        }
        let half = head * (style.body == .open ? 0.5 : 0.45)
        for (tip, sign) in [(start, CGFloat(1)), (end, CGFloat(-1))] where sign > 0 ? style.hasStartHead : style.hasEndHead {
            context.addLines(between: [along(tip, sign * head, side: half), tip, along(tip, sign * head, side: -half)])
            if style.body == .open {
                context.strokePath()
            } else {
                context.closePath()
                context.fillPath()
            }
        }
    }

    private static func addSmoothPath(_ points: [CGPoint], to context: CGContext) {
        guard let first = points.first else { return }
        context.move(to: first)
        guard points.count > 2 else {
            points.dropFirst().forEach { context.addLine(to: $0) }
            return
        }
        for index in 1..<(points.count - 1) {
            let middle = CGPoint(x: (points[index].x + points[index + 1].x) / 2, y: (points[index].y + points[index + 1].y) / 2)
            context.addQuadCurve(to: middle, control: points[index])
        }
        context.addLine(to: points[points.count - 1])
    }
}
