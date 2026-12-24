import AppKit
import ApplicationServices
import CSystem
import TrioCore

struct ServerWindow {
    let identifier: CGWindowID
    let processIdentifier: pid_t
    let frame: CGRect
    let isOnScreen: Bool
    let title: String?
    let ownerName: String

    static func list(onScreenOnly: Bool) -> [ServerWindow] {
        let options: CGWindowListOption = onScreenOnly ? [.optionOnScreenOnly, .excludeDesktopElements] : [.optionAll, .excludeDesktopElements]
        guard let entries = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [NSDictionary] else { return [] }
        return entries.compactMap { entry in
            guard (entry[kCGWindowLayer] as? Int) == 0,
                  (entry[kCGWindowAlpha] as? Double ?? 1) > 0,
                  let identifier = entry[kCGWindowNumber] as? UInt32,
                  let processIdentifier = entry[kCGWindowOwnerPID] as? Int32,
                  let bounds = entry[kCGWindowBounds] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary),
                  frame.width >= 80, frame.height >= 50 else { return nil }
            return ServerWindow(
                identifier: identifier,
                processIdentifier: processIdentifier,
                frame: frame,
                isOnScreen: entry[kCGWindowIsOnscreen] as? Bool ?? false,
                title: entry[kCGWindowName] as? String,
                ownerName: entry[kCGWindowOwnerName] as? String ?? ""
            )
        }
    }

    static func spaces(of identifier: CGWindowID) -> Set<UInt64> {
        Set((TrioCopySpaces(identifier) as? [NSNumber] ?? []).map(\.uint64Value))
    }

    static func currentSpaces() -> Set<UInt64> {
        let displays = TrioCopyManagedDisplaySpaces() as? [[String: Any]] ?? []
        return Set(displays.compactMap { (($0["Current Space"] as? [String: Any])?["id64"] as? NSNumber)?.uint64Value })
    }
}

struct SwitchableWindow {
    let identifier: CGWindowID
    let processIdentifier: pid_t
    let applicationName: String
    let icon: NSImage?
    var title: String
    let isMinimized: Bool
    let frame: CGRect
}

final class AccessibilityApplication: @unchecked Sendable {
    struct Snapshot {
        let identifier: CGWindowID
        let element: AXUIElement
        let title: String
        let isMinimized: Bool
        let hasControls: Bool
    }

    struct Scan {
        let listed: [Snapshot]
        let recovered: [Snapshot]
    }

    let processIdentifier: pid_t
    let queue: DispatchQueue
    private let element: AXUIElement
    private var observer: AXObserver?
    private var probeAttempts: [CGWindowID: Int] = [:]
    private static let focusQueue = DispatchQueue(label: "local.trio.focus", qos: .userInteractive, attributes: .concurrent)

    private static let notifications = [
        kAXWindowCreatedNotification, kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification,
        kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification,
    ]

    init(processIdentifier: pid_t) {
        self.processIdentifier = processIdentifier
        element = AXUIElementCreateApplication(processIdentifier)
        queue = DispatchQueue(label: "local.trio.accessibility.\(processIdentifier)", qos: .userInitiated)
    }

