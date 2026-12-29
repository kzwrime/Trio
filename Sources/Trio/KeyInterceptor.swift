import AppKit

/// While the switcher is open with its modifier held, keys belong to the switcher alone. Without this, global shortcuts
/// of other apps, such as ⌥Space, would fire as well. The tap exists only while the switcher is open.
@MainActor
final class KeyInterceptor {
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var drained: Int64?
    private var drainToken = 0
    /// Returns true when the key was used.
    var onKeyDown: ((CGEvent) -> Bool)?
    var onFlagsChanged: ((CGEventFlags) -> Void)?

    func start() {
        drained = nil
        drainToken += 1
        guard tap == nil, AXIsProcessTrusted() else { return }
        let context = Unmanaged.passUnretained(self).toOpaque()
        let mask = CGEventMask(
            1 << CGEventType.keyDown.rawValue
                | 1 << CGEventType.keyUp.rawValue
                | 1 << CGEventType.flagsChanged.rawValue
        )
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask, callback: { _, type, event, context in
            guard let context else { return Unmanaged.passUnretained(event) }
            let interceptor = Unmanaged<KeyInterceptor>.fromOpaque(context).takeUnretainedValue()
            let isUsed = MainActor.assumeIsolated { interceptor.receive(type, event) }
            return isUsed ? nil : Unmanaged.passUnretained(event)
        }, userInfo: context) else { return }
        let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        self.tap = tap
        self.source = source
    }

    /// A key that closed the switcher may still be held down. Its repeats must not reach the next app.
    func stop(draining key: UInt16?) {
        guard let key, CGEventSource.keyState(.combinedSessionState, key: key) else { return tearDownSoon() }
        drained = Int64(key)
        drainToken += 1
        let token = drainToken
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            if self?.drainToken == token, self?.drained == Int64(key) { self?.tearDownSoon() }
        }
    }

    /// Never from inside the callback, which still has to return its verdict.
    private func tearDownSoon() {
        drained = nil
        let (tap, source) = (tap, source)
        self.tap = nil
        self.source = nil
        DispatchQueue.main.async {
            if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
            if let tap { CFMachPortInvalidate(tap) }
        }
    }

    private func receive(_ type: CGEventType, _ event: CGEvent) -> Bool {
        guard tap != nil else { return false }
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return false
        }
        if let drained {
            guard type == .keyDown || type == .keyUp, event.getIntegerValueField(.keyboardEventKeycode) == drained else { return false }
            if type == .keyUp { tearDownSoon() }
            return true
        }
        if type == .flagsChanged {
            onFlagsChanged?(event.flags)
            return false
        }
        return type == .keyDown && onKeyDown?(event) == true
    }
}
