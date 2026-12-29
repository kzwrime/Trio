import CoreGraphics
import CryptoKit
import Foundation
import Testing
@testable import TrioCore

private func textEntry(_ text: String, at date: Date = Date()) -> ClipboardEntry {
    ClipboardEntry(items: [["public.utf8-plain-text": Data(text.utf8)]], sourceName: "Test", createdAt: date)!
}

@Suite struct WindowTests {
    @Test func recencyBeatsStackingAndStackingBreaksTies() {
        var tracker = RecencyTracker<UInt32>()
        tracker.touch(3)
        tracker.touch(1)
        #expect(tracker.ordered([1, 2, 3, 4], stacking: [4: 0, 2: 1]) == [1, 3, 4, 2])
    }

    @Test func lateResultCannotOverrideNewerFocus() {
        var tracker = RecencyTracker<UInt32>()
        let earlier = tracker.nextStamp()
        let later = tracker.nextStamp()
        tracker.touch(2, stamp: later)
        tracker.touch(1, stamp: earlier)
        #expect(tracker.ordered([1, 2], stacking: [:]) == [2, 1])
    }

    @Test func sameApplicationWindowsStaySeparateAndBackgroundTabsAreHidden() {
        let frame = CGRect(x: 0, y: 0, width: 800, height: 600)
        func candidate(_ identifier: UInt32, onScreen: Bool = false, listed: Bool = false, spaces: Set<UInt64>) -> WindowCandidate {
            WindowCandidate(identifier: identifier, processIdentifier: 7, frame: frame, isOnScreen: onScreen, isListed: listed, spaces: spaces)
        }
        let result = WindowVisibility.switchable([
            candidate(1, onScreen: true, listed: true, spaces: [1]),
            candidate(2, onScreen: true, listed: true, spaces: [1]),
            candidate(3, spaces: []),
            candidate(4, spaces: [1]),
            candidate(5, listed: true, spaces: [1]),
            candidate(6, spaces: [2]),
            candidate(7, spaces: [2]),
            candidate(8, spaces: [3]),
        ], currentSpaces: [1])
        #expect(result == [1, 2, 5, 6, 8])
    }

    @Test func watermarkOverlaysAreHidden() {
        let frame = CGRect(x: 73, y: 30, width: 1_847, height: 1_050)
        func candidate(_ identifier: UInt32, process: Int32 = 7, frame: CGRect, title: String, hasControls: Bool) -> WindowCandidate {
            WindowCandidate(identifier: identifier, processIdentifier: process, frame: frame, isOnScreen: true, isListed: true, spaces: [1], title: title, hasControls: hasControls)
        }
        let result = WindowVisibility.switchable([
            candidate(1, frame: frame.offsetBy(dx: 1, dy: 0), title: "overlay", hasControls: false),
            candidate(2, frame: frame, title: "飞书", hasControls: true),
            candidate(3, frame: .zero, title: "WatermarkWidget", hasControls: true),
            candidate(4, frame: CGRect(x: 200, y: 200, width: 400, height: 300), title: "borderless", hasControls: false),
            candidate(5, process: 8, frame: frame, title: "other application", hasControls: false),
            candidate(6, frame: frame, title: "second window", hasControls: true),
            candidate(7, frame: CGRect(x: 1_358, y: 62, width: 403, height: 84), title: "find in page", hasControls: false),
            candidate(8, process: 8, frame: CGRect(x: 1_358, y: 62, width: 403, height: 84), title: "small window of another application", hasControls: false),
        ], currentSpaces: [1])
        #expect(result == [2, 4, 5, 6, 8])
    }

