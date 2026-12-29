import AppKit
import ApplicationServices

// MARK: - Private APIs (no public way to handle windows on other Spaces)

private let skyLight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)

private func sym<T>(_ name: String, _ type: T.Type) -> T? {
    let p = dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) ?? dlsym(skyLight, name)
    return p.map { unsafeBitCast($0, to: type) }
}

private enum Private {
    static let windowID = sym("_AXUIElementGetWindow",
        (@convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError).self)
    static let elementFromToken = sym("_AXUIElementCreateWithRemoteToken",
        (@convention(c) (CFData) -> Unmanaged<AXUIElement>?).self)
    static let connection = sym("CGSMainConnectionID", (@convention(c) () -> Int32).self)
    static let spacesForWindows = sym("CGSCopySpacesForWindows",
        (@convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?).self)
    static let captureWindows = sym("CGSHWCaptureWindowList",
        (@convention(c) (Int32, UnsafePointer<CGWindowID>, Int32, UInt32) -> Unmanaged<CFArray>?).self)
    static let processForPID = sym("GetProcessForPID",
        (@convention(c) (pid_t, UnsafeMutableRawPointer) -> OSStatus).self)
    static let setFront = sym("_SLPSSetFrontProcessWithOptions",
        (@convention(c) (UnsafeMutableRawPointer, CGWindowID, UInt32) -> CGError).self)
    static let postEvent = sym("SLPSPostEventRecordTo",
        (@convention(c) (UnsafeMutableRawPointer, UnsafeMutablePointer<UInt8>) -> CGError).self)
}

/// `othersOnly` leaves out the Spaces currently showing.
private func isOnSpace(_ id: CGWindowID, othersOnly: Bool) -> Bool {
    guard let conn = Private.connection, let f = Private.spacesForWindows,
          let spaces = f(conn(), othersOnly ? 6 : 7, [NSNumber(value: id)] as CFArray)?.takeRetainedValue() else { return false }
    return CFArrayGetCount(spaces) > 0
}

/// The window server keeps the last picture of minimized and hidden windows, which ScreenCaptureKit can't reach.
func captureOffscreenWindow(_ id: CGWindowID) -> CGImage? {
    guard let conn = Private.connection, let f = Private.captureWindows else { return nil }
    var id = id
    let options: UInt32 = 1 << 11 | 1 << 8   // ignore the clip shape, best resolution
    return (f(conn(), &id, 1, options)?.takeRetainedValue() as? [CGImage])?.first
}

// MARK: - Accessibility helpers

private func attr<T>(_ e: AXUIElement, _ name: String) -> T? {
    var v: CFTypeRef?
    guard AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success else { return nil }
    return v as? T
}

private func element(_ e: AXUIElement, _ name: String) -> AXUIElement? {
    var v: CFTypeRef?
    guard AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success,
          let v, CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
    return (v as! AXUIElement)
}

/// Top-left based, like the window server. Minimized windows report where they will be restored.
private func frame(_ e: AXUIElement) -> CGRect {
    var rect = CGRect.zero
    var v: CFTypeRef?
    if AXUIElementCopyAttributeValue(e, kAXPositionAttribute as CFString, &v) == .success, let v,
       CFGetTypeID(v) == AXValueGetTypeID() { AXValueGetValue(v as! AXValue, .cgPoint, &rect.origin) }
    v = nil
    if AXUIElementCopyAttributeValue(e, kAXSizeAttribute as CFString, &v) == .success, let v,
       CFGetTypeID(v) == AXValueGetTypeID() { AXValueGetValue(v as! AXValue, .cgSize, &rect.size) }
    return rect
}

private func windowID(_ e: AXUIElement) -> CGWindowID? {
    var id: CGWindowID = 0
    guard Private.windowID?(e, &id) == .success, id != 0 else { return nil }
    return id
}

private func isNormalWindow(_ e: AXUIElement) -> Bool {
    let sub: String? = attr(e, kAXSubroleAttribute)
    return sub == kAXStandardWindowSubrole || sub == kAXDialogSubrole
}