    deinit { if let observer { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes) } }

    func scan(missing: Set<CGWindowID>) -> Scan? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXWindowsAttribute as CFString, &value) == .success else { return nil }
        observeIfNeeded()
        let elements = value as? [AXUIElement] ?? []
        return Scan(listed: elements.compactMap(snapshot), recovered: recover(missing.filter { probeAttempts[$0, default: 0] < 4 }))
    }

    func focusedWindow() -> CGWindowID? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXFocusedWindowAttribute as CFString, &value) == .success, let value else { return nil }
        let identifier = TrioWindowID(value as! AXUIElement)
        return identifier == kCGNullWindowID ? nil : identifier
    }

    func focus(_ window: AXUIElement, identifier: CGWindowID, isMinimized: Bool) {
        if !isMinimized { Self.focusQueue.async { [processIdentifier] in _ = TrioFocusWindow(processIdentifier, identifier) } }
        queue.async(qos: .userInteractive, flags: .enforceQoS) { [self] in
            if isMinimized {
                AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
                _ = TrioFocusWindow(processIdentifier, identifier)
            }
            raise(window)
            queue.asyncAfter(deadline: .now() + 0.1) { [self] in
                guard focusedWindow() != identifier else { return }
                raise(window)
                Log.general.notice("Window focus needed a second attempt")
            }
        }
    }

    private func raise(_ window: AXUIElement) {
        AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        AXUIElementSetAttributeValue(element, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
    }

    private func snapshot(_ window: AXUIElement) -> Snapshot? {
        let identifier = TrioWindowID(window)
        guard identifier != kCGNullWindowID else { return nil }
        let attributes = [kAXSubroleAttribute, kAXTitleAttribute, kAXMinimizedAttribute, kAXCloseButtonAttribute, kAXMinimizeButtonAttribute] as CFArray
        var values: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(window, attributes, AXCopyMultipleAttributeOptions(), &values) == .success,
              let results = values as? [Any], results.count == 5 else { return nil }
        let subrole = results[0] as? String ?? ""
        let title = results[1] as? String ?? ""
        guard subrole == kAXStandardWindowSubrole || subrole == kAXDialogSubrole || (subrole == kAXUnknownSubrole && !title.isEmpty) else { return nil }
        if let observer {
            AXObserverAddNotification(observer, window, kAXUIElementDestroyedNotification as CFString, UnsafeMutableRawPointer(bitPattern: Int(processIdentifier)))
        }
        return Snapshot(identifier: identifier, element: window, title: title, isMinimized: results[2] as? Bool ?? false, hasControls: results[3...4].contains { CFGetTypeID($0 as CFTypeRef) == AXUIElementGetTypeID() })
    }

    private func recover(_ missing: Set<CGWindowID>) -> [Snapshot] {
        guard !missing.isEmpty else { return [] }
        var remaining = missing
        var recovered: [Snapshot] = []
        let deadline = DispatchTime.now().uptimeNanoseconds + 150_000_000
        for elementID in UInt64(0)..<1_000 {
            if remaining.isEmpty { break }
            if DispatchTime.now().uptimeNanoseconds > deadline {
                for identifier in remaining { probeAttempts[identifier, default: 0] += 1 }
                return recovered
            }
            guard let candidate = TrioCreateElement(processIdentifier, elementID) else { break }
            guard remaining.contains(TrioWindowID(candidate)), let snapshot = snapshot(candidate) else { continue }
            remaining.remove(snapshot.identifier)
            recovered.append(snapshot)
        }
        for identifier in remaining { probeAttempts[identifier] = .max }
        return recovered
    }

    private func observeIfNeeded() {
        guard observer == nil else { return }
        var created: AXObserver?
        let status = AXObserverCreate(processIdentifier, { _, _, notification, context in
            guard let context else { return }
            let processIdentifier = pid_t(Int(bitPattern: context))
            let name = notification as String
            MainActor.assumeIsolated { WindowRegistry.current?.accessibilityChanged(processIdentifier, notification: name) }
        }, &created)
        guard status == .success, let created else { return }
        let context = UnsafeMutableRawPointer(bitPattern: Int(processIdentifier))
        let results = Self.notifications.map { AXObserverAddNotification(created, element, $0 as CFString, context) }
        guard !results.contains(.cannotComplete) else { return }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(created), .commonModes)
        observer = created
    }
}

@MainActor
final class WindowRegistry {
    private struct Record {
        let processIdentifier: pid_t
        var element: AXUIElement
        var title: String
        var isMinimized: Bool
        var isListed: Bool
        var hasControls: Bool
    }

    static weak var current: WindowRegistry?
    var onUpdate: (() -> Void)?
    private(set) var isRunning = false
    private var applications: [pid_t: AccessibilityApplication] = [:]
    private var running: [pid_t: NSRunningApplication] = [:]
    private var records: [CGWindowID: Record] = [:]
    private var recency = RecencyTracker<CGWindowID>()
    private var observations: [NSObjectProtocol] = []
    private var applicationsObservation: NSKeyValueObservation?
    private var refreshPending = false

    init() { Self.current = self }

