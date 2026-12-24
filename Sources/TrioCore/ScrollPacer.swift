import CoreGraphics
import Foundation

/// Decides how far to scroll after each captured frame, so that consecutive frames always overlap.
/// Distances are in points and grow downwards.
public struct ScrollPacer {
    public enum Mode: Equatable { case automatic, manual, paused, ended }

    private static let settleTime: TimeInterval = 0.4
    private static let endTime: TimeInterval = 4
    private static let stuckTime: TimeInterval = 0.7
    private let viewport: CGFloat
    private let speed: CGFloat
    public private(set) var mode: Mode
    public private(set) var hasMoved = false
    /// The content here cannot be matched, for example a blank area taller than the region.
    public private(set) var isBlocked = false
    private var failures = 0
    private var lastFailure: CGFloat?
    private var lastRelease: TimeInterval = 0
    private var pending: CGFloat = 0
    private var inFlight: CGFloat = 0
    private var recovery: CGFloat = 0
    private var isLost = false
    private var lostSince: TimeInterval = 0
    private var offset: CGFloat = 0
    private var lastTime: TimeInterval?
    private var lastMovement: TimeInterval = 0

    public init(viewport: CGFloat, speed: CGFloat = 260, startsAutomatically: Bool = true) {
        self.viewport = viewport
        self.speed = min(speed, viewport)
        mode = startsAutomatically ? .automatic : .manual
    }

    public var isRecovering: Bool { isLost && abs(recovery) >= 1 }

    /// The page is back where the last match was and still looks different, so its content must have changed in place.
    public func acceptsChange(at time: TimeInterval) -> Bool {
        mode == .automatic && isLost && !isRecovering && time - lostSince > Self.settleTime * 2
    }

    /// Scrolling was asked for, but nothing has happened yet.
    public func isStuck(at time: TimeInterval) -> Bool { mode == .automatic && !hasMoved && !isLost && lastTime != nil && time - lastMovement > Self.stuckTime }

    public mutating func userScrolled(by distance: CGFloat) {
        guard distance != 0 else { return }
        if mode != .manual { pending = 0 }
        isBlocked = false
        mode = .manual
        recovery = 0
        if pending * distance < 0 { pending = 0 }
        pending = min(max(pending + distance, -viewport), viewport)
    }

    public mutating func toggle() {
        pending = 0
        isBlocked = false
        failures = 0
        mode = mode == .automatic ? .paused : .automatic
        lastTime = nil
    }

    /// Nothing can be scrolled right now, for example because the pointer is elsewhere.
    public mutating func hold() {
        pending = 0
        lastTime = nil
    }

    /// Starts the wait for movement again, for example after the pointer went to another place.
    public mutating func restartWaiting() { lastTime = nil }

    /// Returns the distance to scroll next. `offset` is where the last matching frame was.
    public mutating func next(offset newOffset: CGFloat, isLost nowLost: Bool, at time: TimeInterval) -> CGFloat {
        if lastTime == nil { lastMovement = time }
        let elapsed = min(max(time - (lastTime ?? time), 0), 0.1)
        lastTime = time

        if nowLost {
            if !isLost {
                lostSince = time
                recovery = -inFlight
                pending = 0
                inFlight = 0
            }
            if !isLost {
                failures = lastFailure.map { abs($0 - offset) < viewport * 0.1 } == true ? failures + 1 : 1
                lastFailure = offset
            }
            isLost = true
            lastMovement = time
            if abs(recovery) >= 1 {
                let step = limited(recovery, to: viewport * 0.15)
                recovery -= step
                return step
            }
            return mode == .manual ? take(limit: viewport * 0.15) : 0
        }
        isLost = false
        recovery = 0
        let moved = newOffset - offset
        offset = newOffset
        if moved != 0 {
            hasMoved = true
            lastMovement = time
            // Events are handled in order, so moving the other way means everything before has been handled too.
            let remaining = inFlight - moved
            inFlight = moved * inFlight > 0 && remaining * inFlight > 0 ? remaining : 0
        } else if time - max(lastMovement, lastRelease) > Self.settleTime {
            // Either the app is busy and will catch up all at once, or it ignored the events. Release only a little.
            inFlight -= limited(inFlight, to: max(viewport * 0.05, 1))
            lastRelease = time
        }
        if failures >= 3, mode == .automatic {
            mode = .paused
            isBlocked = true
        }

        switch mode {
        case .paused, .ended: return 0
        case .manual: break
        case .automatic:
            if time - lastMovement > Self.endTime {
                mode = .ended
                pending = 0
                return 0
            }
            pending = min(pending + speed * CGFloat(elapsed), viewport * 0.2)
        }
        let room = pending * inFlight < 0 ? viewport * 0.5 : viewport * 0.5 - abs(inFlight)
        let step = take(limit: max(0, min(viewport * 0.25, room)))
        inFlight += step
        return step
    }

    private mutating func take(limit: CGFloat) -> CGFloat {
        let step = limited(pending, to: limit)
        pending -= step
        return step
    }

    private func limited(_ distance: CGFloat, to limit: CGFloat) -> CGFloat {
        min(max(distance, -limit), limit).rounded(.towardZero)
    }
}
