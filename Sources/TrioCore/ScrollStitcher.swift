import CoreGraphics
import Foundation

public struct ScrollStitcher {
    public enum Outcome: Equatable { case unchanged, extended, lost, full }

    /// Rows stored outwards from an edge, each with the distance to the nearest frame edge it was taken at.
    private struct Strip {
        let stride: Int
        var bytes: [UInt8] = []
        var depths: [Int] = []

        mutating func write(_ row: ArraySlice<UInt8>, at index: Int, depth: Int, limit: Int, isForced: Bool) {
            if index == depths.count {
                bytes.append(contentsOf: row)
                depths.append(depth)
            } else if isForced || depth > depths[index] && depths[index] < limit {
                bytes.replaceSubrange(index * stride..<(index + 1) * stride, with: row)
                depths[index] = depth
            }
        }

        mutating func keep(_ count: Int) {
            bytes.removeLast(max(0, depths.count - count) * stride)
            depths.removeLast(max(0, depths.count - count))
        }
    }

    /// Each row is reduced to the mean brightness of `columns` segments. Averaging absorbs the per-pixel
    /// dithering that displays add, which makes exact pixel comparison unreliable.
    private struct Frame {
        static let columns = 32
        static let tolerance: Float = 1
        let width: Int
        let height: Int
        let pixels: [UInt8]
        let means: [Float]

        init?(_ image: CGImage, colorSpace: CGColorSpace) {
            let (width, height) = (image.width, image.height)
            let stride = width * 4
            var buffer = [UInt8](repeating: 0, count: stride * height)
            let isDrawn = buffer.withUnsafeMutableBytes { bytes -> Bool in
                guard let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: stride, space: colorSpace, bitmapInfo: ScrollStitcher.bitmapInfo) else { return false }
                context.setBlendMode(.copy)
                context.interpolationQuality = .none
                context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
                return true
            }
            let scrollBar = min(width / 10, 40)
            let segment = (width - scrollBar) / Self.columns
            guard isDrawn, segment > 0 else { return nil }
            var means = [Float](repeating: 0, count: height * Self.columns)
            buffer.withUnsafeBufferPointer { bytes in
                means.withUnsafeMutableBufferPointer { output in
                    for row in 0..<height {
                        for column in 0..<Self.columns {
                            var total: UInt32 = 0
                            var index = row * stride + column * segment * 4
                            for _ in 0..<segment {
                                total &+= UInt32(bytes[index]) &+ UInt32(bytes[index + 1]) &+ UInt32(bytes[index + 2])
                                index += 4
                            }
                            output[row * Self.columns + column] = Float(total) / Float(segment * 3)
                        }
                    }
                }
            }
            self.width = width
            self.height = height
            self.means = means
            pixels = buffer
        }

        func rows(_ range: Range<Int>) -> ArraySlice<UInt8> { pixels[range.lowerBound * width * 4..<range.upperBound * width * 4] }

