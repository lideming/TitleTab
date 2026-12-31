import AppKit

/// Drives the switcher with synthetic events and fake windows; nothing appears on screen.
private final class FakeStore: WindowStore {
    var list: [Win] = []
    var log: [String] = []
    override func sorted() -> [Win] { list }
    override func refreshNow() {}
    override func focus(_ w: Win) { log.append("focus \(w.title)") }
    override func close(_ w: Win) { log.append("close \(w.title)") }
    override func minimize(_ w: Win) { log.append("minimize \(w.title)") }
    override func quit(_ w: Win) { log.append("quit \(w.title)") }
}

private final class HiddenPanel: KeyPanel {
    override func orderFrontRegardless() {}
    override func makeKeyAndOrderFront(_ sender: Any?) {}
}

func testEligibleApps() {
    let me = getpid()
    let running = NSWorkspace.shared.runningApplications
    let filtered = eligibleApps(running, excluding: me)
    check("eligible apps keep only regular apps other than TitleTab",
          filtered.allSatisfy { $0.activationPolicy == .regular && $0.processIdentifier != me && !$0.isTerminated })
    let regularCount = running.filter { $0.activationPolicy == .regular && $0.processIdentifier != me && !$0.isTerminated }.count
    check("eligible apps match the regular-app count", filtered.count == regularCount)
    check("accessory Stats is excluded by activationPolicy",
          !filtered.contains { $0.bundleIdentifier == "eu.exelban.Stats" })
}

