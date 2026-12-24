import CoreGraphics

/// Paints redactions using only the stored palette and seed, never the pixels underneath.
enum RedactionRenderer {
    static func draw(_ redaction: Redaction, width: CGFloat, solid: AnnotationColor, in context: CGContext) {
        var random = SeededGenerator(seed: redaction.seed)
        let palette = redaction.palette.isEmpty ? [solid] : redaction.palette
        let base = redaction.fill == .solid ? solid : palette[0]
        switch redaction.area {
        case .rectangle(let rect):
            let aligned = context.convertToUserSpace(context.convertToDeviceSpace(rect).integral)
            context.setShouldAntialias(false)
            context.setFillColor(base.cgColor())
            context.fill(aligned)
            guard redaction.fill != .solid else { return }
            if redaction.fill == .mosaic {
                context.clip(to: aligned)
                drawTiles(over: aligned, palette: palette, random: &random, in: context)
            } else {
                context.setShouldAntialias(true)
                drawWash(over: aligned, palette: palette, random: &random, in: context)
            }
        case .stroke(let points):
            guard let first = points.first else { return }
            let path = points.count > 1 ? resampled(smoothed(points), spacing: 2) : [first, CGPoint(x: first.x + 0.5, y: first.y)]
            strokeOpaque(path, width: width, color: base, in: context)
            // Smoothing cuts sharp corners, so the line exactly as drawn is covered as well.
            if points.count > 2 { strokeOpaque(points, width: width, color: base, in: context) }
            switch redaction.fill {
            case .solid: return
            case .mosaic:
                context.addLines(between: path)
                context.setLineWidth(width)
                context.replacePathWithStrokedPath()
                let bounds = context.boundingBoxOfPath
                context.clip()
                drawTiles(over: bounds, palette: palette, random: &random, in: context)
            case .ink: drawInk(path, width: width, palette: palette, random: &random, in: context)
            }
        }
    }

    private static func strokeOpaque(_ path: [CGPoint], width: CGFloat, color: AnnotationColor, in context: CGContext) {
        context.setStrokeColor(color.cgColor())
        for (antialiased, extra) in [(true, CGFloat(1)), (false, 0)] {
            context.setShouldAntialias(antialiased)
            context.setLineWidth(width + extra)
            context.addLines(between: path)
            context.strokePath()
        }
        context.setShouldAntialias(true)
    }

    private static func drawTiles(over rect: CGRect, palette: [AnnotationColor], random: inout SeededGenerator, in context: CGContext) {
        context.setShouldAntialias(false)
        let side: CGFloat = 10
        for row in 0..<Int((rect.height / side).rounded(.up)) {
            for column in 0..<Int((rect.width / side).rounded(.up)) {
                let first = palette[Int.random(in: 0..<palette.count, using: &random)]
                let second = palette[0]
                context.setFillColor(first.mixed(with: second, by: CGFloat.random(in: 0.25...0.85, using: &random)).shaded(by: CGFloat.random(in: -0.05...0.05, using: &random)).cgColor())
                context.fill(CGRect(x: rect.minX + CGFloat(column) * side, y: rect.minY + CGFloat(row) * side, width: side, height: side))
            }
        }
    }

    /// Overlapping horizontal passes of the same brush, like a wash laid down by hand.
    private static func drawWash(over rect: CGRect, palette: [AnnotationColor], random: inout SeededGenerator, in context: CGContext) {
        let brush = rect.height <= 34 ? rect.height : min(max(rect.height * 0.5, 26), 46)
        let passes = rect.height <= 34 ? 1 : max(2, Int(((rect.height - brush) / (brush * 0.6)).rounded(.up)) + 1)
        for pass in 0..<passes {
            let progress = passes == 1 ? 0 : CGFloat(pass) / CGFloat(passes - 1)
            let center = rect.maxY - brush / 2 - (rect.height - brush) * progress
            let sway = passes == 1 || pass == 0 || pass == passes - 1 ? brush * 0.02 : brush * 0.07
            let phase = CGFloat.random(in: 0...(2 * .pi), using: &random)
            let inset = min(brush * 0.3, rect.width / 4)
            var path = stride(from: rect.minX + inset, through: rect.maxX - inset, by: 2).map { x in
                CGPoint(x: x, y: center + sin((x - rect.minX) / max(rect.width, 160) * .pi * 2 + phase) * sway)
            }
            if !pass.isMultiple(of: 2) { path.reverse() }
            guard path.count > 1 else { continue }
            drawInk(path, width: brush, palette: palette, squareEnds: inset, random: &random, in: context)
        }
    }

