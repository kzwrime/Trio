import AppKit
import CSystem

var coreLimit = rlimit(rlim_cur: 0, rlim_max: 0)
setrlimit(RLIMIT_CORE, &coreLimit)
let isIsolated = TrioEnterSandbox()

MainActor.assumeIsolated {
    let application = NSApplication.shared
    #if DEBUG
    if let mode = ProcessInfo.processInfo.environment["TRIO_HARNESS"] {
        let harness = Harness(mode: mode)
        application.delegate = harness
        application.setActivationPolicy(.accessory)
        withExtendedLifetime(harness) { application.run() }
    }
    #endif
    let delegate = AppDelegate(isIsolated: isIsolated)
    application.delegate = delegate
    application.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { application.run() }
}
