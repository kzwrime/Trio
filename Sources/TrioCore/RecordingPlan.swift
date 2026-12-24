import CoreGraphics

/// Size and bit rate of a screen recording. Screens are mostly still, so a low rate per pixel stays sharp.
public struct RecordingPlan: Equatable {
    public enum Quality: String, CaseIterable, Codable { case compact, balanced, sharp }

    public static let framesPerSecond = 30
    public static let minimumFreeSpace: Int64 = 1 << 30
    public let width: Int
    public let height: Int
    public let bitRate: Int

    public init(size: CGSize, scale: CGFloat, quality: Quality) {
        let (longest, bitsPerPixel): (CGFloat, CGFloat) = switch quality {
        case .compact: (1_280, 0.045)
        case .balanced: (1_920, 0.06)
        case .sharp: (3_840, 0.08)
        }
        let pixels = CGSize(width: size.width * scale, height: size.height * scale)
        let factor = min(1, longest / max(pixels.width, pixels.height, 1))
        func even(_ value: CGFloat) -> Int { max(16, Int((value * factor / 2).rounded()) * 2) }
        width = even(pixels.width)
        height = even(pixels.height)
        bitRate = max(400_000, Int(CGFloat(width * height * Self.framesPerSecond) * bitsPerPixel))
    }

    /// Volumes that do not support the "important usage" figure report it as zero, so the plain figure decides there.
    public static func hasSpace(importantUsage: Int64?, available: Int64?) -> Bool {
        if let importantUsage, importantUsage > 0 { return importantUsage >= minimumFreeSpace }
        guard let free = available ?? importantUsage else { return true }
        return free >= minimumFreeSpace
    }
}
