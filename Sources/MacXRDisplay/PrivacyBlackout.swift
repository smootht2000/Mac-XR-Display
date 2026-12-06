import AppKit

/// Covers the Mac's own (physical, non-glasses) displays with a black window so nobody nearby can
/// read them while you work in the glasses. The overlay ignores the mouse, so the trackpad and
/// keyboard keep working; it's only a cover, so the Mac screen stays on underneath. The windows
/// belong to this process: they vanish when the app quits or crashes.
final class PrivacyBlackout {
    private var windows: [CGDirectDisplayID: NSWindow] = [:]

    var isShowing: Bool { !windows.isEmpty }
    /// The Mac displays currently covered.
    var coveredDisplays: Set<CGDirectDisplayID> { Set(windows.keys) }

    /// Show a cover on every physical display except the glasses, or remove all covers.
    func update(active: Bool, glasses: CGDirectDisplayID?) {
        guard active, let glasses else { clear(); return }
        var wanted = Set<CGDirectDisplayID>()
        for screen in NSScreen.screens {
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
                  id != glasses, !VirtualDisplayManager.isVirtual(id) else { continue }
            wanted.insert(id)
            if windows[id] == nil { Log.info("Privacy blackout: covering display \(id) \(screen.frame)") }
            let w = windows[id] ?? makeWindow()
            windows[id] = w
            if w.frame != screen.frame { w.setFrame(screen.frame, display: true) }
            if !w.isVisible { w.orderFrontRegardless() }
        }
        if wanted.isEmpty { Log.info("Privacy blackout: no Mac display found to cover (screens: \(NSScreen.screens.count))") }
        for (id, w) in windows where !wanted.contains(id) {
            w.orderOut(nil)
            windows[id] = nil
        }
    }

    func clear() {
        windows.values.forEach { $0.orderOut(nil) }
        windows.removeAll()
    }

    private func makeWindow() -> NSWindow {
        let w = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.backgroundColor = .black
        w.isOpaque = true
        w.hasShadow = false
        w.level = .screenSaver
        w.ignoresMouseEvents = true
        w.sharingType = .none
        w.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        return w
    }
}
