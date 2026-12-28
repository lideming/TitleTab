import AppKit
import ScreenCaptureKit

/// Shows a picture of the selected window at its real position, under the list.
/// Pictures live in memory only while the list is open.
final class Preview {
    static var enabled: Bool {
        get { UserDefaults.standard.bool(forKey: "preview") }
        set { UserDefaults.standard.set(newValue, forKey: "preview") }
    }
    /// macOS caches this per process: a new grant may need a relaunch.
    static var allowed: Bool { CGPreflightScreenCaptureAccess() }

    private let panel: NSPanel
    private let border = CALayer()
    private var windows: [CGWindowID: SCWindow] = [:]
    private var images: [CGWindowID: CGImage] = [:]
    private var failed = Set<CGWindowID>()
    private var selected: CGWindowID?
    private var upcoming: [CGWindowID] = []
    private var capturing = false
    /// Changes whenever the list opens or closes, so late results are dropped.
    private var session = 0
    private var active = false

    init(below level: NSWindow.Level) {
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = NSWindow.Level(level.rawValue - 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        let view = NSView()
        view.wantsLayer = true
        view.layer?.contentsGravity = .resize
        border.borderWidth = 5
        border.borderColor = NSColor(srgbRed: 0.44, green: 0.7, blue: 1, alpha: 0.95).cgColor
        view.layer?.addSublayer(border)
        panel.contentView = view
    }

    func begin() {
        close()
        guard Self.enabled, Self.allowed else { return }
        active = true
        let current = session
        Task { @MainActor in
            let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
            guard current == self.session else { return }
            self.windows = Dictionary((content?.windows ?? []).map { ($0.windowID, $0) }, uniquingKeysWith: { a, _ in a })
            self.pump()
        }
    }

    /// `next` are captured ahead of time, so moving to them shows a picture at once.
    func show(_ id: CGWindowID?, next: [CGWindowID]) {
        guard active else { return }
        selected = id
        upcoming = next
        if let id, images[id] != nil { display(id) } else { panel.orderOut(nil) }
        pump()
    }

    /// `delay` covers the moment until the real window has come to the front.
    func end(delay: TimeInterval) {
        guard active else { return }
        active = false
        session += 1
        let current = session
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            if current == self.session { self.close() }
        }
    }

    private func close() {
        session += 1
        active = false
        panel.orderOut(nil)
        panel.contentView?.layer?.contents = nil
        windows = [:]
        images = [:]
        failed = []
        selected = nil
        upcoming = []
    }

    private func pump() {
        guard active, !capturing else { return }
        let wanted = ([selected].compactMap { $0 } + upcoming).first { images[$0] == nil && !failed.contains($0) && windows[$0] != nil }
        guard let id = wanted, let window = windows[id] else { return }
        capturing = true
        let current = session
        Task { @MainActor in
            let image = try? await Self.capture(window)
            self.capturing = false
            if current == self.session {
                if let image { self.images[id] = image } else { self.failed.insert(id) }
                if image != nil, id == self.selected { self.display(id) }
            }
            self.pump()
        }
    }

    static func capture(_ window: SCWindow) async throws -> CGImage {
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let config = SCStreamConfiguration()
        config.width = max(1, Int(filter.contentRect.width * CGFloat(filter.pointPixelScale)))
        config.height = max(1, Int(filter.contentRect.height * CGFloat(filter.pointPixelScale)))
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    private func display(_ id: CGWindowID) {
        guard let image = images[id], let frame = windows[id]?.frame, let primary = NSScreen.screens.first,
              let layer = panel.contentView?.layer else { return }
        // Window-server coordinates start at the top left of the primary screen.
        let rect = NSRect(x: frame.minX, y: primary.frame.height - frame.maxY, width: frame.width, height: frame.height)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        panel.setFrame(rect, display: false)
        layer.contents = image
        border.frame = CGRect(origin: .zero, size: rect.size)
        border.cornerRadius = cornerRadius(of: image) * rect.width / CGFloat(image.width)
        CATransaction.commit()
        panel.orderFrontRegardless()
        panel.invalidateShadow()
    }
}

/// Corner radius in pixels, read from the transparent corner of a window picture.
func cornerRadius(of image: CGImage) -> CGFloat {
    let n = min(64, image.width, image.height)
    var alpha = [UInt8](repeating: 0, count: n * n)
    guard let corner = image.cropping(to: CGRect(x: 0, y: 0, width: n, height: n)),
          let context = CGContext(data: &alpha, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue)
    else { return 0 }
    context.draw(corner, in: CGRect(x: 0, y: 0, width: n, height: n))
    // A circular corner of radius r meets the diagonal at r * (1 - 1/√2).
    var d = 0
    while d < n, alpha[d * n + d] <= 127 { d += 1 }
    if d == n { return 0 }
    return CGFloat(d) / (1 - 1 / CGFloat(2).squareRoot())
}
