import AppKit
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let store = WindowStore()
    private lazy var switcher = Switcher(store: store)
    private lazy var settings = SettingsWindow(switcher: switcher)
    private var statusItem: NSStatusItem!
    private let stateItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let settingsItem = NSMenuItem(title: "设置快捷键…", action: #selector(showSettings), keyEquivalent: "")
    private let loginItem = NSMenuItem(title: "登录时启动", action: #selector(toggleLogin), keyEquivalent: "")
    private var running = false

    func applicationDidFinishLaunching(_ n: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "list.bullet.rectangle", accessibilityDescription: "TitleTab")
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        stateItem.isEnabled = false
        settingsItem.target = self
        loginItem.target = self
        menu.addItem(stateItem)
        menu.addItem(.separator())
        menu.addItem(settingsItem)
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
        stateItem.title = running ? "\(Shortcuts.current.triggerName) 切换窗口" : "等待系统授权…"
        settingsItem.isEnabled = running   // recording keys needs the event tap
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
    }

    @objc private func showSettings() { settings.show() }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch { NSAlert(error: error).runModal() }
    }
}

let app = NSApplication.shared

// Diagnostic: per-app window counts, no titles.
if CommandLine.arguments.contains("--list") {
    print("accessibility:", AXIsProcessTrusted())
    let store = WindowStore()
    store.logTiming = true
    store.onChange = {
        for (name, w) in Dictionary(grouping: store.windows, by: { $0.app.localizedName ?? "?" }).sorted(by: { $0.key < $1.key }) {
            print("\(name): \(w.filter { !$0.isWindowless }.count) (titled \(w.filter { !$0.title.isEmpty }.count), minimized \(w.filter(\.minimized).count))")
        }
        exit(0)
    }
    store.refreshNow()
    RunLoop.main.run()
}

let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
