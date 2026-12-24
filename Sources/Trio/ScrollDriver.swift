import AppKit
import os
import TrioCore

/// Takes over the scroll wheel inside a region while a long screenshot is running.
/// It sits behind other event taps, so tools such as Mos have already applied the user's own direction and smoothing.
/// The tap has its own thread: a busy main thread must never hold up the mouse for the whole system.
@MainActor
final class ScrollDriver {
    private nonisolated static let marker: Int64 = 0x5452494F
    private static let changedPhase: Int64 = 2
    private nonisolated static let menuLayer = 20

    /// Everything the tap thread reads. Rectangles use the global top-left coordinates of events.
    private struct State {
        var region = CGRect.null
        var excluded = CGRect.null
        var isSwallowingClick = false
        var ignoresMomentum = false
        var timeouts = 0
        func accepts(_ point: CGPoint) -> Bool { region.contains(point) && !excluded.contains(point) }
    }

    private final class Tap: @unchecked Sendable {
        let state = OSAllocatedUnfairLock(initialState: State())
        let onScroll: @Sendable (CGFloat) -> Void
        let onClick: @Sendable () -> Void
        private var port: CFMachPort?
        private var loop: CFRunLoop?

        init(onScroll: @escaping @Sendable (CGFloat) -> Void, onClick: @escaping @Sendable () -> Void) {
            self.onScroll = onScroll
            self.onClick = onClick
        }

        func start() -> Bool {
            let types: [CGEventType] = [.scrollWheel, .leftMouseDown, .leftMouseDragged, .leftMouseUp]
            let mask = types.reduce(CGEventMask(0)) { $0 | 1 << CGEventMask($1.rawValue) }
            let context = Unmanaged.passUnretained(self).toOpaque()
            guard let port = CGEvent.tapCreate(tap: .cgAnnotatedSessionEventTap, place: .tailAppendEventTap, options: .defaultTap, eventsOfInterest: mask, callback: { _, type, event, context in
                guard let context else { return Unmanaged.passUnretained(event) }
                return Unmanaged<Tap>.fromOpaque(context).takeUnretainedValue().receive(type, event) ? Unmanaged.passUnretained(event) : nil
            }, userInfo: context) else { return false }
            self.port = port
            let ready = DispatchSemaphore(value: 0)
            let thread = Thread { [self] in
                loop = CFRunLoopGetCurrent()
                CFRunLoopAddSource(loop, CFMachPortCreateRunLoopSource(nil, port, 0), .commonModes)
                ready.signal()
                CFRunLoopRun()
            }
            thread.qualityOfService = .userInteractive
            thread.start()
            ready.wait()
            return true
        }

        func stop() {
            if let port { CFMachPortInvalidate(port) }
            if let loop { CFRunLoopStop(loop) }
        }

        private func receive(_ type: CGEventType, _ event: CGEvent) -> Bool {
            switch type {
            case .tapDisabledByTimeout, .tapDisabledByUserInput:
                let timeouts = state.withLock { $0.timeouts += 1; return $0.timeouts }
                if timeouts <= 3, let port { CGEvent.tapEnable(tap: port, enable: true) }
            case .scrollWheel:
                if event.getIntegerValueField(.eventSourceUserData) == ScrollDriver.marker {
                    event.setIntegerValueField(.scrollWheelEventScrollPhase, value: 0)
                    return true
                }
                let vertical = event.getDoubleValueField(.scrollWheelEventPointDeltaAxis1)
                let horizontal = event.getDoubleValueField(.scrollWheelEventPointDeltaAxis2)
                let isMomentum = event.getIntegerValueField(.scrollWheelEventMomentumPhase) != 0
                let location = event.location
                let (isAccepted, isIgnored) = state.withLock { state in
                    if !isMomentum { state.ignoresMomentum = false }
                    return (state.accepts(location), state.ignoresMomentum)
                }
                guard isAccepted, vertical != 0 || horizontal == 0 else { return true }
                if !isIgnored, vertical != 0 { onScroll(-vertical) }
                return false
            case .leftMouseDown:
                let location = event.location
                guard state.withLock({ $0.accepts(location) }), !ScrollDriver.isMenu(at: location) else { return true }
                state.withLock {
                    $0.isSwallowingClick = true
                    $0.ignoresMomentum = true
                }
                onClick()
                return false
            case .leftMouseDragged: return !state.withLock { $0.isSwallowingClick }
            case .leftMouseUp:
                return !state.withLock { state in
                    defer { state.isSwallowingClick = false }
                    return state.isSwallowingClick
                }
            default: break
            }
            return true
        }
    }

