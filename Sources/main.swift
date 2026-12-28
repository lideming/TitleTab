import AppKit
import ScreenCaptureKit
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let store = WindowStore()
    private lazy var switcher = Switcher(store: store)
    private lazy var settings = SettingsWindow(switcher: switcher)
    private var statusItem: NSStatusItem!
    private let stateItem = NSMenuItem(title: "", action: #selector(openPermission), keyEquivalent: "")
    private let settingsItem = NSMenuItem(title: "设置快捷键…", action: #selector(showSettings), keyEquivalent: "")
    private let previewItem = NSMenuItem(title: "", action: #selector(togglePreview), keyEquivalent: "")
    private let screenItem = NSMenuItem(title: "列表显示在", action: nil, keyEquivalent: "")
    private let loginItem = NSMenuItem(title: "登录时启动", action: #selector(toggleLogin), keyEquivalent: "")
    private var running = false

    func applicationDidFinishLaunching(_ n: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "list.bullet.rectangle", accessibilityDescription: "TitleTab")
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        stateItem.target = self
        settingsItem.target = self
        previewItem.target = self
        loginItem.target = self
        menu.addItem(stateItem)
        menu.addItem(.separator())
        menu.addItem(settingsItem)
        menu.addItem(previewItem)
        let screens = NSMenu()
        for s in ListScreen.allCases {
            let item = NSMenuItem(title: s.label, action: #selector(chooseScreen(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = s.rawValue
            screens.addItem(item)
        }
        screenItem.submenu = screens
        menu.addItem(screenItem)
        menu.addItem(loginItem)
        menu.addItem(NSMenuItem(title: "退出 TitleTab", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        statusItem.menu = menu

        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
        waitForPermission()
    }

    private func waitForPermission() {
        if AXIsProcessTrusted(), switcher.start() {
            store.start()
            running = true
            NSLog("TitleTab: ready")
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.waitForPermission() }
        }
    }

    func menuWillOpen(_ menu: NSMenu) {
        stateItem.title = running ? "\(Shortcuts.current.triggerName) 切换窗口" : "等待授权，点这里打开设置…"
        stateItem.isEnabled = !running
        settingsItem.isEnabled = running   // recording keys needs the event tap
        previewItem.title = Preview.enabled && !Preview.allowed ? "预览所选窗口（等待录屏授权）" : "预览所选窗口"
        previewItem.state = Preview.enabled ? .on : .off
        for item in screenItem.submenu!.items {
            item.state = item.representedObject as? String == ListScreen.current.rawValue ? .on : .off
        }
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
    }

    @objc private func showSettings() { settings.show() }

    @objc private func openPermission() {
        // On macOS 27.3+ this is the "System & App Protection Override" page.
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }

    @objc private func chooseScreen(_ item: NSMenuItem) {
        if let s = (item.representedObject as? String).flatMap(ListScreen.init) { ListScreen.current = s }
    }

    @objc private func togglePreview() {
        Preview.enabled.toggle()
        guard Preview.enabled, !Preview.allowed, !CGRequestScreenCaptureAccess() else { return }
        let alert = NSAlert()
        alert.messageText = "预览窗口需要录屏权限"
        alert.informativeText = "在「系统设置 > 隐私与安全性」的录屏页面允许 TitleTab，然后退出并重新打开它。画面只用于预览，列表关闭后即丢弃。"
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch { NSAlert(error: error).runModal() }
    }
}

let app = NSApplication.shared

// For install.sh.
if CommandLine.arguments.contains("--trusted") {
    print(AXIsProcessTrusted())
    exit(0)
}

// Diagnostic: per-app window counts, no titles.
if CommandLine.arguments.contains("--list") {
    print("accessibility:", AXIsProcessTrusted())
    let store = WindowStore()
    store.logTiming = true
    store.onChange = {
        for (name, w) in Dictionary(grouping: store.windows, by: { $0.app.localizedName ?? "?" }).sorted(by: { $0.key < $1.key }) {
            print("\(name): \(w.filter { !$0.isWindowless }.count) (titled \(w.filter { !$0.title.isEmpty }.count), minimized \(w.filter(\.minimized).count))")
        }
        print("screen capture allowed:", Preview.allowed)
        guard Preview.allowed else { exit(0) }
        Task { @MainActor in
            var began = Date()
            func lap() -> Int { defer { began = Date() }; return Int(Date().timeIntervalSince(began) * 1000) }
            let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
            print("  window lookup: \(lap()) ms")
            for w in store.windows where !w.isWindowless {
                _ = lap()
                let image = await Preview.capture(w, content?.windows.first { $0.windowID == w.id })
                print("  \(w.app.localizedName ?? "?")\(w.isOffscreen ? " (offscreen, restores to \(w.frame))" : ""): \(image.map { "\($0.width)x\($0.height), corner \(Int(cornerRadius(of: $0))) px" } ?? "failed"), \(lap()) ms")
            }
            exit(0)
        }
    }
    store.refreshNow()
    RunLoop.main.run()
}

let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
