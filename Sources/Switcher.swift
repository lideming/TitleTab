import AppKit

// MARK: - List view

/// Limits how much of what's behind the glass shows through: a white window behind the dark
/// list (or the reverse) would otherwise turn it the same gray as the secondary text.
final class ListBacking: NSView {
    static var color: NSColor { .windowBackgroundColor.withAlphaComponent(0.8) }
    override func draw(_ dirty: NSRect) {
        Self.color.setFill()
        bounds.fill()
    }
}

final class ListView: NSView {
    static let rowHeight: CGFloat = 34, pad: CGFloat = 10
    /// Stronger than secondaryLabelColor. Computed, so it follows the current appearance.
    static var secondary: NSColor { .labelColor.withAlphaComponent(0.7) }
    var items: [Win] = []
    var selected = 0
    var top = 0
    var visibleRows = 1
    /// Slot number and whether the match is exact (guesses are drawn faded).
    var badge: ((Win) -> (Int, Bool)?)?
    var onHover: ((Int) -> Void)?
    var onClick: ((Int) -> Void)?

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self))
        super.updateTrackingAreas()
    }

    private func row(_ e: NSEvent) -> Int? {
        let y = convert(e.locationInWindow, from: nil).y - Self.pad
        guard y >= 0 else { return nil }
        let r = Int(y / Self.rowHeight)
        return r < visibleRows && top + r < items.count ? top + r : nil
    }
    override func mouseMoved(with e: NSEvent) { if let r = row(e) { onHover?(r) } }
    override func mouseUp(with e: NSEvent) { if let r = row(e) { onClick?(r) } }

    override func draw(_ dirty: NSRect) {
        if selected < top { top = selected }
        if selected >= top + visibleRows { top = selected - visibleRows + 1 }
        top = max(0, min(top, items.count - visibleRows))

        if items.isEmpty {
            NSAttributedString(string: "没有匹配的窗口", attributes: [
                .font: NSFont.systemFont(ofSize: 15), .foregroundColor: Self.secondary
            ]).draw(at: NSPoint(x: Self.pad + 26, y: Self.pad + 7))
        }
        let para = NSMutableParagraphStyle()
        para.lineBreakMode = .byTruncatingTail
        for i in top..<min(top + visibleRows, items.count) {
            let w = items[i]
            let r = NSRect(x: Self.pad, y: Self.pad + CGFloat(i - top) * Self.rowHeight,
                           width: bounds.width - 2 * Self.pad, height: Self.rowHeight)
            let sel = i == selected
            if sel {
                NSColor.controlAccentColor.setFill()
                NSBezierPath(roundedRect: r, xRadius: 7, yRadius: 7).fill()
            }
            let state = w.isWindowless ? "无窗口" : w.minimized ? "已最小化" : w.app.isHidden ? "已隐藏" : ""
            let dim = !state.isEmpty
            if let (slot, exact) = badge?(w) {
                let color = sel ? NSColor.white : .labelColor
                NSAttributedString(string: "\(slot)", attributes: [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 14, weight: .bold),
                    .foregroundColor: color.withAlphaComponent(exact ? 1 : 0.55)
                ]).draw(at: NSPoint(x: r.minX + 8, y: r.minY + 8))
            }
            w.app.icon?.draw(in: NSRect(x: r.minX + 26, y: r.minY + 5, width: 24, height: 24), from: .zero,
                             operation: .sourceOver, fraction: dim ? 0.5 : 1, respectFlipped: true, hints: nil)

            let name = w.app.localizedName ?? ""
            let text = NSMutableAttributedString(string: w.title.isEmpty ? name : w.title, attributes: [
                .font: NSFont.systemFont(ofSize: 15),
                .foregroundColor: sel ? NSColor.white : dim ? Self.secondary : .labelColor])
            var note = w.title.isEmpty || w.title == name ? "" : name
            if dim { note += (note.isEmpty ? "" : " · ") + state }
            let side = NSAttributedString(string: note, attributes: [
                .font: NSFont.systemFont(ofSize: 12),
                .foregroundColor: sel ? NSColor.white.withAlphaComponent(0.8) : Self.secondary])
            let sideW = min(ceil(side.size().width), 180)
            side.draw(with: NSRect(x: r.maxX - sideW - 10, y: r.minY + 10, width: sideW + 1, height: 16),
                      options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            text.addAttribute(.paragraphStyle, value: para, range: NSRange(location: 0, length: text.length))
            text.draw(with: NSRect(x: r.minX + 60, y: r.minY + 7, width: r.width - 60 - sideW - 24, height: 20),
                      options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
    }
}

// MARK: - Switcher

/// Every word must appear in the title or the app name.
func matchesSearch(_ query: String, title: String, app: String) -> Bool {
    let text = title + "\n" + app
    return query.split(whereSeparator: \.isWhitespace).allSatisfy {
        text.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]) != nil
    }
}