    func start() {
        guard !isRunning, AXIsProcessTrusted() else { return }
        isRunning = true
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.4)
        let center = NSWorkspace.shared.notificationCenter
        observations.append(center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] notification in
            guard let application = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            MainActor.assumeIsolated {
                self?.updateApplications()
                self?.noteFocus(in: application.processIdentifier)
            }
        })
        observations.append(center.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        })
        applicationsObservation = NSWorkspace.shared.observe(\.runningApplications) { [weak self] _, _ in
            DispatchQueue.main.async { self?.synchronizeApplications() }
        }
        for window in ServerWindow.list(onScreenOnly: true).reversed() { recency.touch(window.identifier) }
        synchronizeApplications()
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        observations.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        observations.removeAll()
        applicationsObservation = nil
        applications.removeAll()
        records.removeAll()
    }

    func accessibilityChanged(_ processIdentifier: pid_t, notification: String) {
        if notification == kAXFocusedWindowChangedNotification || notification == kAXMainWindowChangedNotification {
            noteFocus(in: processIdentifier)
        } else {
            refresh()
        }
    }

    func refresh() {
        guard isRunning, !refreshPending else { return }
        refreshPending = true
        updateApplications()
        let known = Set(records.keys)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let windows = ServerWindow.list(onScreenOnly: false)
            let currentSpaces = ServerWindow.currentSpaces()
            var missing: [pid_t: Set<CGWindowID>] = [:]
            for window in windows where !window.isOnScreen && !known.contains(window.identifier) {
                let spaces = ServerWindow.spaces(of: window.identifier)
                if !spaces.isEmpty, spaces.isDisjoint(with: currentSpaces) { missing[window.processIdentifier, default: []].insert(window.identifier) }
            }
            let alive = Set(windows.map(\.identifier))
            DispatchQueue.main.async {
                guard let self else { return }
                self.refreshPending = false
                self.records = self.records.filter { alive.contains($0.key) }
                self.recency.retain(alive)
                for application in self.applications.values { self.scan(application, missing: missing[application.processIdentifier] ?? []) }
            }
        }
    }

    func windows(sameApplicationOnly: Bool) -> (windows: [SwitchableWindow], startsOnCurrent: Bool) {
        let onScreen = ServerWindow.list(onScreenOnly: true)
        let frontmost = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let ownProcess = ProcessInfo.processInfo.processIdentifier
        let server: [ServerWindow]
        let identifiers: [CGWindowID]
        if isRunning {
            server = ServerWindow.list(onScreenOnly: false).filter { records[$0.identifier] != nil }
            var currentSpaces: Set<UInt64>?
            let candidates = server.map { window -> WindowCandidate in
                let isListed = records[window.identifier]!.isListed
                let needsSpaces = !window.isOnScreen && !isListed
                if needsSpaces, currentSpaces == nil { currentSpaces = ServerWindow.currentSpaces() }
                return WindowCandidate(
                    identifier: window.identifier, processIdentifier: window.processIdentifier, frame: window.frame,
                    isOnScreen: window.isOnScreen, isListed: isListed,
                    spaces: needsSpaces ? ServerWindow.spaces(of: window.identifier) : [],
                    title: records[window.identifier]!.title, hasControls: records[window.identifier]!.hasControls
                )
            }
            identifiers = WindowVisibility.switchable(candidates, currentSpaces: currentSpaces ?? [])
        } else {
            server = onScreen.filter { $0.processIdentifier != ownProcess }
            identifiers = server.map(\.identifier)
        }

        let byIdentifier = Dictionary(server.map { ($0.identifier, $0) }, uniquingKeysWith: { first, _ in first })
        let available = Set(identifiers)
        let current = onScreen.first { $0.processIdentifier == frontmost && available.contains($0.identifier) }?.identifier
        if let current { recency.touch(current) }
        let stacking = Dictionary(onScreen.enumerated().map { ($0.element.identifier, $0.offset) }, uniquingKeysWith: { first, _ in first })
        let ordered = recency.ordered(identifiers, stacking: stacking)
        let result = ordered.compactMap { identifier -> SwitchableWindow? in
            guard let window = byIdentifier[identifier] else { return nil }
            if sameApplicationOnly, window.processIdentifier != frontmost { return nil }
            let application = running[window.processIdentifier] ?? NSRunningApplication(processIdentifier: window.processIdentifier)
            running[window.processIdentifier] = application
            let name = application?.localizedName ?? window.ownerName
            let title = records[identifier]?.title ?? window.title ?? ""
            return SwitchableWindow(
                identifier: identifier, processIdentifier: window.processIdentifier, applicationName: name, icon: application?.icon,
                title: title.isEmpty ? name : title, isMinimized: records[identifier]?.isMinimized ?? false, frame: window.frame
            )
        }
        return (result, current != nil && result.first?.identifier == current)
    }

    func title(of identifier: CGWindowID) -> String? { records[identifier]?.title }

    func isClosed(_ window: SwitchableWindow) -> Bool {
        guard isRunning else { return false }
        guard let record = records[window.identifier] else { return true }
        return !record.isListed && !ServerWindow.spaces(of: window.identifier).isDisjoint(with: ServerWindow.currentSpaces())
    }

    func focus(_ window: SwitchableWindow) {
        recency.touch(window.identifier)
        let application = running[window.processIdentifier]
        if application?.isHidden == true { application?.unhide() }
        guard let record = records[window.identifier], let accessible = applications[window.processIdentifier] else {
            application?.activate()
            return
        }
        accessible.focus(record.element, identifier: window.identifier, isMinimized: record.isMinimized)
    }

    func close(_ window: SwitchableWindow) -> Bool {
        guard let record = records[window.identifier], let application = applications[window.processIdentifier] else { return false }
        application.queue.async {
            var button: CFTypeRef?
            guard AXUIElementCopyAttributeValue(record.element, kAXCloseButtonAttribute as CFString, &button) == .success, let button else { return }
            AXUIElementPerformAction(button as! AXUIElement, kAXPressAction as CFString)
        }
        return true
    }

    private func synchronizeApplications() {
        guard isRunning else { return }
        updateApplications()
        refresh()
    }

    private func updateApplications() {
        let regular = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && $0.processIdentifier > 0 }
        let identifiers = Set(regular.map(\.processIdentifier))
        applications = applications.filter { identifiers.contains($0.key) }
        running = Dictionary(regular.map { ($0.processIdentifier, $0) }, uniquingKeysWith: { first, _ in first })
        records = records.filter { identifiers.contains($0.value.processIdentifier) }
        for application in regular where applications[application.processIdentifier] == nil && application.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            let accessible = AccessibilityApplication(processIdentifier: application.processIdentifier)
            applications[application.processIdentifier] = accessible
            scan(accessible, missing: [], retries: 5)
        }
    }

    private func scan(_ application: AccessibilityApplication, missing: Set<CGWindowID>, retries: Int = 0) {
        application.queue.async { [weak self] in
            let result = application.scan(missing: missing)
            DispatchQueue.main.async {
                guard let self, self.applications[application.processIdentifier] === application else { return }
                guard let result else {
                    if retries > 0 {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4 * Double(6 - retries)) { [weak self] in
                            self?.scan(application, missing: missing, retries: retries - 1)
                        }
                    }
                    return
                }
                self.merge(result, from: application.processIdentifier)
            }
        }
    }

    private func merge(_ scan: AccessibilityApplication.Scan, from processIdentifier: pid_t) {
        let listed = Set(scan.listed.map(\.identifier))
        for (identifier, record) in records where record.processIdentifier == processIdentifier && !listed.contains(identifier) {
            records[identifier]?.isListed = false
        }
        for (snapshots, isListed) in [(scan.listed, true), (scan.recovered, false)] {
            for snapshot in snapshots {
                records[snapshot.identifier] = Record(
                    processIdentifier: processIdentifier, element: snapshot.element, title: snapshot.title,
                    isMinimized: snapshot.isMinimized, isListed: isListed, hasControls: snapshot.hasControls
                )
            }
        }
        onUpdate?()
    }

    private func noteFocus(in processIdentifier: pid_t) {
        guard let application = applications[processIdentifier] else { return }
        let stamp = recency.nextStamp()
        application.queue.async { [weak self] in
            guard let identifier = application.focusedWindow() else { return }
            DispatchQueue.main.async {
                guard let self, NSWorkspace.shared.frontmostApplication?.processIdentifier == processIdentifier else { return }
                self.recency.touch(identifier, stamp: stamp)
                if self.records[identifier] == nil { self.refresh() }
            }
        }
    }
}
