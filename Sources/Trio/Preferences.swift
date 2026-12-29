import Foundation
import TrioCore

@MainActor
final class Preferences: ObservableObject {
    private let defaults = UserDefaults.standard
    var onShortcutsChange: (() -> Void)?
    var onClipboardChange: (() -> Void)?

    @Published var shortcuts: [HotKeyAction: Shortcut] {
        didSet {
            defaults.set(try? JSONEncoder().encode(shortcuts), forKey: "shortcuts")
            onShortcutsChange?()
        }
    }
    @Published var switcherStyle: SwitcherStyle { didSet { defaults.set(switcherStyle.rawValue, forKey: "switcherStyle") } }
    @Published var parksOnDoubleTap: Bool { didSet { defaults.set(parksOnDoubleTap, forKey: "parksOnDoubleTap") } }
    @Published var peeksWindows: Bool { didSet { defaults.set(peeksWindows, forKey: "peeksWindows") } }
    @Published var peekDelay: Double {
        didSet {
            let rounded = Self.roundedPeekDelay(peekDelay)
            guard rounded == peekDelay else { peekDelay = rounded; return }
            defaults.set(peekDelay, forKey: "peekDelay")
        }
    }
    @Published var nextPeekDelay: Double {
        didSet {
            let rounded = Self.roundedPeekDelay(nextPeekDelay)
            guard rounded == nextPeekDelay else { nextPeekDelay = rounded; return }
            defaults.set(nextPeekDelay, forKey: "nextPeekDelay")
        }
    }
    @Published var captureDelay: Int { didSet { defaults.set(captureDelay, forKey: "captureDelay") } }
    @Published var scrollsAutomatically: Bool { didSet { defaults.set(scrollsAutomatically, forKey: "scrollsAutomatically") } }
    @Published var recordingQuality: RecordingPlan.Quality { didSet { defaults.set(recordingQuality.rawValue, forKey: "recordingQuality") } }
    @Published var recordsAudio: Bool { didSet { defaults.set(recordsAudio, forKey: "recordsAudio") } }
    @Published var recordsClipboard: Bool { didSet { store(recordsClipboard, "recordsClipboard") } }
    @Published var filtersSecrets: Bool { didSet { store(filtersSecrets, "filtersSecrets") } }
    @Published var recordsRemote: Bool { didSet { store(recordsRemote, "recordsRemote") } }
    @Published var clearsOnLock: Bool { didSet { store(clearsOnLock, "clearsOnLock") } }
    @Published var persistsPins: Bool { didSet { store(persistsPins, "persistsPins") } }
    @Published var lifetimeHours: Int { didSet { store(lifetimeHours, "lifetimeHours") } }
    @Published var excludedApplications: [String] { didSet { store(excludedApplications, "excludedApplications") } }

    init() {
        defaults.register(defaults: ["recordsClipboard": true, "filtersSecrets": true, "lifetimeHours": 8, "parksOnDoubleTap": false, "peeksWindows": true, "peekDelay": 0.4, "nextPeekDelay": 0.2, "captureDelay": 3, "scrollsAutomatically": true])
        let saved = defaults.data(forKey: "shortcuts").flatMap { try? JSONDecoder().decode([HotKeyAction: Shortcut].self, from: $0) } ?? [:]
        shortcuts = HotKeyAction.merged(saved)
        switcherStyle = defaults.string(forKey: "switcherStyle").flatMap(SwitcherStyle.init) ?? .thumbnails
        parksOnDoubleTap = defaults.bool(forKey: "parksOnDoubleTap")
        peeksWindows = defaults.bool(forKey: "peeksWindows")
        peekDelay = Self.roundedPeekDelay(defaults.double(forKey: "peekDelay"))
        nextPeekDelay = Self.roundedPeekDelay(defaults.double(forKey: "nextPeekDelay"))
        captureDelay = min(max(defaults.integer(forKey: "captureDelay"), 1), 30)
        scrollsAutomatically = defaults.bool(forKey: "scrollsAutomatically")
        recordingQuality = defaults.string(forKey: "recordingQuality").flatMap(RecordingPlan.Quality.init) ?? .balanced
        recordsAudio = defaults.bool(forKey: "recordsAudio")
        recordsClipboard = defaults.bool(forKey: "recordsClipboard")
        filtersSecrets = defaults.bool(forKey: "filtersSecrets")
        recordsRemote = defaults.bool(forKey: "recordsRemote")
        clearsOnLock = defaults.bool(forKey: "clearsOnLock")
        persistsPins = defaults.bool(forKey: "persistsPins")
        lifetimeHours = defaults.integer(forKey: "lifetimeHours")
        excludedApplications = defaults.stringArray(forKey: "excludedApplications") ?? []
    }

    static let peekDelays = 0.1...10
    private static func roundedPeekDelay(_ seconds: Double) -> Double {
        min(max((seconds * 10).rounded() / 10, peekDelays.lowerBound), peekDelays.upperBound)
    }

    private func store(_ value: Any, _ key: String) {
        defaults.set(value, forKey: key)
        onClipboardChange?()
    }
}
