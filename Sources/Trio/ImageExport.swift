import AppKit
import ImageIO
import UniformTypeIdentifiers

enum ImageExport {
    static func timestamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return formatter.string(from: Date())
    }

    static func png(_ image: CGImage, scale: CGFloat) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        let properties = [kCGImagePropertyDPIWidth: 72 * scale, kCGImagePropertyDPIHeight: 72 * scale] as CFDictionary
        CGImageDestinationAddImage(destination, image, properties)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    @MainActor
    static func copy(_ image: CGImage, scale: CGFloat) {
        write(png(image, scale: scale))
    }

    @MainActor
    static func copyInBackground(_ image: CGImage, scale: CGFloat) {
        DispatchQueue.global(qos: .userInitiated).async {
            let data = png(image, scale: scale)
            DispatchQueue.main.async { write(data) }
        }
    }

    @MainActor
    private static func write(_ data: Data?) {
        guard let data else { return NSSound.beep() }
        let board = NSPasteboard.general
        board.prepareForNewContents(with: .currentHostOnly)
        if !board.setData(data, forType: .png) { NSSound.beep() }
    }

    @MainActor
    static func save(_ image: CGImage, scale: CGFloat, completion: @escaping @MainActor (Bool) -> Void = { _ in }) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "截图 \(timestamp()).png"
        NSApp.activate()
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return completion(false) }
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    guard let data = png(image, scale: scale) else { throw CocoaError(.fileWriteUnknown) }
                    try data.write(to: url, options: .atomic)
                    DispatchQueue.main.async { completion(true) }
                } catch {
                    DispatchQueue.main.async {
                        NSApp.presentError(error)
                        completion(false)
                    }
                }
            }
        }
    }
}
