import AppKit
import Carbon.HIToolbox
import CryptoKit
import ImageIO
import Security
import TrioCore
import UniformTypeIdentifiers

/// The pasteboard is only touched on the main thread. Converting and checking what was read happens on `queue`.
@MainActor
final class PasteboardMonitor {
    struct Configuration {
        var isEnabled = false
        var filtersSecrets = true
        var excluded: Set<String> = []
        var recordsRemote = false
    }

    private struct Activation {
        let bundleIdentifier: String
        var endedAt: UInt64?
    }

    nonisolated static let maximumEntryBytes = 20 << 20
    private static let interval: UInt64 = 250_000_000
    private let board: NSPasteboard
    private let queue = DispatchQueue(label: "local.trio.pasteboard", qos: .utility)
    private let deliver: @MainActor (ClipboardEntry) -> Void
    private var configuration = Configuration()
    private var activations: [Activation] = []
    private var timer: DispatchSourceTimer?
    private var changeCount: Int
    private var pendingCount: Int?
    private var changeSeenFrom: UInt64 = 0
    private var lastPoll = DispatchTime.now().uptimeNanoseconds

    init(board: NSPasteboard = .general, deliver: @escaping @MainActor (ClipboardEntry) -> Void) {
        self.board = board
        self.deliver = deliver
        changeCount = board.changeCount
    }

    func start() {
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now(), repeating: .nanoseconds(Int(Self.interval)), leeway: .milliseconds(40))
        timer.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.poll() } }
        timer.resume()
        self.timer = timer
    }

    func configure(_ configuration: Configuration) { self.configuration = configuration }

    func applicationActivated(_ bundleIdentifier: String?) {
        let now = DispatchTime.now().uptimeNanoseconds
        for index in activations.indices where activations[index].endedAt == nil { activations[index].endedAt = now }
        // Whoever was in front since the last poll may own the next change, however long ago that poll was.
        activations.removeAll { ($0.endedAt ?? now) + 10_000_000_000 < min(now, lastPoll) }
        activations.append(Activation(bundleIdentifier: bundleIdentifier ?? "", endedAt: nil))
    }

    private func poll() {
        let now = DispatchTime.now().uptimeNanoseconds
        let previousPoll = lastPoll
        lastPoll = now
        let current = board.changeCount
        guard current != changeCount else { return }
        guard pendingCount == current else {
            pendingCount = current
            changeSeenFrom = previousPoll
            return
        }
        changeCount = current
        pendingCount = nil
        let since = changeSeenFrom > Self.interval ? changeSeenFrom - Self.interval : 0
        let recent = activations.filter { ($0.endedAt ?? now) >= since }.map(\.bundleIdentifier)
        let declared = board.string(forType: NSPasteboard.PasteboardType("org.nspasteboard.source")).map { [$0] } ?? []
        guard configuration.isEnabled,
              !(recent + declared).contains(where: { ClipboardPolicy.isExcluded($0, by: configuration.excluded) }) else { return }
        if !configuration.recordsRemote, board.types?.contains(NSPasteboard.PasteboardType("com.apple.is-remote-clipboard")) == true { return }
        guard let contents = autoreleasepool(invoking: readItems) else { return }
        guard board.changeCount == current, !ClipboardPolicy.isConcealed(types: (board.types ?? []).map(\.rawValue)) else { return }
        let source = NSWorkspace.shared.frontmostApplication?.localizedName
        let filtersSecrets = configuration.filtersSecrets
        queue.async { [deliver] in
            autoreleasepool {
                guard let items = Self.storable(contents), !filtersSecrets || !ClipboardPolicy.containsSecret(items),
                      let entry = ClipboardEntry(items: items, sourceName: source) else { return }
                DispatchQueue.main.async { deliver(entry) }
            }
        }
    }

    private func readItems() -> [[(type: String, data: Data)]]? {
        let announced = (board.types ?? []).map(\.rawValue)
        guard !announced.contains(ClipboardPolicy.ownMarkerType), !ClipboardPolicy.isConcealed(types: announced) else { return nil }
        guard let items = board.pasteboardItems, items.count <= 500 else { return nil }
        guard !items.contains(where: { ClipboardPolicy.isConcealed(types: $0.types.map(\.rawValue)) }) else { return nil }
        return items.map { item in
            Self.wantedTypes(item.types.map(\.rawValue)).compactMap { type in
                item.data(forType: NSPasteboard.PasteboardType(type)).map { (type, $0) }
            }
        }
    }

    /// An image that does not fit is left out when there is text to keep. Anything else over the limit drops the entry.
    nonisolated private static func storable(_ contents: [[(type: String, data: Data)]]) -> [[String: Data]]? {
        var remaining = maximumEntryBytes
        var result: [[String: Data]] = []
        for item in contents {
            var stored: [String: Data] = [:]
            for (type, original) in item {
                let png = type == "public.tiff" ? pngData(original) : nil
                let data = png ?? original
                guard data.count <= remaining else {
                    let text = stored["public.utf8-plain-text"].map { String(decoding: $0, as: UTF8.self) } ?? ""
                    if type == "public.png" || type == "public.tiff", !text.allSatisfy(\.isWhitespace) { continue }
                    return nil
                }
                remaining -= data.count
                stored[png == nil ? type : "public.png"] = data
            }
            result.append(stored)
        }
        return result
    }

    nonisolated private static func pngData(_ tiff: Data) -> Data? {
        let output = NSMutableData()
        guard let source = CGImageSourceCreateWithData(tiff as CFData, nil),
              let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImageFromSource(destination, source, CGImageSourceGetPrimaryImageIndex(source), nil)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }

    static func wantedTypes(_ available: [String]) -> [String] {
        if available.contains("public.file-url") { return ["public.file-url"] }
        var wanted = ClipboardPolicy.storableTypes.filter(available.contains)
        if wanted.contains("public.png") { wanted.removeAll { $0 == "public.tiff" } }
        return wanted
    }
}

