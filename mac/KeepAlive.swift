import AppKit

/// macOS captures app-drawn motion at 30 fps unless something drawn by the system itself is also moving.
/// This runs a tiny, almost invisible system animation in a screen corner so that capture stays at 60 fps.
final class KeepAlive {
    private var window: NSWindow?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var running = false

    func start() {
        DispatchQueue.main.async { [self] in
            guard !running else { return }
            running = true
            show()
            // macOS can drop the animation at these moments.
            let ws = NSWorkspace.shared.notificationCenter, app = NotificationCenter.default
            for (c, n) in [(ws, NSWorkspace.activeSpaceDidChangeNotification), (ws, NSWorkspace.screensDidWakeNotification),
                           (app, NSApplication.didUnhideNotification), (app, NSApplication.didChangeScreenParametersNotification)] {
                observers.append((c, c.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in self?.show() }))
            }
        }
    }

    /// Call when capture has slowed down.
    func restart() { DispatchQueue.main.async { if self.running { self.show() } } }

    func stop() {
        DispatchQueue.main.async { [self] in
            running = false
            for (c, o) in observers { c.removeObserver(o) }
            observers = []
            window?.close()
            window = nil
        }
    }

    private func show() {
        guard let sc = NSScreen.screens.first else { return }
        // Only a non-activating panel may appear over another app's full-screen space.
        let w = NSPanel(contentRect: NSRect(x: sc.frame.minX, y: sc.frame.minY, width: 4, height: 2), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = false
        w.ignoresMouseEvents = true
        w.isReleasedWhenClosed = false
        w.hidesOnDeactivate = false
        w.canHide = false   // stays when MacCast itself is hidden
        w.isExcludedFromWindowsMenu = true
        w.level = .screenSaver
        w.collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let v = w.contentView!
        v.wantsLayer = true
        let dot = CALayer()
        dot.frame = CGRect(x: 0, y: 0, width: 2, height: 2)
        dot.backgroundColor = NSColor(white: 0.5, alpha: 0.02).cgColor
        v.layer!.addSublayer(dot)
        let a = CABasicAnimation(keyPath: "position.x")
        a.fromValue = 0; a.toValue = 4; a.duration = 0.5; a.autoreverses = true; a.repeatCount = .infinity
        a.isRemovedOnCompletion = false
        dot.add(a, forKey: "move")
        w.orderFrontRegardless()
        window?.close()
        window = w
    }
}
