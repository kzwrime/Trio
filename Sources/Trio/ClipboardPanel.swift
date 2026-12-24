import AppKit
import Carbon.HIToolbox
import ImageIO
import TrioCore

@MainActor
private final class ClipboardRow: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("ClipboardRow")
    private let icon = NSImageView()
    private let title = NSTextField.label(size: 13)
    private let detail = NSTextField.label(size: 11, color: .secondaryLabelColor)
    private let hint = NSTextField.label(size: 11, color: .tertiaryLabelColor)
    private let pin = NSImageView()
    private static let formatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.unitsStyle = .short
        return formatter
    }()

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        title.maximumNumberOfLines = 2
        title.cell?.wraps = true
        title.cell?.truncatesLastVisibleLine = true
        title.lineBreakMode = .byCharWrapping
        hint.alignment = .right
        icon.wantsLayer = true
        icon.layer?.cornerRadius = 6
        icon.layer?.masksToBounds = true
        icon.contentTintColor = .secondaryLabelColor
        pin.image = NSImage(systemSymbolName: "pin.fill", accessibilityDescription: "已固定")
        pin.contentTintColor = .controlAccentColor
        for view in [icon, title, detail, hint, pin] { addSubview(view) }
    }

    required init?(coder: NSCoder) { nil }

    func configure(_ entry: ClipboardEntry, position: Int, thumbnail: NSImage?) {
        let symbol = switch entry.kind {
        case .text: "text.alignleft"
        case .image: "photo"
        case .files: "doc"
        }
        icon.image = thumbnail ?? NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 15, weight: .regular))
        icon.imageScaling = thumbnail == nil ? .scaleNone : .scaleProportionallyUpOrDown
        title.stringValue = entry.kind == .image ? "图片" : entry.preview
        let time = Date().timeIntervalSince(entry.createdAt) < 5 ? "刚刚" : Self.formatter.localizedString(for: entry.createdAt, relativeTo: Date())
        detail.stringValue = [entry.sourceName, time].compactMap { $0 }.joined(separator: " · ")
        hint.stringValue = position < 9 ? "⌘\(position + 1)" : ""
        pin.isHidden = !entry.isPinned
        needsLayout = true
    }

    override func layout() {
        super.layout()
        icon.frame = NSRect(x: 10, y: (bounds.height - 40) / 2, width: 40, height: 40)
        let trailing: CGFloat = 44
        let width = bounds.width - 60 - trailing
        let titleHeight = min(34, title.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: 34)).height ?? 17)
        let top = (bounds.height - titleHeight - 17) / 2
        title.frame = NSRect(x: 60, y: top, width: width, height: titleHeight)
        detail.frame = NSRect(x: 60, y: top + titleHeight + 2, width: width, height: 15)
        hint.frame = NSRect(x: bounds.width - trailing, y: 12, width: trailing - 12, height: 15)
        pin.frame = NSRect(x: bounds.width - 26, y: bounds.height - 27, width: 14, height: 14)
    }
}

private final class RoundedRow: NSTableRowView {
    override var isEmphasized: Bool { get { false } set {} }
    override func drawSelection(in dirtyRect: NSRect) {
        Appearance.selection.setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 0, dy: 1), xRadius: 12, yRadius: 12).fill()
    }
}

