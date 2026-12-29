import AppKit
import TrioCore

/// Shows a translucent picture of a window where it really is, without raising or focusing it.
@MainActor
final class WindowPeek {
    private static let opacity: CGFloat = 0.88
    private let capturer: ScreenCapturer
    private let panel = OverlayPanel(level: .floating, shadow: true)
    private let picture = NSView()
    private var task: Task<Void, Never>?
    private(set) var isVisible = false

    init(capturer: ScreenCapturer) {
        self.capturer = capturer
        picture.wantsLayer = true
        picture.layer?.contentsGravity = .resize
        picture.layer?.cornerRadius = 12
        picture.layer?.cornerCurve = .continuous
        picture.layer?.masksToBounds = true
        panel.contentView = picture
        panel.ignoresMouseEvents = true
        panel.sharingType = .none
    }

    private static func frame(of identifier: CGWindowID) -> CGRect? {
        let windows = CGWindowListCopyWindowInfo([.optionIncludingWindow], identifier) as? [[CFString: Any]]
        return (windows?.first?[kCGWindowBounds] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) }
    }

    func show(_ window: SwitchableWindow, below switcher: NSWindow) {
        hide()
        guard let current = Self.frame(of: window.identifier) else { return }
        let frame = Geometry.flipped(current, primaryHeight: NSScreen.primaryHeight)
        guard NSScreen.screens.contains(where: { $0.frame.intersects(frame) }) else { return }
        task = Task { [weak self, capturer] in
            await capturer.thumbnails(for: [window.identifier], maximumPixels: CGSize(width: frame.width * 2, height: frame.height * 2)) { _, image in
                guard let self, !Task.isCancelled else { return }
                self.present(image, frame: frame, below: switcher)
            }
        }
    }

    func hide() {
        task?.cancel()
        task = nil
        guard isVisible else { return }
        isVisible = false
        panel.orderOut(nil)
        picture.layer?.contents = nil
    }

    private func present(_ image: CGImage, frame: CGRect, below switcher: NSWindow) {
        guard switcher.isVisible else { return }
        isVisible = true
        picture.layer?.contents = image
        panel.setFrame(frame, display: true)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        switcher.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.14
            panel.animator().alphaValue = Self.opacity
        }
    }
}