enum PinVault {
    private static let service = "local.trio.app.pins"
    private static let queue = DispatchQueue(label: "local.trio.vault", qos: .utility)
    private static var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Trio", isDirectory: true)
    }
    private static var file: URL { directory.appendingPathComponent("pins.sealed") }

    static func load(_ completion: @escaping @MainActor ([ClipboardEntry]?) -> Void) {
        queue.async {
            guard FileManager.default.fileExists(atPath: file.path) else { return DispatchQueue.main.async { completion([]) } }
            let entries = existingKey().flatMap { key in (try? Data(contentsOf: file)).flatMap { try? SealedArchive.open($0, key: key) } }
            DispatchQueue.main.async { completion(entries) }
        }
    }

    static func save(_ entries: [ClipboardEntry], completion: @escaping @MainActor (Bool) -> Void) {
        queue.async {
            do {
                if entries.isEmpty {
                    if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
                    return DispatchQueue.main.async { completion(true) }
                }
                guard let key = existingKey() ?? createKey() else { throw CocoaError(.fileWriteNoPermission) }
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                try SealedArchive.seal(entries, key: key).write(to: file, options: .atomic)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                var location = file
                try location.setResourceValues(values)
                DispatchQueue.main.async { completion(true) }
            } catch {
                Log.general.error("Pinned clipboard could not be saved")
                DispatchQueue.main.async { completion(false) }
            }
        }
    }

    static func destroy(completion: @escaping @MainActor (Bool) -> Void) {
        queue.async {
            let status = SecItemDelete(query as CFDictionary)
            try? FileManager.default.removeItem(at: file)
            let isGone = !FileManager.default.fileExists(atPath: file.path) && (status == errSecSuccess || status == errSecItemNotFound)
            DispatchQueue.main.async { completion(isGone) }
        }
    }

    private static var query: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: "encryption-key"]
    }

    private static func existingKey() -> SymmetricKey? {
        var request = query
        request[kSecReturnData] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess, let data = result as? Data, data.count == 32 else { return nil }
        return SymmetricKey(data: data)
    }

    private static func createKey() -> SymmetricKey? {
        let key = SymmetricKey(size: .bits256)
        var attributes = query
        attributes[kSecValueData] = key.withUnsafeBytes { Data($0) }
        attributes[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess ? key : nil
    }
}

@MainActor
final class ClipboardService {
    private(set) var history = ClipboardHistory()
    var onChange: (() -> Void)?
    private let preferences: Preferences
    private let isIsolated: Bool
    private var monitor: PasteboardMonitor!
    private var savedPins: [UUID] = []
    private var isVaultReady = false
    private var isSaving = false
    private var hasReportedFailure = false
    var onVaultFailure: ((String) -> Void)?
    private var expiryTimer: Timer?

