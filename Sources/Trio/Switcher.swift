import AppKit
import Carbon.HIToolbox
import TrioCore

enum SwitcherStyle: String, CaseIterable {
    case thumbnails, list

    var title: String {
        switch self {
        case .thumbnails: "缩略图"
        case .list: "文字列表"
        }
    }
}

@MainActor
private final class SwitcherTile: NSView {
    private let preview = CALayer()
    private var imageSize = CGSize.zero
    private let largeIcon = NSImageView()
    private let smallIcon = NSImageView()
    private let titleLabel = NSTextField.label(size: 12, weight: .medium)
    private let nameLabel = NSTextField.label(size: 11, color: .secondaryLabelColor)
    var style = SwitcherStyle.thumbnails {
        didSet {
            guard oldValue != style else { return }
            titleLabel.font = .systemFont(ofSize: style == .list ? 13 : 12, weight: .medium)
            layer?.cornerRadius = style == .list ? 12 : 16
            needsDisplay = true
            needsLayout = true
        }
    }
    var isSelected = false { didSet { if oldValue != isSelected { needsDisplay = true } } }
    var onSelect: (() -> Void)?
    var onChoose: (() -> Void)?
    private var isPressed = false

    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 16
        layer?.cornerCurve = .continuous
        preview.contentsGravity = .resize
        preview.cornerRadius = 8
        preview.cornerCurve = .continuous
        preview.masksToBounds = true
        preview.borderWidth = 0.5
        preview.minificationFilter = .trilinear
        preview.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
        layer?.addSublayer(preview)
        for view in [largeIcon, smallIcon, titleLabel, nameLabel] { addSubview(view) }
        largeIcon.imageScaling = .scaleProportionallyUpOrDown
        smallIcon.imageScaling = .scaleProportionallyUpOrDown
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    required init?(coder: NSCoder) { nil }

    override func updateLayer() {
        layer?.backgroundColor = isSelected ? Appearance.selection.cgColor : nil
        preview.borderColor = NSColor.separatorColor.cgColor
    }

    func configure(_ window: SwitchableWindow, image: CGImage?) {
        isPressed = false
        largeIcon.image = window.icon
        smallIcon.image = window.icon
        titleLabel.stringValue = window.title
        nameLabel.stringValue = window.isMinimized ? "\(window.applicationName) · 已最小化" : window.applicationName
        setAccessibilityLabel("\(window.applicationName)，\(window.title)")
        toolTip = nil
        setImage(image)
    }

    func setTitle(_ title: String) { if titleLabel.stringValue != title { titleLabel.stringValue = title } }

    func setImage(_ image: CGImage?) {
        preview.contents = style == .list ? nil : image
        preview.isHidden = style == .list || image == nil
        imageSize = image.map { CGSize(width: $0.width, height: $0.height) } ?? .zero
        needsLayout = true
        largeIcon.isHidden = style == .list || image != nil
    }