/// Which screen the list opens on.
enum ListScreen: String, CaseIterable {
    case activeWindow, mouse
    var label: String { self == .mouse ? "鼠标所在屏幕" : "激活窗口所在屏幕" }
    static var current: ListScreen {
        get { UserDefaults.standard.string(forKey: "listScreen").flatMap(ListScreen.init) ?? .activeWindow }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "listScreen") }
    }

    /// `focused` is the active window's id.
    func find(focused: CGWindowID?) -> NSScreen? {
        let screens = NSScreen.screens
        switch self {
        case .mouse:
            let p = NSEvent.mouseLocation
            return screens.first { NSMouseInRect(p, $0.frame, false) } ?? NSScreen.main
        case .activeWindow:
            guard let focused, let primary = screens.first,
                  let info = (CGWindowListCopyWindowInfo(.optionIncludingWindow, focused) as? [[String: Any]])?.first,
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  var r = CGRect(dictionaryRepresentation: bounds) else { return NSScreen.main }
            r.origin.y = primary.frame.height - r.maxY   // window server: top-left based
            return mostOverlapping(r, screens.map(\.frame)).map { screens[$0] } ?? NSScreen.main
        }
    }
}

func mostOverlapping(_ r: CGRect, _ frames: [CGRect]) -> Int? {
    let areas = frames.map { f in let i = f.intersection(r); return i.isNull ? 0 : i.width * i.height }
    guard let best = areas.max(), best > 0 else { return nil }
    return areas.firstIndex(of: best)
}

/// Borderless panels refuse keyboard focus by default; the search field needs it.
class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    /// Takes keyboard focus without activating TitleTab. (Plain `KeyPanel()` would be a titled window.)
    convenience init(level: NSWindow.Level) {
        self.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        self.level = level
    }
}

final class Switcher: NSObject, NSTextFieldDelegate {
    private static let fieldHeight: CGFloat = 44

    private let store: WindowStore
    private let pins = PinStore()
    private let panel: NSPanel
    private let preview: Preview
    let view = ListView()
    let field = NSTextField()
    /// While set, receives the next key presses instead of the switcher (settings window).
    var recorder: ((Int64, CGEventFlags) -> Void)?
    /// Most recently used order, kept stable while the list is open.
    private var base: [Win] = []
    private(set) var active = false
    /// Search mode: the list stays open without holding the modifier.
    private(set) var searching = false
    /// The modifier has been down ever since search was opened; typed keys must ignore it.
    private var stillHolding = false
    private var searchTop: CGFloat = 0
    /// Chosen when the list opens, so it doesn't jump between screens afterwards.
    private var screen: NSScreen?
    private var timer: Timer?
    private var tap: CFMachPort?