@MainActor
final class ClipboardPanelController: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    private static let size = NSSize(width: 440, height: 520)
    private let service: ClipboardService
    private let panel = OverlayPanel(level: .popUpMenu)
    private let content = NSView(frame: NSRect(origin: .zero, size: ClipboardPanelController.size))
    private let search = NSTextField()
    private let table = NSTableView()
    private let empty = NSTextField.label(size: 13, color: .secondaryLabelColor)
    private let footer = NSTextField.label(size: 11, color: .tertiaryLabelColor)
    private var entries: [ClipboardEntry] = []
    private var thumbnails: [UUID: NSImage] = [:]
    private var targetProcess: pid_t?
    var onPin: ((ClipboardEntry) -> Void)?

    init(service: ClipboardService) {
        self.service = service
        super.init()
        buildInterface()
        panel.sharingType = .none
        panel.onKeyEquivalent = { [weak self] in self?.handleCommand($0) ?? false }
        panel.onResignKey = { [weak self] in self?.close() }
        service.onChange = { [weak self] in
            guard let self, self.panel.isVisible else { return }
            self.reload(keepingSelection: true)
        }
    }

    func prewarm() {
        guard !panel.isVisible else { return }
        entries = (0..<8).compactMap { ClipboardEntry(items: [["public.utf8-plain-text": Data("预热 \($0)".utf8)]], sourceName: "Trio") }
        table.reloadData()
        panel.setFrame(NSRect(origin: NSScreen.underMouse.visibleFrame.origin, size: Self.size), display: true)
        panel.prewarm()
        entries = []
        table.reloadData()
    }

    func toggle(eventTime: TimeInterval) {
        if panel.isVisible { return close() }
        targetProcess = NSWorkspace.shared.frontmostApplication?.processIdentifier
        search.stringValue = ""
        reload(keepingSelection: false)
        footer.stringValue = AXIsProcessTrusted() ? "↩ 粘贴   ⇧↩ 纯文本   ⌘P 固定   ⌘⌫ 删除" : "↩ 拷贝（授予辅助功能权限后可直接粘贴）"
        let visible = NSScreen.underMouse.visibleFrame
        let origin = NSPoint(x: (visible.midX - Self.size.width / 2).rounded(), y: (visible.midY - Self.size.height / 2 + visible.height * 0.06).rounded())
        panel.setFrame(NSRect(origin: origin, size: Self.size), display: true)
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(search)
        LatencyMeter.shared.record(.clipboard, since: eventTime)
    }

    var narrowestRow: CGFloat {
        (0..<table.numberOfRows).compactMap { table.view(atColumn: 0, row: $0, makeIfNecessary: false)?.frame.width }.min() ?? 0
    }

    func close() {
        guard panel.isVisible else { return }
        panel.orderOut(nil)
        entries = []
        thumbnails = [:]
        table.reloadData()
    }

    private func buildInterface() {
        let glyph = NSImageView(image: NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)!)
        glyph.contentTintColor = .secondaryLabelColor
        glyph.frame = NSRect(x: 20, y: Self.size.height - 42, width: 18, height: 18)
        search.frame = NSRect(x: 46, y: Self.size.height - 43, width: Self.size.width - 66, height: 21)
        search.isBordered = false
        search.drawsBackground = false
        search.focusRingType = .none
        search.font = .systemFont(ofSize: 15)
        search.placeholderString = "搜索剪贴板"
        search.delegate = self

        let scroll = NSScrollView(frame: NSRect(x: 8, y: 34, width: Self.size.width - 16, height: Self.size.height - 90))
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.documentView = table
        let column = NSTableColumn(identifier: .init("entry"))
        column.width = scroll.frame.width
        column.resizingMask = .autoresizingMask
        table.frame.size.width = scroll.frame.width
        table.addTableColumn(column)
        table.headerView = nil
        table.backgroundColor = .clear
        table.style = .plain
        table.rowHeight = 62
        table.intercellSpacing = .zero
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked)
        table.refusesFirstResponder = true
        table.menu = contextMenu()
        table.setAccessibilityLabel("剪贴板历史")

        empty.frame = NSRect(x: 20, y: Self.size.height / 2, width: Self.size.width - 40, height: 20)
        empty.alignment = .center
        footer.frame = NSRect(x: 20, y: 11, width: Self.size.width - 40, height: 15)
        footer.alignment = .center
        for view in [glyph, search, scroll, empty, footer] { content.addSubview(view) }
        panel.contentView = Appearance.surface(containing: content, cornerRadius: 24)
    }

    private func contextMenu() -> NSMenu {
        let menu = NSMenu()
        for (title, action) in [
            ("粘贴", #selector(menuPaste)), ("粘贴为纯文本", #selector(menuPastePlain)), ("贴到屏幕", #selector(menuPinToScreen)),
            ("固定或取消固定", #selector(menuTogglePin)), ("删除", #selector(menuDelete)),
        ] {
            menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
        }
        return menu
    }

    private func reload(keepingSelection: Bool) {
        let selected = keepingSelection && entries.indices.contains(table.selectedRow) ? entries[table.selectedRow].id : nil
        let previousRow = table.selectedRow
        entries = service.history.matching(search.stringValue)
        table.reloadData()
        empty.isHidden = !entries.isEmpty
        empty.stringValue = !search.stringValue.isEmpty ? "没有匹配的内容" : service.isRecording ? "拷贝的内容会出现在这里" : "剪贴板记录已暂停"
        guard !entries.isEmpty else { return }
        let row = selected.flatMap { identifier in entries.firstIndex { $0.id == identifier } } ?? (keepingSelection ? min(max(previousRow, 0), entries.count - 1) : 0)
        select(row)
    }

    private func select(_ row: Int) {
        guard !entries.isEmpty else { return }
        let row = min(max(row, 0), entries.count - 1)
        table.selectRowIndexes([row], byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    private func paste(_ row: Int, plainTextOnly: Bool = false) {
        guard entries.indices.contains(row) else { return }
        let entry = entries[row]
        let target = targetProcess
        close()
        service.write(entry, plainTextOnly: plainTextOnly)
        if let target { PasteCommand.send(to: target) }
    }

    private func handleCommand(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .option, .control]) == .command else { return false }
        if let number = event.charactersIgnoringModifiers.flatMap(Int.init), (1...9).contains(number) {
            paste(number - 1)
            return true
        }
        guard entries.indices.contains(table.selectedRow) else { return false }
        if Int(event.keyCode) == kVK_Delete {
            service.remove(entries[table.selectedRow].id)
            return true
        }
        if event.charactersIgnoringModifiers == "p" {
            service.togglePin(entries[table.selectedRow].id)
            return true
        }
        return false
    }

    private var actionRow: Int { table.clickedRow >= 0 ? table.clickedRow : table.selectedRow }
    @objc private func clicked() { if table.clickedRow >= 0 { paste(table.clickedRow) } }
    @objc private func menuPaste() { paste(actionRow) }
    @objc private func menuPastePlain() { paste(actionRow, plainTextOnly: true) }
    @objc private func menuTogglePin() { if entries.indices.contains(actionRow) { service.togglePin(entries[actionRow].id) } }
    @objc private func menuDelete() { if entries.indices.contains(actionRow) { service.remove(entries[actionRow].id) } }
    @objc private func menuPinToScreen() {
        guard entries.indices.contains(actionRow) else { return }
        let entry = entries[actionRow]
        close()
        onPin?(entry)
    }

    func controlTextDidChange(_ notification: Notification) { reload(keepingSelection: false) }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveUp(_:)): select(table.selectedRow - 1)
        case #selector(NSResponder.moveDown(_:)): select(table.selectedRow + 1)
        case #selector(NSResponder.scrollPageUp(_:)), #selector(NSResponder.pageUp(_:)): select(table.selectedRow - 7)
        case #selector(NSResponder.scrollPageDown(_:)), #selector(NSResponder.pageDown(_:)): select(table.selectedRow + 7)
        case #selector(NSResponder.insertNewline(_:)): paste(table.selectedRow, plainTextOnly: NSApp.currentEvent?.modifierFlags.contains(.shift) == true)
        case #selector(NSResponder.cancelOperation(_:)): close()
        default: return false
        }
        return true
    }

    func numberOfRows(in tableView: NSTableView) -> Int { entries.count }
    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { RoundedRow() }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = tableView.makeView(withIdentifier: ClipboardRow.identifier, owner: nil) as? ClipboardRow ?? ClipboardRow()
        let entry = entries[row]
        cell.configure(entry, position: row, thumbnail: thumbnails[entry.id])
        if entry.kind == .image, thumbnails[entry.id] == nil { loadThumbnail(entry) }
        return cell
    }

    private func loadThumbnail(_ entry: ClipboardEntry) {
        guard let data = entry.imageData else { return }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 96] as CFDictionary
            guard let source = CGImageSourceCreateWithData(data as CFData, nil), let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return }
            DispatchQueue.main.async {
                guard let self, self.panel.isVisible, let row = self.entries.firstIndex(where: { $0.id == entry.id }) else { return }
                self.thumbnails[entry.id] = NSImage(cgImage: image, size: .zero)
                self.table.reloadData(forRowIndexes: [row], columnIndexes: [0])
            }
        }
    }
}