    override func layout() {
        super.layout()
        if style == .list {
            let middle = bounds.height / 2
            smallIcon.frame = NSRect(x: 12, y: middle - 16, width: 32, height: 32)
            titleLabel.frame = NSRect(x: 56, y: middle - 17, width: bounds.width - 68, height: 18)
            nameLabel.frame = NSRect(x: 56, y: middle + 2, width: bounds.width - 68, height: 15)
            return
        }
        let inset: CGFloat = 10
        let textHeight: CGFloat = 36
        let area = NSRect(x: inset, y: inset, width: bounds.width - inset * 2, height: bounds.height - inset * 2 - textHeight - 6)
        if imageSize.width > 0, imageSize.height > 0 {
            let factor = min(area.width / imageSize.width, area.height / imageSize.height)
            let size = CGSize(width: imageSize.width * factor, height: imageSize.height * factor)
            preview.frame = CGRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2, width: size.width, height: size.height)
        }
        let side = min(72, area.height)
        largeIcon.frame = NSRect(x: area.midX - side / 2, y: area.midY - side / 2, width: side, height: side)
        let textTop = area.maxY + 6
        smallIcon.frame = NSRect(x: inset, y: textTop + 4, width: 28, height: 28)
        titleLabel.frame = NSRect(x: inset + 34, y: textTop + 1, width: bounds.width - inset * 2 - 34, height: 17)
        nameLabel.frame = NSRect(x: inset + 34, y: textTop + 18, width: bounds.width - inset * 2 - 34, height: 15)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeAlways], owner: self))
    }

    private func containsPointer(at windowLocation: NSPoint) -> Bool {
        guard !isHidden else { return false }
        let local = convert(windowLocation, from: nil)
        guard bounds.contains(local) else { return false }
        if let clipView = enclosingScrollView?.contentView {
            return clipView.bounds.contains(clipView.convert(windowLocation, from: nil))
        }
        return true
    }

    override func mouseMoved(with event: NSEvent) {
        guard containsPointer(at: event.locationInWindow) else { return }
        onSelect?()
    }

    override func mouseDown(with event: NSEvent) {
        isPressed = containsPointer(at: event.locationInWindow)
    }

    override func mouseUp(with event: NSEvent) {
        let shouldChoose = isPressed && containsPointer(at: event.locationInWindow)
        isPressed = false
        if shouldChoose { onChoose?() }
    }
    override func accessibilityPerformPress() -> Bool { onChoose?(); return true }
}

