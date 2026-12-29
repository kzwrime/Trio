import CoreGraphics
import Foundation

public struct RecencyTracker<Identifier: Hashable> {
    private var stamps: [Identifier: UInt64] = [:]
    private var clock: UInt64 = 0

    public init() {}

    public mutating func nextStamp() -> UInt64 {
        clock += 1
        return clock
    }

    public mutating func touch(_ identifier: Identifier, stamp: UInt64) {
        stamps[identifier] = max(stamps[identifier] ?? 0, stamp)
    }

    public mutating func touch(_ identifier: Identifier) {
        touch(identifier, stamp: nextStamp())
    }

    public mutating func retain(_ identifiers: Set<Identifier>) {
        stamps = stamps.filter { identifiers.contains($0.key) }
    }

    public func ordered(_ identifiers: [Identifier], stacking: [Identifier: Int]) -> [Identifier] {
        identifiers.enumerated().sorted { left, right in
            let leftStamp = stamps[left.element] ?? 0
            let rightStamp = stamps[right.element] ?? 0
            if leftStamp != rightStamp { return leftStamp > rightStamp }
            let leftDepth = stacking[left.element] ?? .max
            let rightDepth = stacking[right.element] ?? .max
            if leftDepth != rightDepth { return leftDepth < rightDepth }
            return left.offset < right.offset
        }.map(\.element)
    }
}

public struct WindowCandidate {
    public let identifier: UInt32
    public let processIdentifier: Int32
    public let frame: CGRect
    public let isOnScreen: Bool
    public let isListed: Bool
    public let spaces: Set<UInt64>
    public let title: String
    public let hasControls: Bool

    public init(identifier: UInt32, processIdentifier: Int32, frame: CGRect, isOnScreen: Bool, isListed: Bool, spaces: Set<UInt64>, title: String = "", hasControls: Bool = true) {
        self.identifier = identifier
        self.processIdentifier = processIdentifier
        self.frame = frame
        self.isOnScreen = isOnScreen
        self.isListed = isListed
        self.spaces = spaces
        self.title = title
        self.hasControls = hasControls
    }
}

public enum WindowVisibility {
    private struct TabGroup: Hashable {
        let processIdentifier: Int32
        let spaces: Set<UInt64>
        let originX: CGFloat
        let originY: CGFloat
        let width: CGFloat
        let height: CGFloat
    }

    public static func switchable(_ candidates: [WindowCandidate], currentSpaces: Set<UInt64>) -> [UInt32] {
        var groups = Set<TabGroup>()
        let framed = Dictionary(grouping: candidates.filter(\.hasControls), by: \.processIdentifier)
        return candidates.filter { candidate in
            if isOverlay(candidate, above: framed[candidate.processIdentifier] ?? []) { return false }
            if candidate.isOnScreen || candidate.isListed { return true }
            guard !candidate.spaces.isEmpty, candidate.spaces.isDisjoint(with: currentSpaces) else { return false }
            return groups.insert(TabGroup(
                processIdentifier: candidate.processIdentifier,
                spaces: candidate.spaces,
                originX: candidate.frame.minX,
                originY: candidate.frame.minY,
                width: candidate.frame.width,
                height: candidate.frame.height
            )).inserted
        }.map(\.identifier)
    }

    /// A strip without window buttons inside a window of the same app, such as the find bar of Chrome.
    private static let tallestStrip: CGFloat = 120
    private static let overlayTitles: Set<String> = ["WatermarkWidget"]

    private static func isOverlay(_ candidate: WindowCandidate, above windows: [WindowCandidate]) -> Bool {
        if overlayTitles.contains(candidate.title) { return true }
        guard !candidate.hasControls else { return false }
        return windows.contains { window in
            if candidate.frame.height <= tallestStrip, window.frame.insetBy(dx: -2, dy: -2).contains(candidate.frame) { return true }
            return abs(window.frame.minX - candidate.frame.minX) <= 2 && abs(window.frame.minY - candidate.frame.minY) <= 2
                && abs(window.frame.maxX - candidate.frame.maxX) <= 2 && abs(window.frame.maxY - candidate.frame.maxY) <= 2
        }
    }
}

public struct SearchKey {
    private let forms: [String]

    public init(_ parts: [String]) {
        forms = parts.flatMap { part -> [String] in
            let plain = part.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            let latin = (part.applyingTransform(.toLatin, reverse: false) ?? part).folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            let words = latin.split { !$0.isLetter && !$0.isNumber }
            return [plain, words.joined(), String(words.compactMap(\.first))]
        }
    }

    public func matches(_ query: String) -> Bool {
        query.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .split(separator: " ")
            .allSatisfy { term in forms.contains { $0.contains(term) } }
    }
}

public struct SwitcherSelection: Equatable {
    public private(set) var index: Int
    public private(set) var count: Int

    public init(count: Int, startsOnCurrent: Bool, reversed: Bool) {
        self.count = count
        if count == 0 { index = 0 }
        else if reversed { index = count - 1 }
        else { index = startsOnCurrent && count > 1 ? 1 : 0 }
    }

    public mutating func advance(by offset: Int) {
        guard count > 0 else { return }
        index = ((index + offset) % count + count) % count
    }

    public mutating func moveRow(by offset: Int, columns: Int) {
        let target = index + offset * columns
        if target >= 0, target < count { index = target }
        else if offset > 0, index / columns < (count - 1) / columns { index = count - 1 }
    }

    public mutating func select(_ newIndex: Int) {
        if newIndex >= 0, newIndex < count { index = newIndex }
    }

    public mutating func remove(at removedIndex: Int) {
        guard removedIndex >= 0, removedIndex < count else { return }
        count -= 1
        if removedIndex < index || index >= count { index = max(0, index - 1) }
    }
}

public struct SwitcherPointerGuard: Equatable {
    public private(set) var isVisible = false
    public private(set) var anchor = CGPoint.zero
    public private(set) var isUnlocked = false

    public init() {}

    public mutating func begin(at point: CGPoint) {
        isVisible = false
        anchor = point
        isUnlocked = false
    }

    public mutating func reveal(at point: CGPoint) {
        isVisible = true
        anchor = point
        isUnlocked = false
    }

    public mutating func reset(at point: CGPoint) {
        anchor = point
        isUnlocked = false
    }

    public mutating func shouldSelect(index: Int, current: Int, pointer: CGPoint, threshold: CGFloat = 12) -> Bool {
        guard isVisible else { return false }
        if !isUnlocked {
            guard hypot(pointer.x - anchor.x, pointer.y - anchor.y) > threshold else { return false }
            isUnlocked = true
        }
        return index != current
    }
}