    @Test func searchUnderstandsPinyinInitialsAndSeveralTerms() {
        let key = SearchKey(["产品周报 Q3", "飞书"])
        for query in ["", "飞书", "feishu", "fs", "FEI", "周报", "zhoubao", "q3 fs", "cpzb"] { #expect(key.matches(query), "\(query)") }
        for query in ["safari", "fs safari", "xyz"] { #expect(!key.matches(query), "\(query)") }
    }

    @Test func selectionWrapsAndSurvivesRemoval() {
        var selection = SwitcherSelection(count: 5, startsOnCurrent: true, reversed: false)
        #expect(selection.index == 1)
        selection.advance(by: -2)
        #expect(selection.index == 4)
        selection.remove(at: 4)
        #expect(selection.index == 3 && selection.count == 4)
        selection.remove(at: 0)
        #expect(selection.index == 2)
        #expect(SwitcherSelection(count: 1, startsOnCurrent: true, reversed: false).index == 0)
        #expect(SwitcherSelection(count: 3, startsOnCurrent: false, reversed: false).index == 0)
    }

    @Test func pointerGuardIgnoresHiddenPanelJitterAndSameTile() {
        var guardState = SwitcherPointerGuard()
        func select(_ index: Int, current: Int, at point: CGPoint) -> Bool {
            guardState.shouldSelect(index: index, current: current, pointer: point)
        }
        guardState.begin(at: CGPoint(x: 500, y: 500))
        #expect(!select(3, current: 1, at: CGPoint(x: 620, y: 500)))
        guardState.reveal(at: CGPoint(x: 620, y: 500))
        #expect(!select(3, current: 1, at: CGPoint(x: 628, y: 505)))
        #expect(select(3, current: 1, at: CGPoint(x: 640, y: 500)))
        #expect(!select(3, current: 3, at: CGPoint(x: 641, y: 500)))
        #expect(select(4, current: 3, at: CGPoint(x: 642, y: 540)))
        guardState.reset(at: CGPoint(x: 642, y: 540))
        #expect(!select(4, current: 2, at: CGPoint(x: 645, y: 542)))
        #expect(select(4, current: 2, at: CGPoint(x: 660, y: 540)))
    }
}

@Suite struct ClipboardTests {
    @Test(arguments: [
        "-----BEGIN OPENSSH PRIVATE KEY-----\nabc", "AKIAIOSFODNN7EXAMPLE", "4111 1111 1111 1111",
        "Tr0ub4dor&3x!", "password: Tr0ub4dor", "密码：hunter2024", "aws_secret_access_key = wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY", "token=ghp_abcdefghijklmnopqrstuvwxyz0123456789",
        "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0In0.abcDEF123",
        "密码：123456", "密码：hunter2024，请勿外传", "pwd=\"P@ssWord\"", "password = \"abc.def1\"", "api_key: 'a1b2c3d4e5f6a7b8'", "sk-proj-abcdefghij0123456789",
    ])
    func detectsSecrets(_ text: String) { #expect(ClipboardPolicy.looksSecret(text)) }

    @Test(arguments: [
        "你好，世界", "https://example.com/Path?A=1&b=2", "Someone1+tag@Example.com", "let value = items[0]",
        "13800138000", "WindowRegistry_v2", "忘记密码怎么办", "password reset instructions", "550e8400-e29b-41d4-a716-446655440000", "Hello World! 123",
        "let token = request.headers", "token: 100000 tokens", "密码：需要在设置里修改", "密码：8位以上", "密码：2024年修改过", "password: required", "let token = items1[index]",
        "const secret = process.env.SECRET_V2", "password: ${DB_PASSWORD_1}", "token = user1.accessToken", "sk-loading-spinner-container-large",
    ])
    func acceptsOrdinaryText(_ text: String) { #expect(!ClipboardPolicy.looksSecret(text)) }

    @Test func secretsInAnyRepresentationAreFound() {
        let token = "ghp_abcdefghijklmnopqrstuvwxyz0123456789"
        #expect(ClipboardPolicy.containsSecret([["public.utf8-plain-text": Data("click".utf8), "public.html": Data("<a href=\"https://x.test/?t=\(token)\">click</a>".utf8)]]))
        #expect(ClipboardPolicy.containsSecret([["public.html": Data(token.utf8), "public.png": Data([1, 2, 3])]]))
        #expect(ClipboardPolicy.containsSecret([["public.file-url": Data("file:///tmp/\(token)".utf8)]]))
        #expect(ClipboardPolicy.containsSecret([["public.utf8-plain-text": Data((String(repeating: "word ", count: 10_000) + token).utf8)]]))
        #expect(!ClipboardPolicy.containsSecret([["public.utf8-plain-text": Data("click".utf8), "public.html": Data("<b>click</b>".utf8)]]))
    }

    @Test func attributesOfAnOrdinaryPageAreNotSecrets() {
        func page(_ html: String) -> Bool { ClipboardPolicy.containsSecret([["public.utf8-plain-text": Data("click".utf8), "public.html": Data(html.utf8)]]) }
        #expect(!page("<div data-token=\"a1b2c3d4e5f6a7b8\"><a href=\"https://x.test/?token=a1b2c3d4e5f6a7b8\">click</a></div>"))
        #expect(!page("<style>a{width:100%}</style><script>var token = \"a1b2c3d4e5f6a7b8\"</script>click"))
        #expect(page("<p>password: <b>Tr0ub4dor</b></p>"))
    }

    @Test func passwordManagerSourcesAreRecognised() {
        #expect(ClipboardPolicy.isExcluded("com.apple.Passwords.MenuBarExtra", by: ClipboardPolicy.defaultExcludedApplications))
        #expect(ClipboardPolicy.isExcluded("com.bitwarden.desktop", by: ClipboardPolicy.defaultExcludedApplications))
        #expect(!ClipboardPolicy.isExcluded("com.apple.PasswordsLookalike", by: ClipboardPolicy.defaultExcludedApplications))
        #expect(!ClipboardPolicy.isExcluded("com.apple.TextEdit", by: ClipboardPolicy.defaultExcludedApplications))
    }

    @Test func concealedMarkersAreRejected() {
        #expect(ClipboardPolicy.isConcealed(types: ["public.utf8-plain-text", "org.nspasteboard.ConcealedType"]))
        #expect(!ClipboardPolicy.isConcealed(types: ["public.utf8-plain-text"]))
    }

    @Test func differentImagesUnderTheSameTextAreKeptApart() {
        func entry(_ image: UInt8?) -> ClipboardEntry {
            var item = ["public.utf8-plain-text": Data("caption".utf8)]
            if let image { item["public.png"] = Data([image]) }
            return ClipboardEntry(items: [item], sourceName: nil)!
        }
        var history = ClipboardHistory()
        for image in [1, 2, 1, nil] as [UInt8?] { history.insert(entry(image)) }
        #expect(history.entries.map(\.imageData) == [nil, Data([1]), Data([2])])
        #expect(history.entries.allSatisfy { $0.kind == .text })
        #expect(entry(nil).digest == textEntry("caption").digest)
    }

    @Test func duplicatesMoveToFrontAndKeepPin() {
        var history = ClipboardHistory()
        history.insert(textEntry("a"))
        history.togglePin(history.entries[0].id)
        history.insert(textEntry("b"))
        history.insert(textEntry("a"))
        #expect(history.entries.map(\.preview) == ["a", "b"])
        #expect(history.entries[0].isPinned)
    }

    @Test func limitsAndExpirySparePinnedEntries() {
        let start = Date(timeIntervalSince1970: 0)
        var history = ClipboardHistory(maximumCount: 2, maximumBytes: 1_000, lifetime: 60)
        history.insert(textEntry("pinned", at: start))
        history.togglePin(history.entries[0].id)
        for text in ["one", "two", "three"] { history.insert(textEntry(text, at: start)) }
        #expect(history.entries.map(\.preview) == ["three", "two", "pinned"])
        history.enforceLimits(now: start.addingTimeInterval(60))
        #expect(history.entries.map(\.preview) == ["pinned"])
        history.clear(includingPinned: true)
        #expect(history.entries.isEmpty)
    }

    @Test func searchCoversTextBeyondPreview() {
        var history = ClipboardHistory()
        history.insert(textEntry(String(repeating: "x ", count: 2_000) + "needle"))
        #expect(history.matching("NEEDLE").count == 1)
        #expect(history.matching("absent").isEmpty)
    }

    @Test func archiveRoundTripsAndRejectsTampering() throws {
        let key = SymmetricKey(size: .bits256)
        let entries = [textEntry("private words")]
        var sealed = try SealedArchive.seal(entries, key: key)
        #expect(sealed.range(of: Data("private words".utf8)) == nil)
        #expect(try SealedArchive.open(sealed, key: key) == entries)
        #expect(throws: (any Error).self) { try SealedArchive.open(sealed, key: SymmetricKey(size: .bits256)) }
        sealed[sealed.count / 2] ^= 1
        #expect(throws: (any Error).self) { try SealedArchive.open(sealed, key: key) }
    }
}

@Suite struct CaptureTests {
    private func checkerboard(width: Int, height: Int) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        for column in 0..<width {
            for row in 0..<height {
                let white: CGFloat = (column + row).isMultiple(of: 2) ? 1 : 0
                context.setFillColor(CGColor(srgbRed: white, green: white, blue: white, alpha: 1))
                context.fill(CGRect(x: column, y: row, width: 1, height: 1))
            }
        }
        return context.makeImage()!
    }

    private func pixel(_ image: CGImage, _ column: Int, _ row: Int) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 4)
        let context = CGContext(data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image.cropping(to: CGRect(x: column, y: row, width: 1, height: 1))!, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return bytes
    }

    @Test func retinaCropUsesPixelCoordinates() {
        #expect(Geometry.pixelCrop(CGRect(x: 10, y: 20, width: 30, height: 40), imageHeight: 200, scale: CGSize(width: 2, height: 2)) == CGRect(x: 20, y: 80, width: 60, height: 80))
    }

    @Test func screenIndexHandlesDisplayEdgesAndMultiMonitorSeams() {
        let top = CGRect(x: 0, y: 0, width: 1_920, height: 1_080)
        let bottom = CGRect(x: 0, y: -982, width: 1_512, height: 982)
        let frames = [top, bottom]
        #expect(Geometry.screenIndex(for: CGPoint(x: 960, y: 1_080), in: frames) == 0)
        #expect(Geometry.screenIndex(for: CGPoint(x: 1_920, y: 540), in: frames) == 0)
        #expect(Geometry.screenIndex(for: CGPoint(x: 1_920, y: 1_080), in: frames) == 0)
        #expect(Geometry.screenIndex(for: CGPoint(x: 1_700, y: 0), in: frames) == 0)
        #expect(Geometry.screenIndex(for: CGPoint(x: 500, y: 0), in: frames) == 1)
        #expect(Geometry.screenIndex(for: CGPoint(x: 1_512, y: -500), in: frames) == 1)
        #expect(Geometry.screenIndex(for: CGPoint(x: 500, y: -982), in: frames) == 1)
        #expect(Geometry.screenIndex(for: CGPoint(x: 1_925, y: 540), in: frames) == 0)
        #expect(Geometry.screenIndex(for: CGPoint(x: -4, y: -500), in: frames) == 1)
        #expect(Geometry.screenIndex(for: CGPoint(x: 10, y: 10), in: []) == nil)
    }

    @Test func handlesResizeAcrossOppositeEdge() {
        let result = ResizeHandle.left.resize(CGRect(x: 10, y: 10, width: 20, height: 20), to: CGPoint(x: 50, y: 0))
        #expect(result == CGRect(x: 30, y: 10, width: 20, height: 20))
    }

    private func bytes(_ image: CGImage) -> [UInt8] {
        var data = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = CGContext(data: &data, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return data
    }

    private func solid(width: Int, height: Int, level: CGFloat) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(srgbRed: level, green: level, blue: level, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()!
    }

    private static func redaction(_ area: Redaction.Area, _ fill: Redaction.Fill) -> Annotation.Shape {
        .redaction(Redaction(area: area, fill: fill, palette: PaletteSampler.fallback, seed: 7))
    }

    private static let redactions: [[Annotation.Shape]] = Redaction.Fill.allCases.flatMap { fill in
        [
            [redaction(.stroke([CGPoint(x: 12.3, y: 20.7), CGPoint(x: 70.2, y: 31.4), CGPoint(x: 15.5, y: 44.1)]), fill)],
            [redaction(.stroke([CGPoint(x: 40.4, y: 30.6)]), fill)],
            [redaction(.rectangle(CGRect(x: 10.3, y: 9.6, width: 41.7, height: 22.2)), fill), .highlighter([CGPoint(x: 20, y: 20), CGPoint(x: 40, y: 20)])],
        ]
    }

    /// Every pixel a solid fill would cover must come out the same whatever the image underneath.
    /// Ink bristles may also reach past that area, where they only add to what is hidden.
    @Test(arguments: redactions.indices, [CGSize(width: 1, height: 1), CGSize(width: 2, height: 2), CGSize(width: 1.37, height: 1.61)])
    func redactionNeverRevealsCoveredPixels(_ index: Int, scale: CGSize) throws {
        let size = CGSize(width: 90, height: 60)
        let width = Int((size.width * scale.width).rounded())
        let height = Int((size.height * scale.height).rounded())
        func output(_ image: CGImage, _ shapes: [Annotation.Shape]) throws -> [UInt8] {
            let annotations = shapes.map { Annotation(shape: $0, color: .palette[4], width: 3) }
            return bytes(try #require(AnnotationRenderer.flatten(image, pointSize: size, crop: CGRect(origin: .zero, size: size), annotations: annotations)))
        }
        guard case .redaction(var solidRedaction) = Self.redactions[index][0] else { return }
        solidRedaction.fill = .solid
        let mask = try output(solid(width: width, height: height, level: 1), [.redaction(solidRedaction)])
        func hiding(_ secret: CGImage) -> CGImage {
            let secret = bytes(secret)
            var data = [UInt8](repeating: 255, count: mask.count)
            for pixel in stride(from: 0, to: mask.count, by: 4) where mask[pixel] == 0 { data.replaceSubrange(pixel..<pixel + 4, with: secret[pixel..<pixel + 4]) }
            return CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: CGDataProvider(data: Data(data) as CFData)!,
                decode: nil, shouldInterpolate: false, intent: .defaultIntent
            )!
        }
        let black = try output(hiding(solid(width: width, height: height, level: 0)), Self.redactions[index])
        let white = try output(hiding(solid(width: width, height: height, level: 1)), Self.redactions[index])
        let detailed = try output(hiding(checkerboard(width: width, height: height)), Self.redactions[index])
        var covered = 0
        var leaks = 0
        for pixel in stride(from: 0, to: mask.count, by: 4) where mask[pixel] == 0 {
            covered += 1
            if black[pixel..<pixel + 4] != white[pixel..<pixel + 4] || black[pixel..<pixel + 4] != detailed[pixel..<pixel + 4] { leaks += 1 }
        }
        #expect(covered > 200)
        #expect(leaks == 0)
    }

    @Test func paletteKeepsColoursButNotTheirArrangement() throws {
        let image = checkerboard(width: 100, height: 100)
        let mirrored = try #require(image.cropping(to: CGRect(x: 1, y: 0, width: 98, height: 100)))
        let first = PaletteSampler.palette(in: image, pointSize: CGSize(width: 100, height: 100), around: CGPoint(x: 50, y: 50), crop: .infinite, covered: [])
        let second = PaletteSampler.palette(in: mirrored, pointSize: CGSize(width: 98, height: 100), around: CGPoint(x: 49, y: 50), crop: .infinite, covered: [])
        #expect(!first.isEmpty && first.count <= 4 && second.count == first.count)
        #expect(!PaletteSampler.palette(in: image, pointSize: CGSize(width: 100, height: 100), around: CGPoint(x: 900, y: 900), crop: .infinite, covered: []).isEmpty)
    }

    /// The colours come from the surroundings, so they must not change with what is underneath.
    @Test(arguments: Redaction.Fill.allCases, [false, true])
    func redactionColoursIgnoreCoveredPixels(_ fill: Redaction.Fill, _ isBrush: Bool) throws {
        let size = CGSize(width: 300, height: 200)
        let secret = CGRect(x: 110, y: 90, width: 60, height: 16)
        func picture(_ color: CGColor) -> CGImage {
            let context = CGContext(data: nil, width: 300, height: 200, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            context.setFillColor(CGColor(srgbRed: 0.9, green: 0.85, blue: 0.7, alpha: 1))
            context.fill(CGRect(origin: .zero, size: size))
            context.setFillColor(color)
            context.fill(secret)
            return context.makeImage()!
        }
        let area: Redaction.Area = isBrush ? .stroke([CGPoint(x: 105, y: 98), CGPoint(x: 175, y: 98)]) : .rectangle(secret.insetBy(dx: -3, dy: -3))
        let annotation = Annotation(shape: .redaction(Redaction(area: area, fill: fill, palette: [], seed: 5)), color: .palette[0], width: 4)
        func output(_ color: CGColor) throws -> Data {
            let image = try #require(AnnotationRenderer.flatten(picture(color), pointSize: size, crop: CGRect(origin: .zero, size: size), annotations: [annotation]))
            return try #require(image.dataProvider?.data) as Data
        }
        let red = try output(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        #expect(red == (try output(CGColor(srgbRed: 0, green: 0.8, blue: 0, alpha: 1))))
        #expect(red == (try output(CGColor(srgbRed: 0.9, green: 0.85, blue: 0.7, alpha: 1))))
    }

    @Test func committedMosaicPaletteIsNotAlteredByLaterRedactions() throws {
        let size = CGSize(width: 300, height: 200)
        let context = CGContext(data: nil, width: 300, height: 200, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(srgbRed: 0.95, green: 0.95, blue: 0.95, alpha: 1))
        context.fill(CGRect(origin: .zero, size: size))
        context.setFillColor(CGColor(srgbRed: 0.1, green: 0.65, blue: 0.25, alpha: 1))
        context.fill(CGRect(x: 120, y: 60, width: 80, height: 80))
        let image = try #require(context.makeImage())

        let first = Annotation(shape: .redaction(Redaction(area: .stroke([CGPoint(x: 90, y: 100), CGPoint(x: 110, y: 100)]), fill: .mosaic, palette: [], seed: 11)), color: .palette[0], width: 4)
        let committed = PaletteSampler.resolve([first], in: image, pointSize: size, crop: CGRect(origin: .zero, size: size))[0]
        let second = Annotation(shape: .redaction(Redaction(area: .rectangle(CGRect(x: 115, y: 55, width: 90, height: 90)), fill: .mosaic, palette: [], seed: 22)), color: .palette[0], width: 4)
        let afterSecond = PaletteSampler.resolve([committed, second], in: image, pointSize: size, crop: CGRect(origin: .zero, size: size))
        #expect(afterSecond[0] == committed)
    }

    @Test func mosaicTilesStayFixedAsStrokeAndRectangleGrow() throws {
        let size = CGSize(width: 240, height: 180)
        let image = solid(width: 240, height: 180, level: 1)
        let palette = [AnnotationColor(0.2, 0.4, 0.7), AnnotationColor(0.7, 0.3, 0.2), AnnotationColor(0.85, 0.85, 0.9)]

        let shortStroke = Annotation(shape: .redaction(Redaction(area: .stroke([CGPoint(x: 80, y: 90), CGPoint(x: 150, y: 90)]), fill: .mosaic, palette: palette, seed: 42)), color: .palette[0], width: 4)
        let bentStroke = Annotation(shape: .redaction(Redaction(area: .stroke([CGPoint(x: 80, y: 90), CGPoint(x: 150, y: 90), CGPoint(x: 150, y: 30), CGPoint(x: 30, y: 30)]), fill: .mosaic, palette: palette, seed: 42)), color: .palette[0], width: 4)
        let shortOut = try #require(AnnotationRenderer.flatten(image, pointSize: size, crop: CGRect(origin: .zero, size: size), annotations: [shortStroke]))
        let bentOut = try #require(AnnotationRenderer.flatten(image, pointSize: size, crop: CGRect(origin: .zero, size: size), annotations: [bentStroke]))
        var strokeColors = Set<[UInt8]>()
        for x in 85..<135 {
            for y in 85..<95 {
                let sample = pixel(shortOut, x, y)
                strokeColors.insert(sample)
                #expect(sample == pixel(bentOut, x, y))
            }
        }
        #expect(strokeColors.count > 1)

        let smallRect = Annotation(shape: .redaction(Redaction(area: .rectangle(CGRect(x: 80, y: 80, width: 60, height: 40)), fill: .mosaic, palette: palette, seed: 99)), color: .palette[0], width: 4)
        let largerRect = Annotation(shape: .redaction(Redaction(area: .rectangle(CGRect(x: 40, y: 40, width: 140, height: 100)), fill: .mosaic, palette: palette, seed: 99)), color: .palette[0], width: 4)
        let smallOut = try #require(AnnotationRenderer.flatten(image, pointSize: size, crop: CGRect(origin: .zero, size: size), annotations: [smallRect]))
        let largerOut = try #require(AnnotationRenderer.flatten(image, pointSize: size, crop: CGRect(origin: .zero, size: size), annotations: [largerRect]))
        var rectColors = Set<[UInt8]>()
        for x in 85..<135 {
            for y in 65..<95 {
                let sample = pixel(smallOut, x, y)
                rectColors.insert(sample)
                #expect(sample == pixel(largerOut, x, y))
            }
        }
        #expect(rectColors.count > 1)
    }

    @Test func toolbarStaysOnSameSideWhenOptionsExpand() {
        let bounds = CGRect(x: 0, y: 0, width: 1_440, height: 900)
        let collapsed = CGSize(width: 520, height: 40)
        let expanded = CGSize(width: 520, height: 72)

        let tightBottom = CGRect(x: 300, y: 60, width: 600, height: 400)
        let oneRow = Geometry.toolbarFrame(size: collapsed, expandedHeight: expanded.height, around: tightBottom, in: bounds)
        let twoRows = Geometry.toolbarFrame(size: expanded, expandedHeight: expanded.height, around: tightBottom, in: bounds)
        #expect(oneRow.minY >= tightBottom.maxY && twoRows.minY >= tightBottom.maxY)
        #expect(oneRow.minY == twoRows.minY)

        let spacious = CGRect(x: 300, y: 200, width: 600, height: 400)
        let belowOne = Geometry.toolbarFrame(size: collapsed, expandedHeight: expanded.height, around: spacious, in: bounds)
        let belowTwo = Geometry.toolbarFrame(size: expanded, expandedHeight: expanded.height, around: spacious, in: bounds)
        #expect(belowOne.maxY <= spacious.minY && belowTwo.maxY <= spacious.minY)
        #expect(belowOne.maxY == belowTwo.maxY)

        let fullHeight = CGRect(x: 300, y: 20, width: 600, height: 860)
        let insideOne = Geometry.toolbarFrame(size: collapsed, expandedHeight: expanded.height, around: fullHeight, in: bounds)
        let insideTwo = Geometry.toolbarFrame(size: expanded, expandedHeight: expanded.height, around: fullHeight, in: bounds)
        #expect(insideOne.maxY == insideTwo.maxY)
        #expect(insideTwo.minY >= bounds.minY + 4 && insideTwo.maxY <= bounds.maxY - 4)
    }

    @Test func redactionStaysAlignedOnVeryTallImages() throws {
        let image = solid(width: 231, height: 4_000, level: 1)
        let size = CGSize(width: 50, height: 864)
        let output = try #require(AnnotationRenderer.flatten(
            image, pointSize: size, crop: CGRect(origin: .zero, size: size),
            annotations: [Annotation(shape: Self.redaction(.rectangle(CGRect(x: 0, y: 0, width: 50, height: 86.4)), .solid), color: .palette[4], width: 3)]
        ))
        #expect(output.width == 231 && output.height == 4_000)
        #expect(pixel(output, 100, 3_999)[0] == 0 && pixel(output, 100, 3_601)[0] == 0)
        #expect(pixel(output, 100, 3_598)[0] == 255)
    }

    @Test func annotationLandsAtSelectionRelativePosition() throws {
        let image = checkerboard(width: 100, height: 100)
        let badge = Annotation(shape: .badge(1, center: CGPoint(x: 60, y: 60)), color: AnnotationColor(1, 0, 0), width: 2)
        let output = try #require(AnnotationRenderer.flatten(
            image, pointSize: CGSize(width: 100, height: 100), crop: CGRect(x: 40, y: 40, width: 40, height: 40), annotations: [badge]
        ))
        #expect(output.width == 40)
        let color = pixel(output, 12, 20)
        #expect(color[0] > 200 && color[1] < 60)
    }

    @Test func undoRedoAndMeaninglessShapes() {
        var document = AnnotationDocument()
        document.add(Annotation(shape: .rectangle(CGRect(x: 0, y: 0, width: 1, height: 1)), color: .palette[0], width: 2))
        #expect(!document.canUndo)
        document.add(Annotation(shape: .badge(document.nextBadge, center: .zero), color: .palette[0], width: 2))
        #expect(document.nextBadge == 2)
        document.undo()
        #expect(document.canRedo && !document.canUndo)
        document.redo()
        #expect(document.annotations.count == 1)
    }

    @Test func movingAndRemovingCanBeUndone() {
        var document = AnnotationDocument()
        document.add(Annotation(shape: .rectangle(CGRect(x: 10, y: 10, width: 40, height: 30)), color: .palette[0], width: 2))
        #expect(document.index(at: CGPoint(x: 10, y: 25)) == 0)
        #expect(document.index(at: CGPoint(x: 30, y: 25)) == nil)
        document.replace(at: 0, with: document.annotations[0].moved(by: CGPoint(x: 100, y: 0)))
        #expect(document.index(at: CGPoint(x: 110, y: 25)) == 0)
        document.remove(at: 0)
        #expect(document.isEmpty && document.canUndo)
        document.undo()
        document.undo()
        #expect(document.annotations[0].shape == .rectangle(CGRect(x: 10, y: 10, width: 40, height: 30)))
        document.redo()
        #expect(document.index(at: CGPoint(x: 110, y: 25)) == 0)
    }

    @Test func badgeNumbersStayUniqueAfterRemoval() {
        var document = AnnotationDocument()
        for _ in 0..<3 { document.add(Annotation(shape: .badge(document.nextBadge, center: .zero), color: .palette[0], width: 2)) }
        document.remove(at: 0)
        #expect(document.nextBadge == 4)
    }

    @Test(arguments: ArrowStyle.Body.allCases)
    func arrowHeadsFollowTheirSwitches(_ body: ArrowStyle.Body) throws {
        let image = solid(width: 120, height: 40, level: 1)
        func inkAtEnds(_ start: Bool, _ end: Bool) throws -> (Bool, Bool) {
            let arrow = Annotation(shape: .arrow(from: CGPoint(x: 20, y: 20), to: CGPoint(x: 100, y: 20), style: ArrowStyle(body: body, hasStartHead: start, hasEndHead: end)), color: .palette[4], width: 3)
            let output = try #require(AnnotationRenderer.flatten(image, pointSize: CGSize(width: 120, height: 40), crop: CGRect(x: 0, y: 0, width: 120, height: 40), annotations: [arrow]))
            let data = bytes(output)
            func hasInk(_ columns: Range<Int>) -> Bool { columns.contains { column in (0..<16).contains { data[($0 * 120 + column) * 4] < 128 } } }
            return (hasInk(20..<42), hasInk(78..<100))
        }
        for start in [false, true] {
            for end in [false, true] { #expect(try inkAtEnds(start, end) == (start, end)) }
        }
    }
}

@Suite struct ScrollTests {
    private static let width = 320
    private static let viewport = 200

    private func image(_ rows: [[UInt8]]) -> CGImage {
        let data = Data(rows.joined())
        return CGImage(
            width: Self.width, height: rows.count, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: Self.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue), provider: CGDataProvider(data: data as CFData)!,
            decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )!
    }

    private func rows(_ image: CGImage) -> [[UInt8]] {
        var data = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = CGContext(data: &data, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return (0..<image.height).map { Array(data[$0 * image.width * 4..<($0 + 1) * image.width * 4]) }
    }

    private func page(_ height: Int, seed: UInt64) -> [[UInt8]] {
        var random = SeededGenerator(seed: seed)
        return (0..<height).map { row in
            let isBlank = row % 24 >= 14
            return (0..<Self.width).flatMap { _ -> [UInt8] in
                let level: UInt8 = isBlank || Bool.random(using: &random) ? 255 : 40
                return [level, level, level, 255]
            }
        }
    }

    @Test func stitchesDownwardScrollExactly() throws {
        let page = page(900, seed: 1)
        var stitcher = try #require(ScrollStitcher(image(Array(page[0..<Self.viewport]))))
        for offset in [0, 37, 160, 160, 120, 290, 451, 600, 700] {
            #expect(stitcher.add(image(Array(page[offset..<offset + Self.viewport]))) != .lost)
        }
        #expect(stitcher.height == 900)
        #expect(rows(try #require(stitcher.image())) == page)
    }

    @Test func ditheringDoesNotBreakTheMatch() throws {
        let page = page(700, seed: 10)
        var random = SeededGenerator(seed: 11)
        func view(_ offset: Int) -> CGImage {
            image(page[offset..<offset + Self.viewport].map { row in row.map { $0 == 255 ? 255 - UInt8.random(in: 0...2, using: &random) : $0 + UInt8.random(in: 0...2, using: &random) } })
        }
        var stitcher = try #require(ScrollStitcher(view(0)))
        #expect(stitcher.add(view(0)) == .unchanged)
        for offset in [28, 90, 230, 380, 500] { #expect(stitcher.add(view(offset)) == .extended) }
        #expect(stitcher.height == 700)
        let result = rows(try #require(stitcher.image()))
        #expect(zip(result.joined(), page.joined()).allSatisfy { abs(Int($0) - Int($1)) <= 2 })
    }

    @Test func startingInTheMiddleExtendsBothWays() throws {
        let page = page(700, seed: 2)
        var stitcher = try #require(ScrollStitcher(image(Array(page[300..<500]))))
        for offset in [200, 100, 0, 120, 260, 400, 500] { #expect(stitcher.add(image(Array(page[offset..<offset + Self.viewport]))) != .lost) }
        #expect(rows(try #require(stitcher.image())) == page)
    }

    @Test func stickyHeaderAndFooterAppearOnce() throws {
        let page = page(800, seed: 3)
        let header = self.page(12, seed: 4)
        let footer = self.page(10, seed: 5)
        func view(_ offset: Int) -> CGImage { image(header + page[offset..<offset + 178] + footer) }
        var stitcher = try #require(ScrollStitcher(view(0)))
        for offset in [60, 190, 310, 430, 560, 622] { #expect(stitcher.add(view(offset)) == .extended) }
        #expect(rows(try #require(stitcher.image())) == header + page + footer)
    }

    @Test func wanderingUpAndDownKeepsEveryRow() throws {
        var random = SeededGenerator(seed: 31)
        for seed in 0..<12 {
            let blank = [[UInt8]](repeating: [UInt8](repeating: 255, count: Self.width * 4), count: 30)
            let page = page(500, seed: UInt64(40 + seed)) + blank
            var offset = 150
            var (low, high) = (offset, offset)
            var stitcher = try #require(ScrollStitcher(image(Array(page[offset..<offset + Self.viewport]))))
            for _ in 0..<25 {
                offset = min(max(offset + Int.random(in: -80...80, using: &random), 0), page.count - Self.viewport)
                #expect(stitcher.add(image(Array(page[offset..<offset + Self.viewport]))) != .lost)
                (low, high) = (min(low, offset), max(high, offset))
            }
            #expect(rows(try #require(stitcher.image())) == Array(page[low..<high + Self.viewport]))
        }
    }

    @Test func blankRowsAtTheEndAreKept() throws {
        let blank = [[UInt8]](repeating: [UInt8](repeating: 255, count: Self.width * 4), count: 40)
        let footer = page(10, seed: 21)
        for tail in [[], footer] {
            let page = page(600, seed: 20) + blank
            let visible = Self.viewport - tail.count
            func view(_ offset: Int) -> CGImage { image(page[offset..<offset + visible] + tail) }
            var stitcher = try #require(ScrollStitcher(view(0)))
            let end = page.count - visible
            for offset in [90, 200, 330, end - 30, end - 12, end - 5, end] { #expect(stitcher.add(view(offset)) != .lost) }
            #expect(rows(try #require(stitcher.image())) == page + tail)
        }
    }

    @Test func floatingInputFieldWithASpinnerAppearsOnce() throws {
        let page = page(900, seed: 50)
        let field = self.page(30, seed: 51)
        var random = SeededGenerator(seed: 52)
        func view(_ offset: Int) -> CGImage {
            var visible = Array(page[offset..<offset + Self.viewport])
            for row in 0..<30 { visible[165 + row].replaceSubrange(80..<1_200, with: field[row][80..<1_200]) }
            for row in 175..<185 { for index in 600..<680 { visible[row][index] = UInt8.random(in: 0...255, using: &random) } }
            return image(visible)
        }
        var stitcher = try #require(ScrollStitcher(view(0)))
        for offset in stride(from: 17, through: 697, by: 17) { #expect(stitcher.add(view(offset)) == .extended) }
        #expect(Array(rows(try #require(stitcher.image()))[0..<860]) == Array(page[0..<860]))
    }

    @Test func aBlankStretchTallerThanTheRegionIsCrossed() throws {
        let blank = [[UInt8]](repeating: [UInt8](repeating: 255, count: Self.width * 4), count: 500)
        let page = page(300, seed: 53) + blank + self.page(300, seed: 54)
        var stitcher = try #require(ScrollStitcher(image(Array(page[0..<Self.viewport]))))
        for offset in stride(from: 20, through: page.count - Self.viewport, by: 20) {
            #expect(stitcher.add(image(Array(page[offset..<offset + Self.viewport])), expected: 20) == .extended)
        }
        #expect(rows(try #require(stitcher.image())) == page)
    }

    @Test func aBlankEndIsNotStretched() throws {
        let page = page(300, seed: 55) + [[UInt8]](repeating: [UInt8](repeating: 255, count: Self.width * 4), count: 250)
        var stitcher = try #require(ScrollStitcher(image(Array(page[0..<Self.viewport]))))
        var outcome = ScrollStitcher.Outcome.extended
        for step in 1...80 { outcome = stitcher.add(image(Array(page[min(step * 20, 350)..<min(step * 20, 350) + Self.viewport])), expected: 20) }
        #expect(outcome == .unchanged)
        let result = rows(try #require(stitcher.image()))
        #expect(result.count <= page.count && Array(page[0..<result.count]) == result && result.count >= 480)
    }

    @Test func anAnimationBesideTheTextDoesNotStopTheMatch() throws {
        let page = page(700, seed: 56)
        var random = SeededGenerator(seed: 57)
        func view(_ offset: Int) -> CGImage {
            image(page[offset..<offset + Self.viewport].map { row in (0..<40).flatMap { _ -> [UInt8] in
                let level = UInt8.random(in: 0...255, using: &random)
                return [UInt8](repeating: level, count: 16)
            } + row[640...] })
        }
        var stitcher = try #require(ScrollStitcher(view(0)))
        for offset in stride(from: 20, through: 500, by: 20) { #expect(stitcher.add(view(offset)) == .extended) }
        #expect(stitcher.height == 700)
    }

    @Test func contentThatChangesInPlaceCanBeAccepted() throws {
        let page = page(600, seed: 58)
        let changed = self.page(600, seed: 59)
        var stitcher = try #require(ScrollStitcher(image(Array(page[0..<200]))))
        #expect(stitcher.add(image(Array(page[100..<300]))) == .extended)
        #expect(stitcher.add(image(Array(changed[100..<300]))) == .lost)
        #expect(stitcher.add(image(Array(changed[100..<300])), acceptsChange: true) == .unchanged)
        #expect(stitcher.add(image(Array(changed[180..<380]))) == .extended)
        #expect(Array(rows(try #require(stitcher.image()))[125..<380]) == Array(changed[125..<380]))
    }

    @Test func fixedSidebarDoesNotAnchorTheMatch() throws {
        let page = page(600, seed: 6)
        let sidebar = self.page(Self.viewport, seed: 7)
        func view(_ offset: Int) -> CGImage { image((0..<Self.viewport).map { Array(sidebar[$0][0..<360] + page[offset + $0][360...]) }) }
        var stitcher = try #require(ScrollStitcher(view(0)))
        for offset in [90, 200, 330, 400] { #expect(stitcher.add(view(offset)) == .extended) }
        #expect(stitcher.height == 600)
    }

    @Test func jumpingTooFarIsReportedAndRecoverable() throws {
        let page = page(900, seed: 8)
        var stitcher = try #require(ScrollStitcher(image(Array(page[0..<200]))))
        #expect(stitcher.add(image(Array(page[500..<700]))) == .lost)
        #expect(stitcher.add(image(Array(page[150..<350]))) == .extended)
        #expect(rows(try #require(stitcher.image())) == Array(page[0..<350]))
    }

    @Test func stopsAtTheSizeLimit() throws {
        let page = page(600, seed: 9)
        var stitcher = try #require(ScrollStitcher(image(Array(page[0..<200])), maximumPixels: Self.width * 300))
        #expect(stitcher.add(image(Array(page[80..<280]))) == .extended)
        #expect(stitcher.add(image(Array(page[160..<360]))) == .full)
        #expect(stitcher.height == 280)
    }
}

@Suite struct ScrollPacerTests {
    @Test func recordingSizesAreEvenAndCapped() {
        for quality in RecordingPlan.Quality.allCases {
            for size in [CGSize(width: 1_920, height: 1_080), CGSize(width: 333.5, height: 271), CGSize(width: 3, height: 900)] {
                let plan = RecordingPlan(size: size, scale: 2, quality: quality)
                #expect(plan.width.isMultiple(of: 2) && plan.height.isMultiple(of: 2))
                #expect(plan.width >= 16 && plan.height >= 16 && max(plan.width, plan.height) <= 3_840)
            }
        }
        #expect(RecordingPlan(size: CGSize(width: 1_920, height: 1_080), scale: 2, quality: .balanced).width == 1_920)
    }

    @Test func recordingNeedsFreeSpace() {
        let enough = RecordingPlan.minimumFreeSpace
        #expect(RecordingPlan.hasSpace(importantUsage: enough, available: 0))
        #expect(!RecordingPlan.hasSpace(importantUsage: enough - 1, available: enough))
        #expect(!RecordingPlan.hasSpace(importantUsage: 0, available: 0))
        #expect(!RecordingPlan.hasSpace(importantUsage: 0, available: nil))
        #expect(RecordingPlan.hasSpace(importantUsage: 0, available: enough))
        #expect(RecordingPlan.hasSpace(importantUsage: nil, available: nil))
    }

    /// An app that applies scrolling two frames late, inside a page of limited length.
    private struct Page {
        var offset: CGFloat = 0
        var queue: [CGFloat] = [0, 0]
        var length: CGFloat = 100_000
        var largestJump: CGFloat = 0

        mutating func frame(_ step: CGFloat) {
            queue.append(step)
            let next = min(max(offset + queue.removeFirst(), 0), length)
            largestJump = max(largestJump, abs(next - offset))
            offset = next
        }
    }

    private func run(_ pacer: inout ScrollPacer, _ page: inout Page, from start: Int = 0, frames: Int, interval: Double = 1 / 30, input: (Int) -> CGFloat = { _ in 0 }) {
        for frame in start..<start + frames {
            let distance = input(frame)
            if distance != 0 { pacer.userScrolled(by: distance) }
            page.frame(pacer.next(offset: page.offset, isLost: false, at: Double(frame) * interval))
        }
    }

    @Test func automaticScrollingIsSlowAndSteady() {
        var pacer = ScrollPacer(viewport: 400, speed: 260)
        var page = Page()
        run(&pacer, &page, frames: 300)
        #expect(abs(page.offset - 2_600) < 80)
        #expect(page.largestJump <= 20)
        #expect(pacer.mode == .automatic)
    }

    @Test func violentWheelNeverOutrunsTheOverlap() {
        var pacer = ScrollPacer(viewport: 400)
        var page = Page()
        run(&pacer, &page, frames: 200) { $0 < 100 ? 900 : 0 }
        #expect(pacer.mode == .manual)
        #expect(page.largestJump <= 200)
        #expect(page.offset > 2_000)
        let settled = page.offset
        run(&pacer, &page, from: 200, frames: 60)
        #expect(page.offset == settled)
    }

    @Test func clickPausesAndResumes() {
        var pacer = ScrollPacer(viewport: 400)
        var page = Page()
        run(&pacer, &page, frames: 30)
        pacer.toggle()
        run(&pacer, &page, from: 30, frames: 5)
        let paused = page.offset
        run(&pacer, &page, from: 35, frames: 200)
        #expect(page.offset == paused && pacer.mode == .paused)
        pacer.toggle()
        run(&pacer, &page, from: 235, frames: 30)
        #expect(page.offset > paused && pacer.mode == .automatic)
    }

    @Test func stopsAtTheBottom() {
        var pacer = ScrollPacer(viewport: 400)
        var page = Page(length: 500)
        run(&pacer, &page, frames: 250)
        #expect(page.offset == 500 && pacer.mode == .ended && pacer.hasMoved)
    }

    @Test(arguments: [0.6, 1.0, 1.5], [false, true])
    func aBusyAppNeverSkipsPastTheOverlap(_ stall: Double, _ usesWheel: Bool) {
        let viewport: CGFloat = 200
        var pacer = ScrollPacer(viewport: viewport)
        var page = Page()
        run(&pacer, &page, frames: 30) { _ in usesWheel ? 60 : 0 }
        var waiting: CGFloat = 0
        let frames = Int(stall * 30)
        for frame in 30..<30 + frames {
            if usesWheel { pacer.userScrolled(by: 300) }
            waiting += pacer.next(offset: page.offset, isLost: false, at: Double(frame) / 30)
        }
        #expect(waiting + page.queue.reduce(0, +) < viewport * 0.8)
        page.queue = [waiting + page.queue.reduce(0, +)]
        run(&pacer, &page, from: 30 + frames, frames: 60) { _ in usesWheel ? 60 : 0 }
        #expect(pacer.mode == (usesWheel ? .manual : .automatic))
    }

    @Test func slowLoadingDoesNotEndTheCapture() {
        var pacer = ScrollPacer(viewport: 400)
        var page = Page(length: 500)
        run(&pacer, &page, frames: 160)
        #expect(page.offset == 500 && pacer.mode == .automatic)
        page.length = 3_000
        run(&pacer, &page, from: 160, frames: 300)
        #expect(page.offset > 2_000)
    }

    @Test func givesUpWhereNothingCanBeMatched() {
        var pacer = ScrollPacer(viewport: 400)
        var page = Page()
        run(&pacer, &page, frames: 30)
        for frame in 30..<200 where pacer.mode == .automatic { _ = pacer.next(offset: page.offset, isLost: frame % 12 < 6, at: Double(frame) / 30) }
        #expect(pacer.mode == .paused && pacer.isBlocked)
        pacer.toggle()
        #expect(pacer.mode == .automatic && !pacer.isBlocked)
    }

    @Test func holdingDoesNotCountAsTheBottom() {
        var pacer = ScrollPacer(viewport: 400)
        var page = Page()
        run(&pacer, &page, frames: 10)
        for _ in 0..<200 { pacer.hold() }
        run(&pacer, &page, from: 400, frames: 10)
        #expect(pacer.mode == .automatic)
    }

    @Test func goesBackWhenTheMatchIsLost() {
        var pacer = ScrollPacer(viewport: 400)
        var page = Page()
        run(&pacer, &page, frames: 20)
        let matched = page.offset
        pacer.userScrolled(by: 400)
        var posted: CGFloat = 0
        for frame in 20..<24 { posted += pacer.next(offset: matched, isLost: false, at: Double(frame) / 30) }
        #expect(posted > 0)
        var returned: CGFloat = 0
        for frame in 24..<60 { returned += pacer.next(offset: matched, isLost: true, at: Double(frame) / 30) }
        #expect(returned < 0 && -returned >= posted && -returned <= posted + 40)
    }

    @Test func reversingTheWheelTakesEffectImmediately() {
        var pacer = ScrollPacer(viewport: 400)
        pacer.userScrolled(by: 400)
        pacer.userScrolled(by: -10)
        #expect(pacer.next(offset: 0, isLost: false, at: 0) == -10)
    }
}