@MainActor
final class SwitcherView: NSView, NSTextFieldDelegate {
    static let tileSize = NSSize(width: 224, height: 188)
    static let rowSize = NSSize(width: 480, height: 48)
    static let padding: CGFloat = 14
    static let headerHeight: CGFloat = 40
    private let scroll = NSScrollView()
    private let grid = FlippedView()
    private var tiles: [SwitcherTile] = []
    private let glyph = NSImageView(image: NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)!)
    let search = NSTextField()
    private let hint = NSTextField.label(size: 11, color: .tertiaryLabelColor)
    private let divider = NSBox()
    var onQuery: ((String) -> Void)?
    private let empty = NSTextField.label("没有匹配的窗口", size: 13, color: .secondaryLabelColor)
    private(set) var columns = 1
    var onSelect: ((Int) -> Void)?
    var onChoose: ((Int) -> Void)?

    private final class FlippedView: NSView { override var isFlipped: Bool { true } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.documentView = grid
        glyph.contentTintColor = .secondaryLabelColor
        hint.alignment = .right
        empty.alignment = .center
        divider.boxType = .custom
        divider.borderWidth = 0
        divider.fillColor = .separatorColor
        search.isBordered = false
        search.drawsBackground = false
        search.focusRingType = .none
        search.font = .systemFont(ofSize: 15)
        search.placeholderString = "搜索窗口"
        search.cell?.usesSingleLineMode = true
        search.cell?.isScrollable = true
        search.delegate = self
        search.refusesFirstResponder = true
        search.setAccessibilityLabel("搜索窗口")
        // Text an input method is composing changes the storage without a text-changed notification.
        NotificationCenter.default.addObserver(self, selector: #selector(storageChanged), name: NSTextStorage.didProcessEditingNotification, object: nil)
        for view in [scroll, glyph, search, hint, divider, empty] { addSubview(view) }
    }

    required init?(coder: NSCoder) { nil }

    func controlTextDidChange(_ notification: Notification) { onQuery?(typed) }

    @objc private func storageChanged(_ notification: Notification) {
        guard let editor = search.currentEditor() as? NSTextView, notification.object as? NSTextStorage === editor.textStorage else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.search.currentEditor() != nil else { return }
            self.onQuery?(self.typed)
        }
    }

    /// Includes letters an input method is still composing, so pinyin finds windows before a word is chosen.
    private var typed: String {
        guard let editor = search.currentEditor() as? NSTextView, editor.hasMarkedText() else { return search.stringValue }
        let marked = editor.markedRange()
        let text = editor.string as NSString
        guard marked.location != NSNotFound, NSMaxRange(marked) <= text.length else { return search.stringValue }
        let composing = text.substring(with: marked).filter { !$0.isWhitespace && $0 != "'" && $0 != "’" }
        return text.replacingCharacters(in: marked, with: composing)
    }

    func setParked(_ isParked: Bool) {
        hint.stringValue = isParked ? "↩ 切换　esc 取消" : "空格停住"
        glyph.contentTintColor = isParked ? .controlAccentColor : .secondaryLabelColor
        search.refusesFirstResponder = !isParked
    }

    func load(_ windows: [SwitchableWindow], images: [CGWindowID: CGImage], available: NSSize, style: SwitcherStyle = .thumbnails, capacity: Int? = nil) -> NSSize {
        let capacity = max(capacity ?? windows.count, 1)
        let limit = NSSize(width: available.width * 0.9 - Self.padding * 2, height: available.height * 0.84 - Self.padding * 2 - Self.headerHeight)
        var size = Self.rowSize
        columns = 1
        if style == .thumbnails {
            for factor in [1, 0.88, 0.76, 0.66] {
                size = NSSize(width: (Self.tileSize.width * factor).rounded(), height: ((Self.tileSize.height - 62) * factor + 62).rounded())
                columns = max(1, min(capacity, Int(limit.width / size.width)))
                if CGFloat((capacity + columns - 1) / columns) * size.height <= limit.height { break }
            }
        }
        while tiles.count < windows.count {
            let tile = SwitcherTile()
            let index = tiles.count
            tile.onSelect = { [weak self] in self?.onSelect?(index) }
            tile.onChoose = { [weak self] in self?.onChoose?(index) }
            tiles.append(tile)
            grid.addSubview(tile)
        }
        for (index, tile) in tiles.enumerated() {
            tile.isHidden = index >= windows.count
            guard index < windows.count else { continue }
            tile.style = style
            tile.configure(windows[index], image: images[windows[index].identifier])
            tile.frame = NSRect(x: CGFloat(index % columns) * size.width, y: CGFloat(index / columns) * size.height, width: size.width, height: size.height)
        }
        func height(for count: Int) -> CGFloat { CGFloat(max(1, (count + columns - 1) / columns)) * size.height }
        let content = NSSize(width: CGFloat(columns) * size.width, height: height(for: windows.count))
        let visible = NSSize(width: content.width, height: min(height(for: capacity), limit.height))
        grid.setFrameSize(NSSize(width: content.width, height: max(content.height, visible.height)))
        scroll.frame = NSRect(x: Self.padding, y: Self.padding, width: visible.width, height: visible.height)

        let top = scroll.frame.maxY + 10
        divider.frame = NSRect(x: Self.padding + 8, y: scroll.frame.maxY + 5, width: visible.width - 16, height: 1)
        glyph.frame = NSRect(x: Self.padding + 10, y: top + 5, width: 18, height: 18)
        let hintWidth: CGFloat = visible.width > 320 ? 116 : 0
        search.frame = NSRect(x: Self.padding + 36, y: top + 4, width: visible.width - 50 - hintWidth, height: 21)
        hint.frame = NSRect(x: scroll.frame.maxX - hintWidth - 10, y: top + 7, width: hintWidth, height: 15)
        empty.isHidden = !windows.isEmpty
        empty.frame = NSRect(x: Self.padding, y: scroll.frame.midY - 10, width: visible.width, height: 20)
        return NSSize(width: visible.width + Self.padding * 2, height: visible.height + Self.padding * 2 + Self.headerHeight)
    }

    func highlight(_ index: Int) {
        for (offset, tile) in tiles.enumerated() { tile.isSelected = offset == index }
        if tiles.indices.contains(index) { grid.scrollToVisible(tiles[index].frame) }
    }

    func resetScroll() { grid.scroll(.zero) }

    func setImage(_ image: CGImage, at index: Int) { tiles[index].setImage(image) }
    func setTitle(_ title: String, at index: Int) { tiles[index].setTitle(title) }
}

