import CoreGraphics

public enum ResizeHandle: CaseIterable {
    case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left

    public func position(in rect: CGRect) -> CGPoint {
        switch self {
        case .topLeft: CGPoint(x: rect.minX, y: rect.maxY)
        case .top: CGPoint(x: rect.midX, y: rect.maxY)
        case .topRight: CGPoint(x: rect.maxX, y: rect.maxY)
        case .right: CGPoint(x: rect.maxX, y: rect.midY)
        case .bottomRight: CGPoint(x: rect.maxX, y: rect.minY)
        case .bottom: CGPoint(x: rect.midX, y: rect.minY)
        case .bottomLeft: CGPoint(x: rect.minX, y: rect.minY)
        case .left: CGPoint(x: rect.minX, y: rect.midY)
        }
    }

    public static func hit(_ point: CGPoint, in rect: CGRect, tolerance: CGFloat) -> ResizeHandle? {
        allCases.first { handle in
            let position = handle.position(in: rect)
            return abs(position.x - point.x) <= tolerance && abs(position.y - point.y) <= tolerance
        }
    }

    public func resize(_ rect: CGRect, to point: CGPoint) -> CGRect {
        var (left, right, bottom, top) = (rect.minX, rect.maxX, rect.minY, rect.maxY)
        switch self {
        case .topLeft: left = point.x; top = point.y
        case .top: top = point.y
        case .topRight: right = point.x; top = point.y
        case .right: right = point.x
        case .bottomRight: right = point.x; bottom = point.y
        case .bottom: bottom = point.y
        case .bottomLeft: left = point.x; bottom = point.y
        case .left: left = point.x
        }
        return CGRect(x: min(left, right), y: min(bottom, top), width: abs(right - left), height: abs(top - bottom))
    }
}

public enum Geometry {
    public enum HorizontalAlignment { case trailing, centered }

    /// Below the region when there is room, otherwise above it, otherwise at the bottom of the screen.
    public static func panelFrame(size: CGSize, around region: CGRect, in visible: CGRect) -> CGRect {
        var origin = CGPoint(x: region.midX - size.width / 2, y: region.minY - size.height - 12)
        if origin.y < visible.minY + 4 { origin.y = region.maxY + 12 }
        if origin.y + size.height > visible.maxY { origin.y = visible.minY + 12 }
        origin.x = min(max(origin.x, visible.minX + 4), visible.maxX - size.width - 4)
        return CGRect(origin: origin, size: size)
    }

    /// Keeps a two-row toolbar on the same side of `region` as its options row opens and closes.
    public static func toolbarFrame(
        size: CGSize,
        expandedHeight: CGFloat,
        around region: CGRect,
        in bounds: CGRect,
        alignment: HorizontalAlignment = .trailing,
        gap: CGFloat = 10,
        margin: CGFloat = 4
    ) -> CGRect {
        let reserved = max(size.height, expandedHeight)
        let minY = bounds.minY + margin
        let maxY = bounds.maxY - margin
        let originY: CGFloat
        if region.minY - reserved - gap >= minY {
            originY = region.minY - size.height - gap
        } else if region.maxY + gap + reserved <= maxY {
            originY = region.maxY + gap
        } else {
            let top = min(max(region.minY + gap + reserved, minY + reserved), maxY)
            originY = top - size.height
        }
        let rawX = alignment == .trailing ? region.maxX - size.width : region.midX - size.width / 2
        let maxX = max(bounds.minX + margin, bounds.maxX - size.width - margin)
        let originX = min(max(rawX, bounds.minX + margin), maxX)
        return CGRect(origin: CGPoint(x: originX, y: originY), size: size)
    }

    public static func rect(from start: CGPoint, to end: CGPoint, square: Bool = false) -> CGRect {
        var width = end.x - start.x
        var height = end.y - start.y
        if square {
            let side = max(abs(width), abs(height))
            width = width < 0 ? -side : side
            height = height < 0 ? -side : side
        }
        return CGRect(x: width < 0 ? start.x + width : start.x, y: height < 0 ? start.y + height : start.y, width: abs(width), height: abs(height))
    }

    public static func flipped(_ rect: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    public static func clamp(_ rect: CGRect, inside bounds: CGRect) -> CGRect {
        CGRect(
            x: min(max(rect.minX, bounds.minX), max(bounds.minX, bounds.maxX - rect.width)),
            y: min(max(rect.minY, bounds.minY), max(bounds.minY, bounds.maxY - rect.height)),
            width: rect.width,
            height: rect.height
        )
    }

    public static func screenIndex(for point: CGPoint, in frames: [CGRect]) -> Int? {
        if let exact = frames.firstIndex(where: {
            point.x >= $0.minX && point.x < $0.maxX && point.y > $0.minY && point.y <= $0.maxY
        }) {
            return exact
        }
        if let inclusive = frames.firstIndex(where: {
            point.x >= $0.minX && point.x <= $0.maxX && point.y >= $0.minY && point.y <= $0.maxY
        }) {
            return inclusive
        }
        return frames.enumerated().min { left, right in
            distanceSquared(from: point, to: left.element) < distanceSquared(from: point, to: right.element)
        }?.offset
    }

    private static func distanceSquared(from point: CGPoint, to rect: CGRect) -> CGFloat {
        let deltaX = point.x < rect.minX ? rect.minX - point.x : (point.x > rect.maxX ? point.x - rect.maxX : 0)
        let deltaY = point.y < rect.minY ? rect.minY - point.y : (point.y > rect.maxY ? point.y - rect.maxY : 0)
        return deltaX * deltaX + deltaY * deltaY
    }

    public static func pixelCrop(_ rect: CGRect, imageHeight: Int, scale: CGSize) -> CGRect {
        let left = (rect.minX * scale.width).rounded()
        let right = (rect.maxX * scale.width).rounded()
        let bottom = (rect.minY * scale.height).rounded()
        let top = (rect.maxY * scale.height).rounded()
        return CGRect(x: left, y: CGFloat(imageHeight) - top, width: right - left, height: top - bottom)
    }
}