/// kAXWindows only covers the current Space; elsewhere we probe element ids by hand.
private func probeWindows(pid: pid_t, wanted: Set<CGWindowID>) -> [CGWindowID: AXUIElement] {
    guard let create = Private.elementFromToken else { return [:] }
    var found: [CGWindowID: AXUIElement] = [:]
    let deadline = Date().addingTimeInterval(0.2)
    var token = Data(count: 20)
    token.replaceSubrange(0..<4, with: withUnsafeBytes(of: pid) { Data($0) })
    token.replaceSubrange(8..<12, with: withUnsafeBytes(of: Int32(0x636f636f)) { Data($0) })
    for i in UInt64(0)..<2000 {
        token.replaceSubrange(12..<20, with: withUnsafeBytes(of: i) { Data($0) })
        if let e = create(token as CFData)?.takeRetainedValue(),
           let id = windowID(e), wanted.contains(id), found[id] == nil, isNormalWindow(e) {
            found[id] = e
            if found.count == wanted.count { break }
        }
        if Date() > deadline { break }
    }
    return found
}

private func isOnScreen(_ id: CGWindowID) -> Bool {
    let info = CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]]
    return info?.first?[kCGWindowIsOnscreen as String] as? Bool ?? false
}

/// Moves the rank of replaced ids to their replacement, keeping the most recent one.
func replacing(_ recent: [CGWindowID], _ map: [CGWindowID: CGWindowID]) -> [CGWindowID] {
    var seen = Set<CGWindowID>()
    return recent.map { map[$0] ?? $0 }.filter { seen.insert($0).inserted }
}

/// kAXWindows lists every native tab of a minimized window; only the selected one belongs to a Space.
func backgroundTabs(offscreen: [CGWindowID], onSpace: Set<CGWindowID>) -> Set<CGWindowID> {
    onSpace.isEmpty ? [] : Set(offscreen).subtracting(onSpace)   // empty: Spaces can't be read, keep all
}

// MARK: - Window list

/// A window, or a running app without any (then `id` is synthetic and `ax` is the app).
struct Win {
    static func appID(_ pid: pid_t) -> CGWindowID { 0x8000_0000 | CGWindowID(pid) }
    var isWindowless: Bool { id & 0x8000_0000 != 0 }
    var candidate: PinCandidate {
        PinCandidate(id: id, pid: app.processIdentifier,
                     app: app.bundleIdentifier ?? app.bundleURL?.path ?? app.localizedName ?? "", title: title)
    }

    let id: CGWindowID
    let app: NSRunningApplication
    let ax: AXUIElement
    let title: String
    let minimized: Bool
    var frame = CGRect.zero   // only set for off-screen windows
    var isOffscreen: Bool { minimized || app.isHidden }
}

func eligibleApps(_ apps: [NSRunningApplication], excluding pid: pid_t) -> [NSRunningApplication] {
    apps.filter { $0.activationPolicy == .regular && $0.processIdentifier != pid && !$0.isTerminated }
}

class WindowStore {
    /// Main thread only.
    private(set) var windows: [Win] = []
    private(set) var focused: CGWindowID?
    private var recent: [CGWindowID] = []
    private var observers: [pid_t: AXObserver] = [:]
    private var refreshPending = false
    var onChange: (() -> Void)?

    /// All AX calls run off the main thread: a hung app must not stall the event tap.
    private let queue = DispatchQueue(label: "titletab.ax", qos: .userInteractive)
    /// Separate, so focusing never waits for a slow enumeration.
    private let actions = DispatchQueue(label: "titletab.actions", qos: .userInteractive, attributes: .concurrent)
    var logTiming = false
    /// Queue only.
    private var known: [CGWindowID: AXUIElement] = [:]
    private var probeFailures: [CGWindowID: Int] = [:]
    private var previous: [pid_t: [Win]] = [:]