@MainActor
final class SwitcherController {
    private let registry: WindowRegistry
    private let capturer: ScreenCapturer
    private let panel = OverlayPanel(level: .popUpMenu)
    private let view = SwitcherView()
    private let surface: NSView
    private let interceptor = KeyInterceptor()
    /// Keys of the shortcuts that open the switcher. These still arrive as hot keys.
    var hotKeyCodes: Set<UInt32> = []
    private var all: [SwitchableWindow] = []
    private var windows: [SwitchableWindow] = []
    private var searchKeys: [CGWindowID: SearchKey] = [:]
    private var current: CGWindowID?
    private var capacity = 0
    private(set) var query = ""
    var style = SwitcherStyle.thumbnails
    var parksOnDoubleTap = false
    var peekDelay: TimeInterval = 0
    /// Applies after the first preview, until the switcher closes: someone who looked at one window often wants to see more.
    var nextPeekDelay: TimeInterval = 0
    private var hasPeeked = false
    var currentPeekDelay: TimeInterval { hasPeeked ? nextPeekDelay : peekDelay }
    private(set) var isParked = false
    private var isHoldReleased = false
    /// Once parked and let go of, the switcher is an ordinary panel: shortcuts pressed from then on keep their own meaning.
    var capturesHotKeys: Bool { isActive && !(isParked && isHoldReleased) }
    private var lastPress: TimeInterval = 0
    private var pressCount = 0
    private var isDoubleTap = false
    private var activeSameApplicationOnly = false
    private var closingKey: UInt16?
    private var screen = NSScreen.underMouse
    private lazy var peek = WindowPeek(capturer: capturer)
    var isPeeking: Bool { peek.isVisible }
    var titles: [String] { windows.map(\.title) }
    private var selection = SwitcherSelection(count: 0, startsOnCurrent: false, reversed: false)
    private var images: [CGWindowID: CGImage] = [:]
    private var holdFlags: CGEventFlags = []
    private var hasSeenHold = false
    private var holdDeadline: TimeInterval = 0
    private static let holdGrace: TimeInterval = 0.05
    private static let doubleTapInterval: TimeInterval = 0.24
    private static let doubleTapRelease: TimeInterval = 0.35
    private(set) var openCount = 0
    #if DEBUG
    var trace: ((String) -> Void)?
    var fixture: [SwitchableWindow]?
    var window: NSWindow { panel }
    var selectedTitle: String? { windows.indices.contains(selection.index) ? windows[selection.index].title : nil }
    #endif
    var previewCount: Int { images.count }
    func hasPreview(_ identifier: CGWindowID) -> Bool { images[identifier] != nil }
    private var revealTimer: Timer?
    private var holdTimer: Timer?
    private var peekTimer: Timer?
    private var repeatTimer: Timer?
    private var captureTask: Task<Void, Never>?
    private var pointerGuard = SwitcherPointerGuard()
    private(set) var isActive = false

