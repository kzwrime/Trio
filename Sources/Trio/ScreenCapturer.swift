import AppKit
import ScreenCaptureKit
import TrioCore

struct DisplayCapture {
    let screen: NSScreen
    let image: CGImage
    let scale: CGFloat
}

@MainActor
final class ScreenCapturer {
    enum Failure: LocalizedError {
        case unauthorized, noDisplay
        var errorDescription: String? {
            switch self {
            case .unauthorized: "需要“屏幕与系统音频录制”权限。"
            case .noDisplay: "没有找到可截取的显示器。"
            }
        }
    }

    static var isAuthorized: Bool { CGPreflightScreenCaptureAccess() }
    private var displays: [CGDirectDisplayID: SCDisplay] = [:]
    /// Windows of our own that must not appear in still captures, such as the recording controls.
    var hiddenWindows: () -> Set<CGWindowID> = { [] }

    func warm() {
        guard Self.isAuthorized else { return }
        Task { try? await loadDisplays() }
    }

    func invalidate() {
        displays.removeAll()
        warm()
    }

    func captureDisplays() async throws -> [DisplayCapture] {
        guard Self.isAuthorized else { throw Failure.unauthorized }
        let screens = NSScreen.screens
        if screens.contains(where: { displays[$0.displayID] == nil }) { try await loadDisplays() }
        let hidden = hiddenWindows()
        if !hidden.isEmpty {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            return try await capture(screens, excluding: content.windows.filter { hidden.contains($0.windowID) })
        }
        do {
            return try await capture(screens)
        } catch {
            try await loadDisplays()
            return try await capture(screens)
        }
    }

    func thumbnails(for identifiers: [CGWindowID], maximumPixels: CGSize, deliver: @escaping @MainActor (CGWindowID, CGImage) -> Void) async {
        guard Self.isAuthorized, let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false) else { return }
        let windows = Dictionary(content.windows.map { ($0.windowID, $0) }, uniquingKeysWith: { first, _ in first })
        await withTaskGroup(of: (CGWindowID, CGImage?).self) { group in
            for identifier in identifiers {
                guard let window = windows[identifier], window.frame.width > 1, window.frame.height > 1 else { continue }
                let factor = min(maximumPixels.width / window.frame.width, maximumPixels.height / window.frame.height, 2)
                let configuration = SCStreamConfiguration()
                configuration.width = max(1, Int(window.frame.width * factor))
                configuration.height = max(1, Int(window.frame.height * factor))
                configuration.showsCursor = false
                configuration.ignoreShadowsSingleWindow = true
                let filter = SCContentFilter(desktopIndependentWindow: window)
                group.addTask { (identifier, try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)) }
            }
            for await (identifier, image) in group {
                if Task.isCancelled { return }
                if let image { deliver(identifier, image) }
            }
        }
    }

    func region(_ rect: CGRect, on screen: NSScreen, excluding excluded: Set<CGWindowID>) async throws -> @Sendable () async throws -> CGImage {
        guard Self.isAuthorized else { throw Failure.unauthorized }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == screen.displayID }) else { throw Failure.noDisplay }
        let filter = SCContentFilter(display: display, excludingWindows: content.windows.filter { excluded.contains($0.windowID) })
        let scale = screen.backingScaleFactor
        let configuration = SCStreamConfiguration()
        configuration.sourceRect = CGRect(x: rect.minX - screen.frame.minX, y: screen.frame.maxY - rect.maxY, width: rect.width, height: rect.height)
        configuration.width = Int((rect.width * scale).rounded())
        configuration.height = Int((rect.height * scale).rounded())
        configuration.showsCursor = false
        configuration.captureResolution = .best
        configuration.colorSpaceName = screen.canRepresent(.p3) ? CGColorSpace.displayP3 : CGColorSpace.sRGB
        return { try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration) }
    }

    private func loadDisplays() async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        displays = Dictionary(content.displays.map { ($0.displayID, $0) }, uniquingKeysWith: { first, _ in first })
    }

    func recording(_ rect: CGRect, on screen: NSScreen, excluding excluded: Set<CGWindowID>, plan: RecordingPlan, recordsAudio: Bool) async throws -> (SCContentFilter, SCStreamConfiguration) {
        let filter = try await filter(for: screen, excluding: excluded)
        let configuration = SCStreamConfiguration()
        configuration.sourceRect = CGRect(x: rect.minX - screen.frame.minX, y: screen.frame.maxY - rect.maxY, width: rect.width, height: rect.height)
        configuration.width = plan.width
        configuration.height = plan.height
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(RecordingPlan.framesPerSecond))
        configuration.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        configuration.colorSpaceName = CGColorSpace.sRGB
        configuration.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2
        configuration.showsCursor = true
        configuration.queueDepth = 6
        if recordsAudio {
            configuration.capturesAudio = true
            configuration.excludesCurrentProcessAudio = true
            configuration.sampleRate = 48_000
            configuration.channelCount = 2
        }
        return (filter, configuration)
    }

    func filter(for screen: NSScreen, excluding excluded: Set<CGWindowID>) async throws -> SCContentFilter {
        guard Self.isAuthorized else { throw Failure.unauthorized }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == screen.displayID }) else { throw Failure.noDisplay }
        return SCContentFilter(display: display, excludingWindows: content.windows.filter { excluded.contains($0.windowID) })
    }

    private func capture(_ screens: [NSScreen], excluding excluded: [SCWindow] = []) async throws -> [DisplayCapture] {
        try await withThrowingTaskGroup(of: (Int, CGImage).self) { group in
            for (index, screen) in screens.enumerated() {
                guard let display = displays[screen.displayID] else { continue }
                let configuration = SCStreamConfiguration()
                configuration.width = Int(screen.frame.width * screen.backingScaleFactor)
                configuration.height = Int(screen.frame.height * screen.backingScaleFactor)
                configuration.showsCursor = false
                configuration.captureResolution = .best
                configuration.colorSpaceName = screen.canRepresent(.p3) ? CGColorSpace.displayP3 : CGColorSpace.sRGB
                let filter = SCContentFilter(display: display, excludingWindows: excluded)
                group.addTask { (index, try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)) }
            }
            var results: [DisplayCapture] = []
            for try await (index, image) in group {
                results.append(DisplayCapture(screen: screens[index], image: image, scale: CGFloat(image.width) / screens[index].frame.width))
            }
            guard !results.isEmpty else { throw Failure.noDisplay }
            return results
        }
    }
}