    var isRecording: Bool { isIsolated && preferences.recordsClipboard }

    init(preferences: Preferences, isIsolated: Bool) {
        self.preferences = preferences
        self.isIsolated = isIsolated
        monitor = PasteboardMonitor { [weak self] entry in self?.accept(entry) }
        monitor.applicationActivated(NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [monitor] notification in
            let application = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let identifier = application?.bundleIdentifier
            MainActor.assumeIsolated { monitor?.applicationActivated(identifier) }
        }
        applyPreferences()
        if preferences.persistsPins {
            PinVault.load { [weak self] entries in
                guard let self else { return }
                guard let entries else {
                    self.onVaultFailure?("无法解密已保存的固定项目。原文件已保留，本次不会写入新的固定项目。")
                    return
                }
                self.history.restore(entries)
                self.savedPins = entries.map(\.id)
                self.isVaultReady = true
                self.onChange?()
            }
        }
        expiryTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.mutate { $0.enforceLimits(now: Date()) } }
        }
        monitor.start()
    }

    func applyPreferences() {
        monitor.configure(.init(
            isEnabled: isRecording,
            filtersSecrets: preferences.filtersSecrets,
            excluded: ClipboardPolicy.defaultExcludedApplications.union(preferences.excludedApplications),
            recordsRemote: preferences.recordsRemote
        ))
        history.lifetime = TimeInterval(preferences.lifetimeHours) * 3600
        mutate { $0.enforceLimits(now: Date()) }
    }

    func persistenceChanged() {
        if preferences.persistsPins {
            savedPins = []
            isVaultReady = true
            persistPins()
        } else {
            isVaultReady = false
            savedPins = []
            PinVault.destroy { [weak self] isGone in
                if !isGone { self?.onVaultFailure?("无法删除磁盘上的固定项目。") }
            }
        }
    }

    func remove(_ identifier: UUID) { mutate { $0.remove(identifier) } }
    func togglePin(_ identifier: UUID) { mutate { $0.togglePin(identifier) } }
    func clear(includingPinned: Bool = false) { mutate { $0.clear(includingPinned: includingPinned) } }

    func write(_ entry: ClipboardEntry, plainTextOnly: Bool) {
        let board = NSPasteboard.general
        board.prepareForNewContents(with: .currentHostOnly)
        let items = entry.items.map { stored -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for (type, data) in stored where !plainTextOnly || entry.kind != .text || type == "public.utf8-plain-text" {
                item.setData(data, forType: NSPasteboard.PasteboardType(type))
            }
            return item
        }
        items.first?.setData(Data(), forType: NSPasteboard.PasteboardType(ClipboardPolicy.ownMarkerType))
        board.writeObjects(items)
        var used = entry
        used.createdAt = Date()
        mutate { $0.insert(used) }
    }

    func accept(_ entry: ClipboardEntry) {
        guard isRecording else { return }
        mutate { $0.insert(entry) }
    }

    private func mutate(_ change: (inout ClipboardHistory) -> Void) {
        change(&history)
        persistPins()
        onChange?()
    }

    private func persistPins() {
        guard preferences.persistsPins, isVaultReady, !isSaving else { return }
        let pinned = history.entries.filter(\.isPinned)
        let identifiers = pinned.map(\.id)
        guard identifiers != savedPins else { return }
        isSaving = true
        PinVault.save(pinned) { [weak self] succeeded in
            guard let self else { return }
            self.isSaving = false
            guard succeeded else {
                if !self.hasReportedFailure { self.onVaultFailure?("固定项目的改动没有写入磁盘，稍后会自动重试。") }
                self.hasReportedFailure = true
                return
            }
            self.hasReportedFailure = false
            self.savedPins = identifiers
            self.persistPins()
        }
    }
}

enum PasteCommand {
    @MainActor
    static func send(to processIdentifier: pid_t) {
        guard AXIsProcessTrusted() else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) {
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == processIdentifier else { return }
            let keyCode = KeyboardLayout.keyCode(for: "v", modifiers: UInt32(cmdKey >> 8)) ?? CGKeyCode(kVK_ANSI_V)
            let source = CGEventSource(stateID: .privateState)
            for isDown in [true, false] {
                let event = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: isDown)
                event?.flags = .maskCommand
                event?.post(tap: .cgSessionEventTap)
            }
        }
    }
}