    init(registry: WindowRegistry, capturer: ScreenCapturer) {
        self.registry = registry
        self.capturer = capturer
        surface = Appearance.surface(containing: view, cornerRadius: 26)
        panel.contentView = surface
        panel.onKeyPreview = { [weak self] in self?.handleKey($0) ?? false }
        panel.onKeyEquivalent = { [weak self] in self?.handleKey($0) ?? false }
        panel.onResignKey = { [weak self] in if self?.isParked == true { self?.dismiss() } }
        interceptor.onKeyDown = { [weak self] event in
            guard let self, self.capturesHotKeys, !self.holdFlags.isEmpty, event.flags.contains(self.holdFlags),
                  !self.hotKeyCodes.contains(UInt32(event.getIntegerValueField(.keyboardEventKeycode))),
                  let key = NSEvent(cgEvent: event) else { return false }
            return self.handleKey(key)
        }
        interceptor.onFlagsChanged = { [weak self] flags in
            guard let self, self.isActive else { return }
            self.updateHold(flags, isEvent: true)
        }
        view.onQuery = { [weak self] in self?.filter($0) }
        panel.onFlagsChanged = { [weak self] event in
            guard let self, self.isActive else { return }
            self.updateHold(CGEventFlags(rawValue: UInt64(event.modifierFlags.rawValue)), isEvent: true)
        }
        view.onSelect = { [weak self] index in
            guard let self, self.isActive, self.panel.alphaValue > 0, self.windows.indices.contains(index) else { return }
            guard self.pointerGuard.shouldSelect(index: index, current: self.selection.index, pointer: NSEvent.mouseLocation) else { return }
            self.isDoubleTap = false
            self.selection.select(index)
            self.selectionChanged()
        }
        view.onChoose = { [weak self] index in
            guard let self, self.isActive, self.panel.alphaValue > 0, self.windows.indices.contains(index) else { return }
            self.selection.select(index)
            self.commit()
        }
        registry.onUpdate = { [weak self] in self?.updateTitles() }
    }

    func press(reversed: Bool, sameApplicationOnly: Bool, holding flags: CGEventFlags, eventTime: TimeInterval) {
        startRepeating(reversed ? -1 : 1)
        let wasActive = isActive
        pressCount = wasActive ? pressCount + 1 : 1
        isDoubleTap = wasActive && !isParked && !reversed && sameApplicationOnly == activeSameApplicationOnly && pressCount == 2 && eventTime - lastPress < Self.doubleTapInterval
        lastPress = eventTime
        isHoldReleased = false
        if wasActive {
            advance(by: reversed ? -1 : 1)
            return
        }
        var result = registry.windows(sameApplicationOnly: sameApplicationOnly)
        #if DEBUG
        if let fixture { result = (fixture, true) }
        #endif
        #if DEBUG
        trace?("open \(result.windows.count) windows")
        #endif
        guard !result.windows.isEmpty else { return stopRepeating() }
        isActive = true
        activeSameApplicationOnly = sameApplicationOnly
        hasPeeked = false
        screen = .underMouse
        all = result.windows
        windows = all
        capacity = all.count
        query = ""
        view.search.stringValue = ""
        view.setParked(false)
        isParked = false
        searchKeys = [:]
        current = result.startsOnCurrent ? all.first?.identifier : nil
        selection = SwitcherSelection(count: windows.count, startsOnCurrent: result.startsOnCurrent, reversed: reversed)
        openCount += 1
        holdFlags = flags
        hasSeenHold = !flags.isEmpty && CGEventSource.flagsState(.combinedSessionState).contains(flags)
        pointerGuard.begin(at: NSEvent.mouseLocation)
        holdDeadline = ProcessInfo.processInfo.systemUptime + Self.holdGrace
        images = images.filter { image in all.contains { $0.identifier == image.key } }
        view.resetScroll()
        layoutPanel()
        panel.alphaValue = 0
        panel.ignoresMouseEvents = true
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(nil)
        LatencyMeter.shared.record(.switcher, since: eventTime)
        interceptor.start()

        revealTimer = schedule(after: 0.06) { [weak self] in self?.revealPanel() }
        holdTimer = schedule(after: 1.0 / 120, repeats: true) { [weak self] in self?.checkHold() }
        registry.refresh()
        if style == .thumbnails { captureThumbnails() }
    }

    func prewarm() {
        guard !isActive else { return }
        screen = .underMouse
        windows = registry.windows(sameApplicationOnly: false).windows
        capacity = windows.count
        layoutPanel()
        panel.prewarm()
        windows = []
        _ = SearchKey(["预热"]).matches("yure")
    }