    private var tap: Tap?
    var onScroll: ((CGFloat) -> Void)?
    var onClick: (() -> Void)?

    var isRunning: Bool { tap != nil }
    var isPointerInside: Bool {
        guard let tap, let location = CGEvent(source: nil)?.location else { return false }
        return tap.state.withLock { $0.accepts(location) }
    }

    func start(in region: CGRect, excluding excluded: CGRect) -> Bool {
        stop()
        guard AXIsProcessTrusted() else { return false }
        let tap = Tap(
            onScroll: { [weak self] distance in DispatchQueue.main.async { self?.onScroll?(distance) } },
            onClick: { [weak self] in DispatchQueue.main.async { self?.onClick?() } }
        )
        tap.state.withLock {
            $0.region = region
            $0.excluded = excluded
        }
        guard tap.start() else { return false }
        self.tap = tap
        return true
    }

    func stop() {
        guard let tap else { return }
        self.tap = nil
        let isPressed = tap.state.withLock { state in
            state.region = .null
            return state.isSwallowingClick
        }
        // The app below never saw this press, so it must not see the release either.
        DispatchQueue.main.asyncAfter(deadline: .now() + (isPressed ? 1 : 0)) { tap.stop() }
    }

    /// Warping alone does not tell the system which window is under the pointer, and scrolling would go to the old one.
    /// Apps with a transparent window over the whole screen let events through again only after a few more moves.
    func movePointer(to point: CGPoint) {
        for step in 0...8 {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(step) * 0.02) { [weak self] in
                guard self?.isRunning == true else { return }
                let place = CGPoint(x: point.x + CGFloat(step % 2), y: point.y)
                CGWarpMouseCursorPosition(place)
                CGEvent(mouseEventSource: CGEventSource(stateID: .hidSystemState), mouseType: .mouseMoved, mouseCursorPosition: place, mouseButton: .left)?.post(tap: .cghidEventTap)
            }
        }
    }

    /// The event carries a trackpad phase so that smoothing tools leave it alone. The tap removes the phase again,
    /// because apps answer an unfinished trackpad gesture by stretching past the end of the page.
    func scroll(by distance: CGFloat) {
        guard distance != 0, isRunning, let event = CGEvent(scrollWheelEvent2Source: CGEventSource(stateID: .hidSystemState), units: .pixel, wheelCount: 1, wheel1: -Int32(distance), wheel2: 0, wheel3: 0) else { return }
        event.flags = []
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: Self.changedPhase)
        event.setIntegerValueField(.eventSourceUserData, value: Self.marker)
        event.post(tap: .cgSessionEventTap)
    }

    /// Menus and notifications above the region keep their clicks. Windows covering a whole display are not menus:
    /// the Dock and corporate watermarks keep such windows above everything and let clicks through.
    private nonisolated static func isMenu(at point: CGPoint) -> Bool {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[CFString: Any]] ?? []
        var display = CGDirectDisplayID()
        var count: UInt32 = 0
        CGGetDisplaysWithPoint(point, 1, &display, &count)
        let screen = count > 0 ? CGDisplayBounds(display) : .infinite
        let top = windows.first { window in
            guard window[kCGWindowOwnerPID] as? pid_t != getpid(), let bounds = window[kCGWindowBounds] as? NSDictionary, let rect = CGRect(dictionaryRepresentation: bounds) else { return false }
            return (window[kCGWindowAlpha] as? Double ?? 1) > 0 && rect.contains(point) && !rect.contains(screen)
        }
        return (top?[kCGWindowLayer] as? Int ?? 0) >= menuLayer
    }
}