func testSwitcher() {
    _ = NSApplication.shared
    let store = FakeStore()
    store.list = ["Inbox", "main.swift — TitleTab", "周报 2026", "README"].enumerated().map { i, t in
        Win(id: CGWindowID(i + 1), app: .current, ax: AXUIElementCreateApplication(getpid()), title: t, minimized: false)
    }
    let panel = HiddenPanel(level: .popUpMenu)
    let s = Switcher(store: store, panel: panel)
    /// For eyeballing the layout: build/<name>.png
    func snapshot(_ name: String) {
        let v = panel.contentView!
        v.appearance = NSAppearance(named: .darkAqua)
        guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "build/\(name).png"))
    }
    func press(_ key: Int64, _ flags: CGEventFlags = .maskCommand) -> (swallowed: Bool, flags: CGEventFlags) {
        let e = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(key), keyDown: true)!
        e.flags = flags
        return (s.handle(.keyDown, e), e.flags)
    }
    func release() {
        let e = CGEvent(source: nil)!
        e.flags = []
        _ = s.handle(.flagsChanged, e)
    }
    func type(_ text: String) {
        s.field.stringValue = text
        s.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
    }
    func command(_ c: Selector) { _ = s.control(s.field, textView: NSTextView(), doCommandBy: c) }
    let tab: Int64 = 48, j: Int64 = 38, k: Int64 = 40, sKey: Int64 = 1, a: Int64 = 0
    Shortcuts.current = Shortcuts()

    check("plain tab passes through", !press(tab, []).swallowed && !s.active)
    check("⌘⌥Tab is not the trigger", !press(tab, [.maskCommand, .maskAlternate]).swallowed)
    _ = press(tab); _ = press(j); _ = press(j); _ = press(k); release()
    check("j/k move, release focuses", store.log == ["focus main.swift — TitleTab"] && !s.active)

    store.log = []
    _ = press(tab); _ = press(46); _ = press(13); _ = press(12); _ = press(53)
    check("m minimizes, w closes, q quits, esc cancels", store.log == ["minimize Inbox", "close Inbox", "quit Inbox"] && !s.active)

    store.log = []
    _ = press(tab); _ = press(sKey)
    let typed = press(a)
    check("typing with ⌘ still down becomes plain text", s.searching && !typed.swallowed && !typed.flags.contains(.maskCommand))
    release()
    check("search survives releasing ⌘", s.active && s.searching && store.log.isEmpty)
    check("later ⌘ shortcuts are left alone", press(a).flags.contains(.maskCommand))
    type("i")
    snapshot("search")
    check("panel is borderless and the search field fits", panel.styleMask == [.borderless, .nonactivatingPanel]
          && panel.contentView!.bounds.contains(s.field.frame))
    type("title MAIN")
    check("search matches all words", s.view.items.map(\.title) == ["main.swift — TitleTab"])
    type("zzz"); command(#selector(NSResponder.insertNewline(_:)))
    check("return with no results does nothing", s.active && s.view.items.isEmpty)
    type("周报"); command(#selector(NSResponder.insertNewline(_:)))
    check("return focuses the result", store.log == ["focus 周报 2026"] && !s.active)
    _ = press(tab)
    check("next open shows everything", s.view.items.count == 4 && !s.searching)
    _ = press(sKey); command(#selector(NSResponder.cancelOperation(_:)))
    check("esc leaves search", !s.active)

    for r in [0, 20, 52] {
        let ctx = CGContext(data: nil, width: 400, height: 300, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.addPath(CGPath(roundedRect: CGRect(x: 0, y: 0, width: 400, height: 300), cornerWidth: CGFloat(r), cornerHeight: CGFloat(r), transform: nil))
        ctx.fillPath()
        check("corner radius \(r) is read from the picture", abs(cornerRadius(of: ctx.makeImage()!) - CGFloat(r)) < 5)
    }

    let area = CGRect(x: 10, y: 20, width: 400, height: 300)
    check("matching picture fills the window", fitted(CGSize(width: 800, height: 601), in: area) == area)
    check("other proportions are centered, not stretched",
          fitted(CGSize(width: 800, height: 400), in: area) == CGRect(x: 10, y: 70, width: 400, height: 200))

    let screens = [CGRect(x: 0, y: 0, width: 1512, height: 982), CGRect(x: 1512, y: -183, width: 2560, height: 1440)]
    check("list opens on the screen holding most of the window",
          mostOverlapping(CGRect(x: 1400, y: 100, width: 800, height: 600), screens) == 1
          && mostOverlapping(CGRect(x: 100, y: 100, width: 800, height: 600), screens) == 0
          && mostOverlapping(CGRect(x: 9000, y: 0, width: 10, height: 10), screens) == nil)
    check("every list screen setting resolves", ListScreen.allCases.allSatisfy { $0.find(focused: nil) != nil })

    check("a minimized window with tabs is one row", backgroundTabs(offscreen: [82, 81, 80], onSpace: [82, 90]) == [81, 80])
    check("nothing is dropped when Spaces can't be read", backgroundTabs(offscreen: [82, 81], onSpace: []).isEmpty)
    check("app keeps its rank after closing its windows", replacing([5, 7, 6, 8], [7: 99, 8: 99]) == [5, 99, 6])

    // Worst case: the glass itself is fully white in dark mode, fully black in light mode.
    for (name, glass) in [(NSAppearance.Name.darkAqua, 1.0), (.aqua, 0.0)] {
        var ratio = 0.0
        NSAppearance(named: name)!.performAsCurrentDrawingAppearance {
            func over(_ c: NSColor, _ below: [Double]) -> [Double] {
                let c = c.usingColorSpace(.sRGB)!, a = Double(c.alphaComponent)
                return zip([c.redComponent, c.greenComponent, c.blueComponent], below).map { Double($0) * a + $1 * (1 - a) }
            }
            func luminance(_ c: [Double]) -> Double {
                let l = c.map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
                return 0.2126 * l[0] + 0.7152 * l[1] + 0.0722 * l[2]
            }
            let back = over(ListBacking.color, [glass, glass, glass])
            let a = luminance(back), b = luminance(over(ListView.secondary, back))
            ratio = (max(a, b) + 0.05) / (min(a, b) + 0.05)
        }
        check("gray text stays readable on any background, \(name.rawValue): \(String(format: "%.1f", ratio))", ratio >= 4)
    }

    var c = Shortcuts()
    check("trigger needs a modifier", c.setTrigger(tab, []) != nil)
    check("trigger can't take a list key", c.setTrigger(j, .maskAlternate) != nil)
    check("duplicate and fixed keys are refused", c.set(.up, j) != nil && c.set(.up, 18) != nil && c.set(.up, tab) != nil)
    check("valid changes are accepted", c.setTrigger(49, .maskAlternate) == nil && c.set(.down, 45) == nil)
    Shortcuts.current = c
    check("custom trigger replaces the default", !press(tab).swallowed && press(49, .maskAlternate).swallowed && s.active)
    _ = press(45, .maskAlternate); store.log = []; release()
    check("custom list key works", store.log == ["focus main.swift — TitleTab"])
    let saved = try? JSONDecoder().decode(Shortcuts.self, from: JSONEncoder().encode(c))
    check("shortcuts survive saving", saved == c && c.triggerName == "⌥空格")
    var got: Int64?
    s.recorder = { key, _ in got = key }
    check("recorder takes keys first", press(tab).swallowed && got == tab && !s.active)
    UserDefaults.standard.removeObject(forKey: "shortcuts")
}