    func release() { stopRepeating() }

    /// Keeps the panel open after the modifier is released, with the search field ready for typing.
    func park() {
        guard isActive, !isParked else { return }
        // Without the keyboard the parked panel could be neither used nor dismissed.
        if !panel.isKeyWindow { panel.makeKeyAndOrderFront(nil) }
        guard panel.isKeyWindow else { return dismiss() }
        isParked = true
        stopRepeating()
        holdTimer?.invalidate()
        holdTimer = nil
        revealPanel()
        view.setParked(true)
        panel.makeFirstResponder(view.search)
        moveInsertionPointToEnd()
    }

    private func revealPanel() {
        revealTimer?.invalidate()
        revealTimer = nil
        guard isActive else { return }
        panel.alphaValue = 1
        panel.ignoresMouseEvents = false
        pointerGuard.reveal(at: NSEvent.mouseLocation)
    }

    private func moveInsertionPointToEnd() {
        guard let editor = view.search.currentEditor() else { return }
        editor.selectedRange = NSRange(location: (editor.string as NSString).length, length: 0)
    }

    func cancel() { if isActive { dismiss() } }

    private func checkHold() {
        updateHold(CGEventSource.flagsState(.combinedSessionState), isEvent: false)
    }

    private func updateHold(_ flags: CGEventFlags, isEvent: Bool) {
        if isParked {
            if !flags.contains(holdFlags) { isHoldReleased = true }
            return
        }
        if flags.contains(holdFlags) {
            hasSeenHold = true
            return
        }
        let isExpired = ProcessInfo.processInfo.systemUptime > holdDeadline
        guard isEvent || ((hasSeenHold || isExpired) && !isHoldKeyDown) else { return }
        #if DEBUG
        trace?("commit isEvent=\(isEvent) seen=\(hasSeenHold) keyDown=\(isHoldKeyDown) mouse=\(CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .mouseMoved))")
        #endif
        if parksOnDoubleTap, isDoubleTap, ProcessInfo.processInfo.systemUptime - lastPress < Self.doubleTapRelease {
            park()
            isHoldReleased = true
        } else { commit() }
    }

    private var isHoldKeyDown: Bool {
        let keys: [(CGEventFlags, [Int])] = [
            (.maskCommand, [kVK_Command, kVK_RightCommand]),
            (.maskAlternate, [kVK_Option, kVK_RightOption]),
            (.maskControl, [kVK_Control, kVK_RightControl]),
        ]
        return !holdFlags.isEmpty && keys.allSatisfy { flag, codes in
            !holdFlags.contains(flag) || codes.contains { CGEventSource.keyState(.combinedSessionState, key: CGKeyCode($0)) }
        }
    }

    private func commit() {
        guard isActive else { return }
        let target = windows.indices.contains(selection.index) ? windows[selection.index] : nil
        if let target { registry.focus(target) }
        dismiss()
    }

    private func dismiss() {
        isActive = false
        isDoubleTap = false
        interceptor.stop(draining: closingKey)
        closingKey = nil
        revealTimer?.invalidate()
        revealTimer = nil
        holdTimer?.invalidate()
        holdTimer = nil
        stopRepeating()
        captureTask?.cancel()
        peekTimer?.invalidate()
        peekTimer = nil
        peek.hide()
        isParked = false
        panel.ignoresMouseEvents = false
        panel.orderOut(nil)
    }

    private func selectionChanged() {
        view.highlight(selection.index)
        peekTimer?.invalidate()
        peek.hide()
        guard peekDelay > 0, isActive, windows.indices.contains(selection.index) else { return }
        let window = windows[selection.index]
        guard !window.isMinimized, window.identifier != current else { return }
        peekTimer = schedule(after: currentPeekDelay) { [weak self] in
            guard let self, self.isActive else { return }
            self.hasPeeked = true
            self.peek.show(window, below: self.panel)
        }
    }