        func isUniform(_ row: Int) -> Bool {
            let start = row * Self.columns
            return (start..<start + Self.columns).allSatisfy { abs(means[$0] - means[start]) <= Self.tolerance }
        }
    }

    private static let bitmapInfo = CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
    private static let longestBlank = 4
    private let colorSpace: CGColorSpace
    private let maximumPixels: Int
    private var current: Frame
    /// How far the last matching frame is from the first one, in pixels.
    public private(set) var position = 0
    private var below: Strip
    private var above: Strip
    /// Columns that have scrolled before. Side bars never do.
    private var scrolling = Set<Int>()
    private var blankStart: Int?

    public init?(_ image: CGImage, maximumPixels: Int = 60_000_000) {
        colorSpace = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let frame = Frame(image, colorSpace: colorSpace) else { return nil }
        self.maximumPixels = maximumPixels
        current = frame
        below = Strip(stride: frame.width * 4)
        above = Strip(stride: frame.width * 4)
        write(frame, at: 0)
    }

    public var height: Int { above.depths.count + below.depths.count }

    /// `expected` is how far the page was asked to scroll since the last frame. It is used only where nothing is visible to
    /// measure by. `acceptsChange` takes a frame that matches nothing as the same place with new content.
    public mutating func add(_ image: CGImage, expected: Int = 0, acceptsChange: Bool = false) -> Outcome {
        guard image.width == current.width, image.height == current.height, let frame = Frame(image, colorSpace: colorSpace) else { return .lost }
        var match = Self.match(current, frame)
        var isMeasured = true
        if match?.offset ?? 0 == 0, expected != 0, isBlank(current) {
            isMeasured = false
            let start = blankStart ?? position
            let next = position + expected
            guard abs(next - start) <= frame.height * Self.longestBlank else { return .unchanged }
            blankStart = start
            match = Match(offset: expected, columns: [])
        }
        var isForced = false
        if match == nil, acceptsChange {
            isForced = true
            match = Match(offset: 0, columns: [])
        }
        guard let match else { return .lost }
        guard match.offset != 0 || isForced else { return .unchanged }
        let next = position + match.offset
        let growth = max(0, next + frame.height - below.depths.count) + max(0, -next - above.depths.count)
        guard (height + growth) * frame.width <= maximumPixels else { return .full }
        if isMeasured {
            blankStart = nil
            scrolling.formUnion(match.columns)
        }
        write(frame, at: next, isForced: isForced)
        current = frame
        position = next
        return growth > 0 ? .extended : .unchanged
    }

    /// Every row is kept from the frame that showed it farthest from the edges. Bars and input fields that float over
    /// the page sit near the edges, so they are replaced as soon as the page moves on.
    private mutating func write(_ frame: Frame, at position: Int, isForced: Bool = false) {
        let limit = frame.height * 2 / 5
        func write(_ row: Int) {
            let depth = min(row, frame.height - 1 - row)
            let isForced = isForced && row >= frame.height / 8
            let target = position + row
            if target >= 0 {
                below.write(frame.rows(row..<row + 1), at: target, depth: depth, limit: limit, isForced: isForced)
            } else {
                above.write(frame.rows(row..<row + 1), at: -1 - target, depth: depth, limit: limit, isForced: isForced)
            }
        }
        let origin = min(max(-position, 0), frame.height)
        for row in origin..<frame.height { write(row) }
        for row in (0..<origin).reversed() { write(row) }
    }

    /// Nothing to measure by: the part of the page that scrolls is empty, apart from bars near the edges.
    private func isBlank(_ frame: Frame) -> Bool {
        guard !scrolling.isEmpty else { return false }
        let margin = frame.height / 6
        return (margin + 1..<frame.height - margin).allSatisfy { row in
            scrolling.allSatisfy { column in
                let index = row * Frame.columns + column
                return abs(frame.means[index] - frame.means[index - Frame.columns]) <= Frame.tolerance * 3
            }
        }
    }

    public func image() -> CGImage? {
        var (above, below) = (above, below)
        // An empty stretch that never led to anything is the end of the page.
        if let blankStart {
            below.keep(max(0, blankStart + current.height))
            above.keep(max(0, -blankStart))
        }
        let stride = current.width * 4
        var data = Data(capacity: (above.depths.count + below.depths.count) * stride)
        for row in above.depths.indices.reversed() { data.append(contentsOf: above.bytes[row * stride..<(row + 1) * stride]) }
        data.append(contentsOf: below.bytes)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(
            width: current.width, height: data.count / stride, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: stride, space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: Self.bitmapInfo), provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
        )
    }

    private struct Match {
        let offset: Int
        let columns: Set<Int>
    }

    private struct Agreement {
        var agreeing = 0
        var compared = 0
        var share: Double { compared == 0 ? 0 : Double(agreeing) / Double(compared) }
    }

    private static func match(_ previous: Frame, _ next: Frame) -> Match? {
        let columns = Frame.columns
        let tolerance = Frame.tolerance
        let height = previous.height
        let old = previous.means
        let new = next.means
        let still = Match(offset: 0, columns: [])
        func isStatic(_ row: Int) -> Bool { (row * columns..<(row + 1) * columns).allSatisfy { abs(old[$0] - new[$0]) <= tolerance } }
        var header = 0
        while header < height, isStatic(header) { header += 1 }
        if header == height { return still }
        var footer = 0
        while footer < height - header, isStatic(height - 1 - footer) { footer += 1 }
        while header > 0, next.isUniform(header - 1) { header -= 1 }
        let band = header..<(height - footer)

        // Only edges that changed in place carry information about the scroll distance.
        let edges = band.dropFirst().compactMap { row -> (row: Int, cells: [Int])? in
            let cells = (0..<columns).filter { column in
                let index = row * columns + column
                return abs(new[index] - old[index]) > tolerance && abs(new[index] - new[index - columns]) > tolerance * 3
            }
            return cells.isEmpty ? nil : (row, cells)
        }
        let step = max(1, edges.count / 240)
        let sampled = stride(from: 0, to: edges.count, by: step).map { edges[$0] }

        func agreement(_ offset: Int, _ rows: [(row: Int, cells: [Int])]) -> Agreement {
            var result = Agreement()
            old.withUnsafeBufferPointer { old in
                new.withUnsafeBufferPointer { new in
                    for (row, cells) in rows where band.contains(row + offset) {
                        result.compared += cells.count
                        for column in cells where abs(new[row * columns + column] - old[(row + offset) * columns + column]) <= tolerance * 1.5 { result.agreeing += 1 }
                    }
                }
            }
            return result
        }
        func found(_ offset: Int) -> Match {
            var votes = [Int](repeating: 0, count: columns)
            for (row, cells) in edges where band.contains(row + offset) {
                for column in cells { votes[column] += abs(new[row * columns + column] - old[(row + offset) * columns + column]) <= tolerance * 1.5 ? 1 : -1 }
            }
            return Match(offset: offset, columns: Set(votes.indices.filter { votes[$0] > 0 }))
        }

        let results = (1..<max(band.count, 2)).flatMap { [$0, -$0] }.map { ($0, agreement($0, sampled)) }
        var best: (offset: Int, score: Int)?
        for (offset, result) in results {
            let score = result.agreeing * 3 - result.compared * 2
            if score > best?.score ?? 0 { best = (offset, score) }
        }
        if let best {
            let result = agreement(best.offset, edges)
            if result.compared >= 24, result.share >= 0.7 { return found(best.offset) }
        }

        // With a video or an animation in view most edges disagree. Each column then votes on its own, so that columns
        // full of moving pictures drop out, and the winner has to stand out from every other distance.
        let votes = results.map { offset, _ -> (offset: Int, score: Int) in
            var agreeing = [Int](repeating: 0, count: columns)
            var compared = agreeing
            for (row, cells) in sampled where band.contains(row + offset) {
                for column in cells {
                    compared[column] += 1
                    if abs(new[row * columns + column] - old[(row + offset) * columns + column]) <= tolerance * 1.5 { agreeing[column] += 1 }
                }
            }
            return (offset, (0..<columns).reduce(0) { $0 + max(0, agreeing[$1] * 3 - compared[$1]) })
        }
        if let leader = votes.max(by: { $0.score < $1.score }), leader.score >= 96 {
            let rival = votes.filter { abs($0.offset - leader.offset) > 3 }.map(\.score).max() ?? 0
            if Double(leader.score) >= Double(rival) * 1.6 { return found(leader.offset) }
        }
        return isMostlyStatic(previous, next) ? still : nil
    }

    private static func isMostlyStatic(_ previous: Frame, _ next: Frame) -> Bool {
        var total = 0
        var unchanged = 0
        for row in 0..<previous.height where !previous.isUniform(row) {
            for index in row * Frame.columns..<(row + 1) * Frame.columns {
                total += 1
                if abs(previous.means[index] - next.means[index]) <= Frame.tolerance { unchanged += 1 }
            }
        }
        return total > 0 && unchanged * 10 >= total * 9
    }
}