    /// Two passes of one loaded brush: broad ribbons of paint, then a few fine dry streaks on top.
    private static func drawInk(_ path: [CGPoint], width: CGFloat, palette: [AnnotationColor], squareEnds: CGFloat? = nil, random: inout SeededGenerator, in context: CGContext) {
        let normals = path.indices.map { index -> CGPoint in
            let before = path[max(index - 5, 0)]
            let after = path[min(index + 5, path.count - 1)]
            let length = max(hypot(after.x - before.x, after.y - before.y), 0.001)
            return CGPoint(x: -(after.y - before.y) / length, y: (after.x - before.x) / length)
        }
        let pigment = Noise(count: 6, random: &random)
        let tone = Noise(count: 11, random: &random)
        let drift = Noise(count: 9, random: &random)
        context.setLineCap(.round)
        context.setLineJoin(.round)

        func bristle(across: CGFloat, thickness: CGFloat, grain: CGFloat, run: ClosedRange<Int>, coverage: CGFloat) {
            let offset = (across * 2 - 1) * (width - thickness) / 2
            let radius = width / 2
            let cap = squareEnds ?? max(radius * radius - offset * offset, 0).squareRoot()
            let start = cap + (pow(CGFloat.random(in: 0...1, using: &random), 2) - 0.35) * width * 0.16
            let end = cap + (pow(CGFloat.random(in: 0...1, using: &random), 2) - 0.25) * width * 0.36
            var line = zip(path, normals).map { CGPoint(x: $0.x + $1.x * offset, y: $0.y + $1.y * offset) }
            let (first, last) = (normals[0], normals[normals.count - 1])
            line.insert(CGPoint(x: line[0].x - first.y * start, y: line[0].y + first.x * start), at: 0)
            line.append(CGPoint(x: line[line.count - 1].x + last.y * end, y: line[line.count - 1].y - last.x * end))
            context.setLineWidth(thickness)
            let phase = CGFloat.random(in: 0...1, using: &random)
            var cursor = 0
            while cursor < line.count - 1 {
                let next = min(cursor + Int.random(in: run, using: &random), line.count - 1)
                defer { cursor = next }
                guard CGFloat.random(in: 0...1, using: &random) < coverage else { continue }
                let along = CGFloat(cursor) * 2 / 420 + phase * 0.1
                let shade = across + (drift.value(at: along - along.rounded(.down)) - 0.5) * 0.18
                let position = min(max(pigment.value(at: shade), 0) * CGFloat(palette.count - 1), CGFloat(palette.count) - 1.001)
                let lower = palette[max(Int(position), 0)]
                let upper = palette[min(Int(position) + 1, palette.count - 1)]
                let edge = pow(abs(across * 2 - 1), 6) * 0.08
                context.setStrokeColor(lower.mixed(with: upper, by: position - position.rounded(.down)).shaded(by: (tone.value(at: shade) - 0.5) * 0.2 - edge + grain).cgColor())
                context.addLines(between: Array(line[cursor...next]))
                context.strokePath()
            }
        }

        let ribbons = max(7, Int(width / 3.2))
        for index in (0..<ribbons).shuffled(using: &random) {
            let across = (CGFloat(index) + 0.5) / CGFloat(ribbons)
            let thickness = width / CGFloat(ribbons) * CGFloat.random(in: 1.5...2.3, using: &random)
            bristle(across: across, thickness: thickness, grain: CGFloat.random(in: -0.03...0.03, using: &random), run: 90...220, coverage: 1)
        }
        for _ in 0..<Int(width * 0.8) {
            let isDry = Int.random(in: 0..<3, using: &random) == 0
            let across = CGFloat.random(in: 0.02...0.98, using: &random)
            let thickness = CGFloat.random(in: 0.5...1.7, using: &random)
            let grain = isDry ? CGFloat.random(in: 0.05...0.13, using: &random) : CGFloat.random(in: -0.07...0.03, using: &random)
            bristle(across: across, thickness: thickness, grain: grain, run: 20...110, coverage: 0.6)
        }
    }