    private func advance(by offset: Int) {
        pointerGuard.reset(at: NSEvent.mouseLocation)
        selection.advance(by: offset)
        selectionChanged()
    }

    /// Text typed while the modifier is still down arrives as symbols such as å, so it is entered by hand.
    func type(_ text: String) {
        guard isActive, !text.isEmpty, text.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value != 0x7F && !(0xF700...0xF8FF).contains($0.value) }) else { return }
        if (view.search.currentEditor() as? NSTextView)?.hasMarkedText() == true { return }
        park()
        guard isActive else { return }
        if let editor = view.search.currentEditor() {
            editor.insertText(text.lowercased())
        } else {
            view.search.stringValue += text.lowercased()
            filter(view.search.stringValue)
        }
    }

    private func filter(_ newQuery: String) {
        guard isActive, newQuery != query else { return }
        stopRepeating()
        query = newQuery
        windows = all.filter { window in
            if query.isEmpty { return true }
            let key = searchKeys[window.identifier] ?? SearchKey([window.title, window.applicationName])
            searchKeys[window.identifier] = key
            return key.matches(query)
        }
        selection = SwitcherSelection(count: windows.count, startsOnCurrent: query.isEmpty && current != nil && windows.first?.identifier == current, reversed: false)
        pointerGuard.reset(at: NSEvent.mouseLocation)
        view.resetScroll()
        layoutPanel()
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        let editor = view.search.currentEditor() as? NSTextView
        if editor?.hasMarkedText() == true { return false }
        let eventFlags = CGEventFlags(rawValue: UInt64(event.modifierFlags.rawValue))
        let isHolding = eventFlags.contains(holdFlags)
        if !isParked, !holdFlags.isEmpty, !isHolding {
            switch Int(event.keyCode) {
            case kVK_Escape:
                if !event.isARepeat {
                    closingKey = event.keyCode
                    defer { closingKey = nil }
                    dismiss()
                }
                return true
            case kVK_Return, kVK_ANSI_KeypadEnter:
                if !event.isARepeat {
                    closingKey = event.keyCode
                    defer { closingKey = nil }
                    commit()
                }
                return true
            default:
                commit()
                return false
            }
        }
        let commandModifier: NSEvent.ModifierFlags = !isParked && holdFlags.contains(.maskCommand) ? .control : .command
        if event.modifierFlags.contains(commandModifier) {
            switch Int(event.keyCode) {
            case kVK_ANSI_W: if !event.isARepeat { closeSelected() }
            case kVK_ANSI_Q: break
            default: return false
            }
            return true
        }
        let isBackwards = event.modifierFlags.contains(.shift)
        if isHolding, !holdFlags.isEmpty, isBackwards, hotKeyCodes.contains(UInt32(event.keyCode)) {
            advance(by: -1)
            return true
        }
        if [kVK_Escape, kVK_Return, kVK_ANSI_KeypadEnter].contains(Int(event.keyCode)) {
            if event.isARepeat { return true }
            closingKey = event.keyCode
            defer { closingKey = nil }
            return handlePlainKey(event, editor: editor, isHolding: isHolding, isBackwards: isBackwards)
        }
        return handlePlainKey(event, editor: editor, isHolding: isHolding, isBackwards: isBackwards)
    }

    private func handlePlainKey(_ event: NSEvent, editor: NSTextView?, isHolding: Bool, isBackwards: Bool) -> Bool {
        switch Int(event.keyCode) {
        case kVK_Escape:
            if query.isEmpty { dismiss() } else {
                view.search.stringValue = ""
                filter("")
            }
        case kVK_Tab: advance(by: isBackwards ? -1 : 1)
        case kVK_LeftArrow where query.isEmpty || !isParked:
            isDoubleTap = false
            advance(by: -1)
        case kVK_RightArrow where query.isEmpty || !isParked:
            isDoubleTap = false
            advance(by: 1)
        case kVK_UpArrow: move(rows: -1)
        case kVK_DownArrow: move(rows: 1)
        case kVK_Return, kVK_ANSI_KeypadEnter: commit()
        case kVK_Space where !isParked: park()
        case kVK_Space where query.isEmpty: break
        default:
            if isParked, !isHolding || holdFlags.isEmpty { return false }
            if Int(event.keyCode) == kVK_Delete {
                editor?.deleteBackward(nil)
            } else {
                type(event.charactersIgnoringModifiers ?? "")
            }
        }
        return true
    }

    private func move(rows: Int) {
        isDoubleTap = false
        if view.columns == 1 { return advance(by: rows) }
        pointerGuard.reset(at: NSEvent.mouseLocation)
        selection.moveRow(by: rows, columns: view.columns)
        selectionChanged()
    }

    private func closeSelected() {
        guard windows.indices.contains(selection.index), registry.close(windows[selection.index]) else { return }
        removeWindow(windows[selection.index].identifier)
    }

    private func removeWindow(_ identifier: CGWindowID) {
        all.removeAll { $0.identifier == identifier }
        if query.isEmpty { capacity = all.count }
        if let index = windows.firstIndex(where: { $0.identifier == identifier }) {
            windows.remove(at: index)
            selection.remove(at: index)
        }
        if all.isEmpty { dismiss() } else { layoutPanel() }
    }

    private func layoutPanel() {
        let size = view.load(windows, images: images, available: screen.visibleFrame.size, style: style, capacity: capacity)
        let origin = NSPoint(x: (screen.visibleFrame.midX - size.width / 2).rounded(), y: (screen.visibleFrame.midY - size.height / 2).rounded())
        let frame = NSRect(origin: origin, size: size)
        if panel.frame != frame { panel.setFrame(frame, display: false) }
        selectionChanged()
    }

    private func updateTitles() {
        guard isActive else { return }
        for window in all where registry.isClosed(window) { removeWindow(window.identifier) }
        guard isActive else { return }
        for index in windows.indices {
            guard let title = registry.title(of: windows[index].identifier), !title.isEmpty, title != windows[index].title else { continue }
            windows[index].title = title
            view.setTitle(title, at: index)
            searchKeys[windows[index].identifier] = nil
            if let position = all.firstIndex(where: { $0.identifier == windows[index].identifier }) { all[position].title = title }
        }
    }

    private func captureThumbnails() {
        captureTask?.cancel()
        let identifiers = all.filter { !$0.isMinimized }.map(\.identifier)
        let maximum = CGSize(width: SwitcherView.tileSize.width * 2, height: SwitcherView.tileSize.height * 1.5)
        captureTask = Task { [weak self, capturer] in
            await capturer.thumbnails(for: identifiers, maximumPixels: maximum) { identifier, image in
                guard let self, self.isActive else { return }
                self.images[identifier] = image
                if let index = self.windows.firstIndex(where: { $0.identifier == identifier }) { self.view.setImage(image, at: index) }
            }
        }
    }

    private func startRepeating(_ offset: Int) {
        stopRepeating()
        repeatTimer = schedule(after: 0.4) { [weak self] in
            self?.repeatTimer = self?.schedule(after: 0.09, repeats: true) { [weak self] in
                guard let self, self.isActive else { return }
                self.advance(by: offset)
            }
        }
    }

    private func stopRepeating() {
        repeatTimer?.invalidate()
        repeatTimer = nil
    }

    private func schedule(after interval: TimeInterval, repeats: Bool = false, _ body: @escaping @MainActor () -> Void) -> Timer {
        let timer = Timer(timeInterval: interval, repeats: repeats) { _ in MainActor.assumeIsolated(body) }
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }
}
