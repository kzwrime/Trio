import CoreGraphics

/// Paints redactions using only the stored palette and seed, never the pixels underneath.
enum RedactionRenderer {
    static func draw(_ redaction: Redaction, width: CGFloat, solid: AnnotationColor, in context: CGContext) {
        let palette = redaction.palette.isEmpty ? [solid] : redaction.palette
        let base = redaction.fill == .solid ? solid : palette[0]
        switch redaction.area {
        case .rectangle(let rect):
            let aligned = context.convertToUserSpace(context.convertToDeviceSpace(rect).integral)
            context.setShouldAntialias(false)
            context.setFillColor(base.cgColor())
            context.fill(aligned)
            guard redaction.fill == .mosaic else { return }
            context.clip(to: aligned)
            drawTiles(over: aligned, palette: palette, seed: redaction.seed, in: context)
        case .stroke(let points):
            guard let first = points.first else { return }
            let path = points.count > 1 ? resampled(smoothed(points), spacing: 2) : [first, CGPoint(x: first.x + 0.5, y: first.y)]
            strokeOpaque(path, width: width, color: base, in: context)
            // Smoothing cuts sharp corners, so the line exactly as drawn is covered as well.
            if points.count > 2 { strokeOpaque(points, width: width, color: base, in: context) }
            guard redaction.fill == .mosaic else { return }
            context.addLines(between: path)
            context.setLineWidth(width)
            context.replacePathWithStrokedPath()
            let bounds = context.boundingBoxOfPath
            context.clip()
            drawTiles(over: bounds, palette: palette, seed: redaction.seed, in: context)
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

    private static func drawTiles(over rect: CGRect, palette: [AnnotationColor], seed: UInt64, in context: CGContext) {
        guard !rect.isNull, !rect.isEmpty else { return }
        context.setShouldAntialias(false)
        let side: CGFloat = 10
        let minColumn = Int(floor(rect.minX / side))
        let maxColumn = Int(ceil(rect.maxX / side))
        let minRow = Int(floor(rect.minY / side))
        let maxRow = Int(ceil(rect.maxY / side))
        let second = palette[0]
        for row in minRow..<maxRow {
            for column in minColumn..<maxColumn {
                var random = SeededGenerator(seed: tileSeed(seed: seed, column: column, row: row))
                let first = palette[Int.random(in: 0..<palette.count, using: &random)]
                context.setFillColor(first.mixed(with: second, by: CGFloat.random(in: 0.25...0.85, using: &random)).shaded(by: CGFloat.random(in: -0.05...0.05, using: &random)).cgColor())
                context.fill(CGRect(x: CGFloat(column) * side, y: CGFloat(row) * side, width: side, height: side))
            }
        }
    }

    private static func tileSeed(seed: UInt64, column: Int, row: Int) -> UInt64 {
        var hash = seed ^ (UInt64(bitPattern: Int64(column)) &* 0x9E3779B97F4A7C15)
        hash = (hash ^ (hash >> 30)) &* 0xBF58476D1CE4E5B9
        hash ^= UInt64(bitPattern: Int64(row)) &* 0x94D049BB133111EB
        hash = (hash ^ (hash >> 27)) &* 0x94D049BB133111EB
        return hash ^ (hash >> 31)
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
            guard case .redaction(var redaction) = annotation.shape, redaction.fill != .solid, redaction.palette.isEmpty else { return annotation }
            let start: CGPoint
            let baseRadius: CGFloat
            switch redaction.area {
            case .stroke(let points):
                start = points.first ?? .zero
                baseRadius = max(44, Annotation.redactionWidth(for: annotation.width) * 1.5)
            case .rectangle(let rect):
                start = CGPoint(x: rect.minX, y: rect.maxY)
                baseRadius = 44
            }
            redaction.palette = palette(in: image, pointSize: pointSize, around: start, crop: crop, covered: covered, minimumRadius: baseRadius)
            var copy = annotation
            copy.shape = .redaction(redaction)
            return copy
        }
    }

    /// The few most common visible colours around a point. Only these colours are kept, not where they were.
    static func palette(in image: CGImage, pointSize: CGSize, around point: CGPoint, crop: CGRect, covered: [Annotation], minimumRadius: CGFloat = 44) -> [AnnotationColor] {
        for radius in [minimumRadius, minimumRadius * 2, minimumRadius * 4] {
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