    private struct Noise {
        private let values: [CGFloat]
        init(count: Int, random: inout SeededGenerator) { values = (0..<count).map { _ in CGFloat.random(in: 0...1, using: &random) } }

        func value(at position: CGFloat) -> CGFloat {
            let scaled = min(max(position, 0), 1) * CGFloat(values.count - 1)
            let index = min(Int(scaled), values.count - 2)
            let fraction = scaled - CGFloat(index)
            let eased = fraction * fraction * (3 - 2 * fraction)
            return values[index] * (1 - eased) + values[index + 1] * eased
        }
    }

    private static func smoothed(_ points: [CGPoint]) -> [CGPoint] {
        var path = points
        for _ in 0..<3 where path.count > 2 {
            var next = [path[0]]
            for (start, end) in zip(path, path.dropFirst()) {
                next.append(CGPoint(x: start.x * 0.75 + end.x * 0.25, y: start.y * 0.75 + end.y * 0.25))
                next.append(CGPoint(x: start.x * 0.25 + end.x * 0.75, y: start.y * 0.25 + end.y * 0.75))
            }
            next.append(path[path.count - 1])
            path = next
        }
        return path
    }

    private static func resampled(_ points: [CGPoint], spacing: CGFloat) -> [CGPoint] {
        var result = [points[0]]
        for point in points.dropFirst() {
            var last = result[result.count - 1]
            var distance = hypot(point.x - last.x, point.y - last.y)
            while distance >= spacing {
                last = CGPoint(x: last.x + (point.x - last.x) / distance * spacing, y: last.y + (point.y - last.y) / distance * spacing)
                result.append(last)
                distance = hypot(point.x - last.x, point.y - last.y)
            }
        }
        if result.count == 1 { result.append(CGPoint(x: result[0].x + 0.5, y: result[0].y)) }
        return result
    }
}

extension AnnotationColor {
    func mixed(with other: AnnotationColor, by amount: CGFloat) -> AnnotationColor {
        AnnotationColor(red + (other.red - red) * amount, green + (other.green - green) * amount, blue + (other.blue - blue) * amount)
    }

    func shaded(by amount: CGFloat) -> AnnotationColor {
        func shift(_ value: CGFloat) -> CGFloat { min(max(value + amount, 0), 1) }
        return AnnotationColor(shift(red), shift(green), shift(blue))
    }
}

public enum PaletteSampler {
    public static let fallback = [AnnotationColor(0.62, 0.66, 0.74), AnnotationColor(0.42, 0.47, 0.58), AnnotationColor(0.82, 0.85, 0.90)]

    /// Gives every redaction colours from around its starting point, never from an area that any redaction covers.
    public static func resolve(_ annotations: [Annotation], in image: CGImage, pointSize: CGSize, crop: CGRect) -> [Annotation] {
        let covered = annotations.filter { if case .redaction = $0.shape { true } else { false } }
        guard !covered.isEmpty else { return annotations }
        return annotations.map { annotation in
            guard case .redaction(var redaction) = annotation.shape, redaction.fill != .solid else { return annotation }
            let start: CGPoint
            switch redaction.area {
            case .stroke(let points): start = points.first ?? .zero
            case .rectangle(let rect): start = CGPoint(x: rect.minX, y: rect.maxY)
            }
            redaction.palette = palette(in: image, pointSize: pointSize, around: start, crop: crop, covered: covered)
            var copy = annotation
            copy.shape = .redaction(redaction)
            return copy
        }
    }