    init() {
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.5)
    }

    func start() {
        let onScreen = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], 0) as? [[String: Any]] ?? []
        recent = onScreen.filter { $0[kCGWindowLayer as String] as? Int == 0 }
            .compactMap { $0[kCGWindowNumber as String] as? CGWindowID }

        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            if let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
                self?.updateFocus(app.processIdentifier)
            }
            self?.refresh()
        }
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
                     NSWorkspace.activeSpaceDidChangeNotification] {
            nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.refresh() }
        }
        refreshNow()
        if let app = NSWorkspace.shared.frontmostApplication { updateFocus(app.processIdentifier) }
    }

    /// Most recently used first.
    func sorted() -> [Win] {
        var rank: [CGWindowID: Int] = [:]
        for (i, id) in recent.enumerated() { rank[id] = i }
        return windows.enumerated().sorted {
            (rank[$0.element.id] ?? .max, $0.offset) < (rank[$1.element.id] ?? .max, $1.offset)
        }.map(\.element)
    }

    private func bump(_ id: CGWindowID) {
        recent.removeAll { $0 == id }
        recent.insert(id, at: 0)
    }

    private func updateFocus(_ pid: pid_t) {
        actions.async {
            let id = element(AXUIElementCreateApplication(pid), kAXFocusedWindowAttribute).flatMap(windowID)
            DispatchQueue.main.async {
                guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }
                self.focused = id ?? Win.appID(pid)
                self.bump(self.focused!)
            }
        }
    }

    func refresh() {
        guard !refreshPending else { return }
        refreshPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { self.refreshNow() }
    }

    func refreshNow() {
        refreshPending = false
        let me = getpid()
        let apps = eligibleApps(NSWorkspace.shared.runningApplications, excluding: me)
        observe(apps)
        queue.async {
            let list = self.collect(apps)
            DispatchQueue.main.async {
                let old = self.windows
                self.windows = list
                let ids = Set(list.map(\.id))
                // An app that closed its last window keeps its place in the order.
                let windowless = Set(list.filter(\.isWindowless).map(\.id))
                var gone: [CGWindowID: CGWindowID] = [:]
                for w in old where !ids.contains(w.id) && windowless.contains(Win.appID(w.app.processIdentifier)) {
                    gone[w.id] = Win.appID(w.app.processIdentifier)
                }
                self.recent = replacing(self.recent, gone)
                self.focused = self.focused.map { gone[$0] ?? $0 }
                self.recent.removeAll { !ids.contains($0) && $0 != self.focused }
                self.onChange?()
            }
        }
    }

    private func collect(_ candidates: [NSRunningApplication]) -> [Win] {
        let info = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], 0) as? [[String: Any]] ?? []
        var cgIDs: [pid_t: Set<CGWindowID>] = [:]
        var alive = Set<CGWindowID>()
        for w in info where w[kCGWindowLayer as String] as? Int == 0 {
            guard let id = w[kCGWindowNumber as String] as? CGWindowID,
                  let pid = w[kCGWindowOwnerPID as String] as? pid_t else { continue }
            alive.insert(id)
            let b = w[kCGWindowBounds as String] as? [String: Double] ?? [:]
            if (b["Width"] ?? 0) >= 100, (b["Height"] ?? 0) >= 50, (w[kCGWindowAlpha as String] as? Double ?? 1) > 0 {
                cgIDs[pid, default: []].insert(id)
            }
        }
        // Skip windowless helpers (WebKit processes etc.), which often time out.
        let apps = candidates.filter { cgIDs[$0.processIdentifier] != nil }
        known = known.filter { alive.contains($0.key) }
        probeFailures = probeFailures.filter { alive.contains($0.key) }

        let known = self.known, failures = self.probeFailures, previous = self.previous
        var results = [[Win]](repeating: [], count: apps.count)
        var failed: [CGWindowID] = []
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: apps.count) { i in
            let app = apps[i], pid = app.processIdentifier
            var elements: [CGWindowID: AXUIElement] = [:]
            var order: [CGWindowID] = []
            let began = Date()
            var value: CFTypeRef?
            let status = AXUIElementCopyAttributeValue(AXUIElementCreateApplication(pid), kAXWindowsAttribute as CFString, &value)
            defer {
                if self.logTiming {
                    let ms = Int(Date().timeIntervalSince(began) * 1000)
                    lock.lock(); print("  \(app.localizedName ?? "?"): \(ms) ms, status \(status.rawValue)"); lock.unlock()
                }
            }
            if status == .cannotComplete {   // unresponsive: keep what we had
                let kept = (previous[pid] ?? []).filter { alive.contains($0.id) }
                lock.lock(); results[i] = kept; lock.unlock()
                return
            }
            let direct = value as? [AXUIElement] ?? []
            var seen = Set<CGWindowID>()
            for e in direct {
                guard let id = windowID(e), seen.insert(id).inserted, isNormalWindow(e) else { continue }
                elements[id] = e
                order.append(id)
            }
            // Background native tabs and most closed windows belong to no Space. Some apps (WeChat) keep
            // closed ones on theirs, but kAXWindows would list a real window of the current Space.
            let othersOnly = !app.isHidden
            let elsewhere = (cgIDs[pid] ?? []).subtracting(seen).filter { isOnSpace($0, othersOnly: othersOnly) }
            var missing = Set<CGWindowID>()
            for id in elsewhere.sorted() {
                if let e = known[id] {
                    elements[id] = e
                    order.append(id)
                } else if failures[id, default: 0] < 3 {
                    missing.insert(id)
                }
            }
            if !missing.isEmpty {
                let found = probeWindows(pid: pid, wanted: missing)
                for (id, e) in found { elements[id] = e; order.append(id) }
                lock.lock(); failed += missing.subtracting(found.keys); lock.unlock()
            }
            let wins = order.map { id -> Win in
                let e = elements[id]!
                let title: String = attr(e, kAXTitleAttribute) ?? ""
                let minimized = attr(e, kAXMinimizedAttribute) ?? false
                return Win(id: id, app: app, ax: e, title: title, minimized: minimized,
                           frame: minimized || app.isHidden ? frame(e) : .zero)
            }
            let tabs = backgroundTabs(offscreen: wins.filter(\.isOffscreen).map(\.id),
                                      onSpace: Set(order.filter { isOnSpace($0, othersOnly: false) }))
            lock.lock(); results[i] = wins.filter { !tabs.contains($0.id) }; lock.unlock()
        }
        for id in failed { probeFailures[id, default: 0] += 1 }
        let all = results.flatMap { $0 }
        for w in all { self.known[w.id] = w.ax }
        self.previous = Dictionary(grouping: all, by: { $0.app.processIdentifier })
        let windowless = candidates.filter {
            $0.activationPolicy == .regular && !$0.isTerminated && self.previous[$0.processIdentifier] == nil
        }
        return all + windowless.map {
            Win(id: Win.appID($0.processIdentifier), app: $0,
                ax: AXUIElementCreateApplication($0.processIdentifier), title: "", minimized: false)
        }
    }

    // MARK: Observers

    private func observe(_ apps: [NSRunningApplication]) {
        let pids = Set(apps.map(\.processIdentifier))
        for (pid, o) in observers where !pids.contains(pid) {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(o), .commonModes)
            observers[pid] = nil
        }
        for pid in pids where observers[pid] == nil {
            var o: AXObserver?
            let callback: AXObserverCallback = { _, e, name, ctx in
                let store = Unmanaged<WindowStore>.fromOpaque(ctx!).takeUnretainedValue()
                var pid: pid_t = 0
                AXUIElementGetPid(e, &pid)
                if name as String != kAXWindowCreatedNotification { store.updateFocus(pid) }
                store.refresh()
            }
            guard AXObserverCreate(pid, callback, &o) == .success, let o else { continue }
            observers[pid] = o
            CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(o), .commonModes)
            let ctx = Unmanaged.passUnretained(self).toOpaque()
            actions.async {
                let e = AXUIElementCreateApplication(pid)
                var ok = true
                for n in [kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification, kAXWindowCreatedNotification] {
                    if AXObserverAddNotification(o, e, n as CFString, ctx) == .cannotComplete { ok = false }
                }
                // Apps that are still launching are not ready yet: retry on the next refresh.
                if !ok { DispatchQueue.main.async { if self.observers[pid] === o { self.observers[pid] = nil } } }
            }
        }
    }

    // MARK: Actions

    func focus(_ w: Win) {
        bump(w.id)
        focused = w.id
        if w.isWindowless { return reopen(w.app) }
        actions.async {
            if self.isClosed(w) { return self.reopen(w.app) }
            // A window closed on another Space can't be told apart beforehand.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                guard self.focused == w.id, !w.app.isTerminated, !isOnScreen(w.id),
                      NSWorkspace.shared.frontmostApplication?.processIdentifier == w.app.processIdentifier else { return }
                self.reopen(w.app)
            }
            if w.app.isHidden { w.app.unhide() }
            if w.minimized { AXUIElementSetAttributeValue(w.ax, kAXMinimizedAttribute as CFString, kCFBooleanFalse) }
            var psn = [UInt32](repeating: 0, count: 2)
            if let getPSN = Private.processForPID, let setFront = Private.setFront, let post = Private.postEvent,
               getPSN(w.app.processIdentifier, &psn) == noErr {
                _ = setFront(&psn, w.id, 0x200)
                // Synthetic window-server records that make this exact window key.
                var bytes = [UInt8](repeating: 0, count: 0x100)
                bytes[0x04] = 0xf8
                bytes[0x3a] = 0x10
                withUnsafeBytes(of: w.id) { for (i, b) in $0.enumerated() { bytes[0x3c + i] = b } }
                for i in 0x20..<0x30 { bytes[i] = 0xff }
                bytes[0x08] = 0x01; _ = post(&psn, &bytes)
                bytes[0x08] = 0x02; _ = post(&psn, &bytes)
            } else {
                w.app.activate()
            }
            AXUIElementPerformAction(w.ax, kAXRaiseAction as CFString)
        }
    }

    /// Like a Dock click: activates and lets the app reopen a window.
    private func reopen(_ app: NSRunningApplication) {
        if let url = app.bundleURL {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        } else {
            app.activate()
        }
        // The system doesn't always grant the activation above.
        var psn = [UInt32](repeating: 0, count: 2)
        if let getPSN = Private.processForPID, let setFront = Private.setFront, getPSN(app.processIdentifier, &psn) == noErr {
            _ = setFront(&psn, 0, 0x100)
        }
    }

    /// The list can be older than the last close, which sends no notification.
    private func isClosed(_ w: Win) -> Bool {
        guard !w.app.isHidden, !isOnSpace(w.id, othersOnly: true),
              let list: [AXUIElement] = attr(AXUIElementCreateApplication(w.app.processIdentifier), kAXWindowsAttribute) else { return false }
        return !list.contains { windowID($0) == w.id }
    }

    func quit(_ w: Win) {
        // The list refreshes on the termination notification; Finder would just relaunch.
        if w.app.bundleIdentifier != "com.apple.finder" { w.app.terminate() }
    }

    /// Toggles: pressing again restores the window.
    func minimize(_ w: Win) {
        guard !w.isWindowless else { return }
        actions.async {
            AXUIElementSetAttributeValue(w.ax, kAXMinimizedAttribute as CFString, w.minimized ? kCFBooleanFalse : kCFBooleanTrue)
            for delay in [0.0, 0.6] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { self.refresh() }
            }
        }
    }

    func close(_ w: Win) {
        guard !w.isWindowless else { return }
        actions.async {
            if let b = element(w.ax, kAXCloseButtonAttribute) { AXUIElementPerformAction(b, kAXPressAction as CFString) }
            for delay in [0.1, 0.6] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { self.refresh() }
            }
        }
    }
}