    init(store: WindowStore, panel: KeyPanel = KeyPanel(level: .popUpMenu)) {
        self.store = store
        self.panel = panel
        preview = Preview(below: panel.level)
        super.init()
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        let bg = NSVisualEffectView()
        bg.material = .popover
        bg.state = .active
        bg.wantsLayer = true
        bg.layer?.cornerRadius = 14
        bg.layer?.masksToBounds = true
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 18)
        field.placeholderString = "搜索窗口"
        field.cell?.isScrollable = true
        field.isHidden = true
        field.delegate = self
        let backing = ListBacking(frame: bg.bounds)
        backing.autoresizingMask = [.width, .height]
        bg.addSubview(backing)
        bg.addSubview(view)
        bg.addSubview(field)
        NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: panel, queue: nil) { [weak self] _ in
            if self?.searching == true { self?.finish(commit: false) }
        }
        panel.contentView = bg
        view.badge = { [weak self] w in self?.pins.slot(of: w.id).map { ($0.0, $0.1.exact) } }
        view.onHover = { [weak self] in self?.select($0) }
        view.onClick = { [weak self] in self?.select($0); self?.finish(commit: true) }
        store.onChange = { [weak self] in
            guard let self else { return }
            self.pins.update(self.store.sorted().map(\.candidate))
            self.merge()
        }
    }

    func start() -> Bool {
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue | 1 << CGEventType.flagsChanged.rawValue)
        let callback: CGEventTapCallBack = { _, type, event, ctx in
            let me = Unmanaged<Switcher>.fromOpaque(ctx!).takeUnretainedValue()
            return me.handle(type, event) ? nil : Unmanaged.passUnretained(event)
        }
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                          eventsOfInterest: mask, callback: callback,
                                          userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
        self.tap = tap
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
        return true
    }

    /// Returns true to swallow the event.
    func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return false
        }
        let flags = event.flags, keys = Shortcuts.current
        if type == .flagsChanged {
            if !flags.contains(keys.hold) {
                stillHolding = false
                if active && !searching { finish(commit: true) }
            }
            return false
        }
        let key = event.getIntegerValueField(.keyboardEventKeycode)
        let shift = flags.contains(.maskShift)
        let repeating = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        if let recorder {
            if !repeating { recorder(key, flags) }
            return true
        }
        if !active {
            guard keys.isTrigger(key, flags) else { return false }
            open(backwards: shift)
            return true
        }
        if searching {
            if keys.isTrigger(key, flags) {
                step(shift ? -1 : 1, wrap: !repeating)
                return true
            }
            if stillHolding {
                if repeating && key == keys.key(.search) { return true }
                event.flags = flags.subtracting(keys.hold)   // so ⌘A types "a"
            }
            return false   // the search field handles the rest, including input methods
        }
        switch key {
        case keys.trigger: step(shift ? -1 : 1, wrap: !repeating)
        case 125, keys.key(.down): step(1, wrap: !repeating)
        case 126, 50, keys.key(.up): step(-1, wrap: !repeating)   // up, `
        case 53: finish(commit: false)                            // esc
        case 36, 76: finish(commit: true)                         // return, enter
        case _ where repeating: break
        case keys.key(.search): startSearch()
        case keys.key(.minimize): if let w = current { store.minimize(w) }
        case keys.key(.close): if let w = current { store.close(w) }
        case keys.key(.quit): if let w = current { store.quit(w) }
        default:
            if let slot = Shortcuts.digits[key] { shift ? pin(slot) : jump(slot) }
        }
        return true
    }

    private var current: Win? {
        view.items.indices.contains(view.selected) ? view.items[view.selected] : nil
    }

    // MARK: Search

    private func startSearch() {
        layout()
        searchTop = panel.frame.maxY + Self.fieldHeight
        searching = true
        stillHolding = true
        field.stringValue = ""
        field.isHidden = false
        layout()
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(field)
    }

    func controlTextDidChange(_ n: Notification) {
        guard searching, (field.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
        view.items = arranged()
        view.selected = 0
        view.top = 0
        layout()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        switch command {
        case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.insertTab(_:)): step(1, wrap: true)
        case #selector(NSResponder.moveUp(_:)), #selector(NSResponder.insertBacktab(_:)): step(-1, wrap: true)
        case #selector(NSResponder.insertNewline(_:)): if current != nil { finish(commit: true) }
        case #selector(NSResponder.cancelOperation(_:)): finish(commit: false)
        default: return false
        }
        return true
    }

    private func pin(_ slot: Int) {
        guard let w = current else { return }
        pins.toggle(slot, w.candidate, base.map(\.candidate))
        view.items = arranged()
        view.selected = view.items.firstIndex { $0.id == w.id } ?? 0
        view.needsDisplay = true
    }

    /// Pinned rows first by number (0 comes after 9, as on the keyboard), then the rest.
    private func arranged() -> [Win] {
        let base = searching ? self.base.filter {
            matchesSearch(field.stringValue, title: $0.title, app: $0.app.localizedName ?? "")
        } : self.base
        var rank: [CGWindowID: Int] = [:]
        for (slot, m) in pins.matches { rank[m.id] = slot == 0 ? 10 : slot }
        return base.filter { rank[$0.id] != nil }.sorted { rank[$0.id]! < rank[$1.id]! }
            + base.filter { rank[$0.id] == nil }
    }

    private func jump(_ slot: Int) {
        if let m = pins.matches[slot], let i = view.items.firstIndex(where: { $0.id == m.id }) {
            view.selected = i
            finish(commit: true)
        } else if let p = pins.pins[slot], pins.matches[slot] == nil,
                  let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: p.app) {
            finish(commit: false)   // not running: launch it
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    private func open(backwards: Bool) {
        base = store.sorted()
        pins.update(base.map(\.candidate))
        view.items = arranged()
        store.refreshNow()
        guard !base.isEmpty else { return }
        active = true
        screen = ListScreen.current.find(focused: store.focused)
        preview.begin()
        view.top = 0
        // Start on the previous window, wherever pinning has put it.
        let previous = base[base[0].id == store.focused && base.count > 1 ? 1 : 0].id
        view.selected = backwards ? view.items.count - 1 : view.items.firstIndex { $0.id == previous } ?? 0
        let opened = Date()
        // Also catches a key release the tap missed (e.g. during secure input).
        timer = Timer(timeInterval: 0.03, repeats: true) { [weak self] _ in
            guard let self, self.active, !self.searching else { return }
            if !CGEventSource.flagsState(.combinedSessionState).contains(Shortcuts.current.hold) {
                self.finish(commit: true)
            } else if !self.panel.isVisible, Date().timeIntervalSince(opened) > 0.08 {
                self.layout()   // a quick tap switches without flashing the list
                self.panel.orderFrontRegardless()
            }
        }
        RunLoop.main.add(timer!, forMode: .common)
    }

    private func finish(commit: Bool) {
        guard active else { return }
        active = false
        searching = false
        timer?.invalidate()
        panel.orderOut(nil)
        field.isHidden = true
        preview.end(delay: commit ? 0.1 : 0)
        if commit, let w = current { store.focus(w) }
    }

    private func select(_ i: Int) {
        guard active, i != view.selected else { return }
        view.selected = i
        view.needsDisplay = true
        if panel.isVisible { updatePreview() }
    }

    private func updatePreview() {
        func window(_ i: Int) -> Win? {
            view.items.indices.contains(i) && !view.items[i].isWindowless ? view.items[i] : nil
        }
        preview.show(window(view.selected), next: [window(view.selected + 1), window(view.selected - 1)].compactMap { $0 })
    }

    private func step(_ d: Int, wrap: Bool) {
        let n = view.items.count
        guard n > 0 else { return }
        let next = view.selected + d
        select(wrap ? (next + n) % n : max(0, min(n - 1, next)))
    }

    /// Fold a fresh window list into the open one without reordering it under the user.
    private func merge() {
        guard active else { return }
        let fresh = store.sorted()
        let byID = Dictionary(fresh.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let old = Set(base.map(\.id))
        let selectedID = current?.id
        base = base.compactMap { byID[$0.id] } + fresh.filter { !old.contains($0.id) }
        view.items = arranged()
        guard !base.isEmpty else { return finish(commit: false) }
        view.selected = view.items.firstIndex { $0.id == selectedID } ?? max(0, min(view.selected, view.items.count - 1))
        if panel.isVisible { layout() }
    }

    private func layout() {
        guard let screen = screen ?? NSScreen.main ?? NSScreen.screens.first else { return }
        let area = screen.visibleFrame
        let fit = Int((area.height * 0.85 - 2 * ListView.pad) / ListView.rowHeight)
        view.visibleRows = max(1, min(view.items.count, fit))
        let size = NSSize(width: min(680, area.width * 0.8),
                          height: CGFloat(view.visibleRows) * ListView.rowHeight + 2 * ListView.pad)
        let height = size.height + (searching ? Self.fieldHeight : 0)
        // While searching, the top edge stays put as the results shrink and grow.
        let y = searching ? min(searchTop, area.maxY) - height : area.midY - height / 2
        panel.setFrame(NSRect(x: area.midX - size.width / 2, y: y, width: size.width, height: height), display: true)
        view.frame = NSRect(origin: .zero, size: size)
        field.frame = NSRect(x: 36, y: size.height - 2, width: size.width - 60, height: 26)
        updatePreview()
        view.needsDisplay = true
    }
}