    /// The few most common visible colours around a point. Only these colours are kept, not where they were.
    static func palette(in image: CGImage, pointSize: CGSize, around point: CGPoint, crop: CGRect, covered: [Annotation]) -> [AnnotationColor] {
        for radius in [CGFloat(44), 88, 176] {
            let area = CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)
            let near = covered.filter { $0.bounds.insetBy(dx: -40, dy: -40).intersects(area) }
            if let colors = palette(in: image, pointSize: pointSize, area: area.intersection(crop), covered: near) { return colors }
        }
        return fallback
    }

    private static func palette(in image: CGImage, pointSize: CGSize, area: CGRect, covered: [Annotation]) -> [AnnotationColor]? {
        guard pointSize.width > 0, pointSize.height > 0, !area.isNull else { return nil }
        let scale = CGSize(width: CGFloat(image.width) / pointSize.width, height: CGFloat(image.height) / pointSize.height)
        let pixels = Geometry.pixelCrop(area, imageHeight: image.height, scale: scale).intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let side = 32
        var data = [UInt8](repeating: 0, count: side * side * 4)
        guard !pixels.isEmpty, let crop = image.cropping(to: pixels),
              let context = CGContext(data: &data, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.interpolationQuality = .none
        context.draw(crop, in: CGRect(x: 0, y: 0, width: side, height: side))
        let cell = CGSize(width: pixels.width / CGFloat(side) / scale.width, height: pixels.height / CGFloat(side) / scale.height)
        let left = pixels.minX / scale.width
        let top = pointSize.height - pixels.minY / scale.height
        let margin = max(cell.width, cell.height) + 2

        var buckets: [Int: (count: Int, red: Int, green: Int, blue: Int)] = [:]
        for index in stride(from: 0, to: data.count, by: 4) {
            let sample = index / 4
            let position = CGPoint(x: left + (CGFloat(sample % side) + 0.5) * cell.width, y: top - (CGFloat(sample / side) + 0.5) * cell.height)
            guard !covered.contains(where: { $0.mayCover(position, margin: margin) }) else { continue }
            let (red, green, blue) = (Int(data[index]), Int(data[index + 1]), Int(data[index + 2]))
            var bucket = buckets[(red >> 5) << 6 | (green >> 5) << 3 | blue >> 5] ?? (0, 0, 0, 0)
            bucket = (bucket.count + 1, bucket.red + red, bucket.green + green, bucket.blue + blue)
            buckets[(red >> 5) << 6 | (green >> 5) << 3 | blue >> 5] = bucket
        }
        var chosen: [AnnotationColor] = []
        for (_, bucket) in buckets.sorted(by: { ($0.value.count, $0.key) > ($1.value.count, $1.key) }) where bucket.count >= 12 && chosen.count < 3 {
            let total = CGFloat(bucket.count) * 255
            let color = AnnotationColor(CGFloat(bucket.red) / total, CGFloat(bucket.green) / total, CGFloat(bucket.blue) / total)
            if chosen.allSatisfy({ abs($0.red - color.red) + abs($0.green - color.green) + abs($0.blue - color.blue) > 0.22 }) { chosen.append(color) }
        }
        return chosen.isEmpty ? nil : enriched(chosen)
    }

    /// Neutral surroundings would give a dull grey, so they lean slightly towards blue ink.
    private static func enriched(_ colors: [AnnotationColor]) -> [AnnotationColor] {
        guard let main = colors.first else { return fallback }
        let luminance = 0.299 * main.red + 0.587 * main.green + 0.114 * main.blue
        func saturation(_ color: AnnotationColor) -> CGFloat { max(color.red, color.green, color.blue) - min(color.red, color.green, color.blue) }
        let ink = luminance > 0.5 ? AnnotationColor(0.30, 0.40, 0.60) : AnnotationColor(0.62, 0.72, 0.92)
        var accent = colors.dropFirst().first { saturation($0) > 0.12 } ?? colors.dropFirst().first ?? ink
        if saturation(accent) < 0.12, saturation(main) < 0.12 { accent = accent.mixed(with: ink, by: 0.6) }
        var result = [main.mixed(with: accent, by: 0.24), main.mixed(with: accent, by: 0.42), main.mixed(with: accent, by: 0.66)]
        if colors.count > 2 { result.append(colors[2].mixed(with: result[1], by: 0.5)) }
        return result
    }
}
