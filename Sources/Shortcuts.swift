import AppKit
import Carbon.HIToolbox

/// User-configurable keys. Keys are physical key codes.
struct Shortcuts: Codable, Equatable {
    /// Keys used while the list is open.
    enum Action: String, Codable, CaseIterable {
        case down, up, search, minimize, close, quit
        var label: String {
            switch self {
            case .down: "向下"
            case .up: "向上"
            case .search: "搜索"
            case .minimize: "最小化 / 还原"
            case .close: "关闭窗口"
            case .quit: "退出 App"
            }
        }
    }

    static let allModifiers: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl]
    /// Key codes of the 1...9, 0 row.
    static let digits: [Int64: Int] = [18: 1, 19: 2, 20: 3, 21: 4, 23: 5, 22: 6, 26: 7, 28: 8, 25: 9, 29: 0]
    /// Always available in the list: esc, return, enter, down, up, `
    private static let fixed: Set<Int64> = [53, 36, 76, 125, 126, 50]

    private var modifiers = CGEventFlags.maskCommand.rawValue
    private(set) var trigger: Int64 = 48   // tab
    private var keys: [String: Int64] = [:]
    private static let defaults: [Action: Int64] = [.down: 38, .up: 40, .search: 1, .minimize: 46, .close: 13, .quit: 12]   // J K S M W Q

    /// Modifiers held to keep the list open. Shift is not one of them: it reverses.
    var hold: CGEventFlags { CGEventFlags(rawValue: modifiers) }
    func key(_ a: Action) -> Int64 { keys[a.rawValue] ?? Self.defaults[a]! }
    func action(for key: Int64) -> Action? { Action.allCases.first { self.key($0) == key } }

    func isTrigger(_ key: Int64, _ flags: CGEventFlags) -> Bool {
        key == trigger && flags.intersection(Self.allModifiers) == hold
    }

    /// Both setters return a message when the key can't be used.
    mutating func setTrigger(_ key: Int64, _ flags: CGEventFlags) -> String? {
        let mods = flags.intersection(Self.allModifiers)
        if mods.isEmpty { return "需要包含 ⌘、⌥ 或 ⌃" }
        if let a = action(for: key) { return "\(keyName(key)) 已用于「\(a.label)」" }
        if Self.digits[key] != nil || (Self.fixed.contains(key) && key != 50) { return "\(keyName(key)) 是列表里的固定按键" }
        modifiers = mods.rawValue
        trigger = key
        return nil
    }

    mutating func set(_ a: Action, _ key: Int64) -> String? {
        if let other = action(for: key), other != a { return "\(keyName(key)) 已用于「\(other.label)」" }
        if key == trigger || Self.digits[key] != nil || Self.fixed.contains(key) { return "\(keyName(key)) 是列表里的固定按键" }
        keys[a.rawValue] = key
        return nil
    }

    var triggerName: String {
        (hold.contains(.maskControl) ? "⌃" : "") + (hold.contains(.maskAlternate) ? "⌥" : "")
            + (hold.contains(.maskCommand) ? "⌘" : "") + keyName(trigger)
    }

    static var current: Shortcuts = {
        UserDefaults.standard.data(forKey: "shortcuts").flatMap { try? JSONDecoder().decode(Shortcuts.self, from: $0) } ?? Shortcuts()
    }() {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(current), forKey: "shortcuts") }
    }
}

func keyName(_ key: Int64) -> String {
    let special: [Int64: String] = [
        48: "Tab", 49: "空格", 36: "↩", 76: "⌤", 51: "⌫", 117: "⌦", 53: "Esc", 123: "←", 124: "→", 125: "↓", 126: "↑",
        115: "Home", 119: "End", 116: "PgUp", 121: "PgDn", 122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6",
        98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12"]
    if let s = special[key] { return s }
    guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
          let p = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return "键\(key)" }
    let data = Unmanaged<CFData>.fromOpaque(p).takeUnretainedValue() as Data
    var dead: UInt32 = 0, length = 0
    var chars = [UniChar](repeating: 0, count: 4)
    data.withUnsafeBytes {
        _ = UCKeyTranslate($0.bindMemory(to: UCKeyboardLayout.self).baseAddress!, UInt16(key), UInt16(kUCKeyActionDisplay), 0,
                           UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, chars.count, &length, &chars)
    }
    let s = String(utf16CodeUnits: chars, count: length).trimmingCharacters(in: .whitespacesAndNewlines)
    return s.isEmpty ? "键\(key)" : s.uppercased()
}

// MARK: - Settings window

final class SettingsWindow: NSObject, NSWindowDelegate {
    private let switcher: Switcher
    private var window: NSWindow!
    private let message = NSTextField(labelWithString: "")
    private var buttons: [NSButton] = []
    /// 0 is the trigger, then `Shortcuts.Action.allCases`.
    private var recording: Int?

    init(switcher: Switcher) {
        self.switcher = switcher
        super.init()
        let labels = ["打开列表 / 下一个"] + Shortcuts.Action.allCases.map(\.label)
        let rows: [[NSView]] = labels.enumerated().map { i, text in
            let b = NSButton(title: "", target: self, action: #selector(record(_:)))
            b.tag = i
            b.widthAnchor.constraint(equalToConstant: 140).isActive = true
            buttons.append(b)
            return [NSTextField(labelWithString: text), b]
        }
        let grid = NSGridView(views: rows)
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        message.textColor = .secondaryLabelColor
        let reset = NSButton(title: "恢复默认", target: self, action: #selector(reset))
        let stack = NSStackView(views: [grid, message, reset])
        stack.orientation = .vertical
        stack.spacing = 14
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 30, bottom: 20, right: 30)
        stack.widthAnchor.constraint(greaterThanOrEqualToConstant: 380).isActive = true

        window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: true)
        window.title = "TitleTab 快捷键"
        window.isReleasedWhenClosed = false
        window.contentView = stack
        window.delegate = self
    }

    func show() {
        stop()
        window.setContentSize(window.contentView!.fittingSize)
        if !window.isVisible { window.center() }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    private func stop(_ text: String = "点按钮后按下新的按键。除第一项外，都在列表打开时使用。") {
        recording = nil
        switcher.recorder = nil
        message.stringValue = text
        let s = Shortcuts.current
        buttons[0].title = s.triggerName
        for (i, a) in Shortcuts.Action.allCases.enumerated() { buttons[i + 1].title = keyName(s.key(a)) }
    }

    @objc private func record(_ sender: NSButton) {
        let same = recording == sender.tag
        stop()
        if same { return }
        recording = sender.tag
        sender.title = "按下按键…"
        message.stringValue = "按 Esc 取消"
        // Through the event tap, so that ⌘Tab and other system shortcuts can be recorded.
        switcher.recorder = { [weak self] key, flags in self?.recorded(key, flags) }
    }

    private func recorded(_ key: Int64, _ flags: CGEventFlags) {
        guard let i = recording else { return }
        if key == 53 { return stop() }
        var s = Shortcuts.current
        let error = i == 0 ? s.setTrigger(key, flags) : s.set(Shortcuts.Action.allCases[i - 1], key)
        if let error {
            NSSound.beep()
            message.stringValue = error
        } else {
            Shortcuts.current = s
            stop()
        }
    }

    @objc private func reset() {
        Shortcuts.current = Shortcuts()
        stop()
    }

    func windowDidResignKey(_ n: Notification) { stop() }
    func windowWillClose(_ n: Notification) { stop() }
}
