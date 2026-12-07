import AVFoundation
import AppKit
import Vision

/// Hand control through the glasses' own camera (XREAL Aura: a standard UVC camera, firmware 16.1.03 and older).
///
/// The hand is a relative pointer, like a trackpad in the air: moving your hand moves the cursor, a pinch
/// (thumb tip to index tip) presses the left button and opening the fingers releases it, so a quick pinch
/// clicks and pinch-and-move drags. Nothing is sent unless the hand is seen; only the glasses' camera is
/// ever opened, never the Mac's own.
///
/// Posting mouse events needs the Accessibility permission.
final class HandTracker: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    /// Cursor travel in points for a hand movement across the whole camera width.
    var gain: CGFloat = 2600

    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "macxr.hands", qos: .userInteractive)
    private var running = false

    // Touched only on `queue`.
    private var smoothed: CGPoint?
    private var lastSeen: TimeInterval = 0
    private var pinched = false
    private var cursorPos = CGPoint.zero
    private var frames = 0, hands = 0, windowStart: TimeInterval = 0

    /// Pinch closes below this fraction of the hand's size, opens above the larger one (hysteresis).
    static let pinchClose: CGFloat = 0.28, pinchOpen: CGFloat = 0.45

    func setEnabled(_ on: Bool) {
        if on { start() } else { stop() }
    }

    private func start() {
        guard !running else { return }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: open()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] ok in
                DispatchQueue.main.async { ok ? self?.open() : Log.error("Hand tracking: camera access was refused (System Settings → Privacy & Security → Camera)") }
            }
        default: Log.error("Hand tracking: camera access is off for Mac XR Display (System Settings → Privacy & Security → Camera)")
        }
    }

    /// The glasses' camera, by USB vendor (XREAL 0x3318 = 13080) or name. Never falls back to another camera.
    static func glassesCamera() -> AVCaptureDevice? {
        let all = AVCaptureDevice.DiscoverySession(deviceTypes: [.external, .builtInWideAngleCamera], mediaType: .video, position: .unspecified).devices
        if let d = all.first(where: { $0.modelID.contains("VendorID_13080") || $0.localizedName.localizedCaseInsensitiveContains("xreal")
                                       || $0.localizedName.localizedCaseInsensitiveContains("aura") }) { return d }
        Log.error("Hand tracking: no XREAL camera found. Cameras seen: " + (all.isEmpty ? "none" : all.map { "\($0.localizedName) [\($0.modelID)]" }.joined(separator: ", ")))
        return nil
    }

    private func open() {
        guard !running, let device = Self.glassesCamera(), let input = try? AVCaptureDeviceInput(device: device) else { return }
        session.beginConfiguration()
        if session.canSetSessionPreset(.vga640x480) { session.sessionPreset = .vga640x480 }
        guard session.canAddInput(input) else { session.commitConfiguration(); Log.error("Hand tracking: couldn't open \(device.localizedName)"); return }
        session.addInput(input)
        let out = AVCaptureVideoDataOutput()
        out.alwaysDiscardsLateVideoFrames = true
        out.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        out.setSampleBufferDelegate(self, queue: queue)
        if session.canAddOutput(out) { session.addOutput(out) }
        session.commitConfiguration()
        running = true
        queue.async { [self] in smoothed = nil; pinched = false; frames = 0; hands = 0; windowStart = 0 }
        DispatchQueue.global(qos: .userInitiated).async { [session] in session.startRunning() }
        Log.info("Hand tracking on, camera: \(device.localizedName)")
    }

    private func stop() {
        guard running else { return }
        running = false
        DispatchQueue.global(qos: .userInitiated).async { [session] in session.stopRunning() }
        queue.async { [self] in if pinched { postButton(down: false) }; pinched = false; smoothed = nil }
        for i in session.inputs { session.removeInput(i) }
        for o in session.outputs { session.removeOutput(o) }
        Log.info("Hand tracking off")
    }

    // MARK: frames (on `queue`)

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if windowStart == 0 { windowStart = now }
        frames += 1

        let request = VNDetectHumanHandPoseRequest()
        request.maximumHandCount = 1
        try? VNImageRequestHandler(cvPixelBuffer: buffer, orientation: .up, options: [:]).perform([request])
        if let hand = request.results?.first, let m = Self.measure(hand) {
            hands += 1
            lastSeen = now
            update(anchor: m.anchor, pinchRatio: m.pinchRatio, aspect: CGFloat(CVPixelBufferGetHeight(buffer)) / CGFloat(CVPixelBufferGetWidth(buffer)))
        } else if now - lastSeen > 0.3 {
            if pinched { pinched = false; postButton(down: false) }
            smoothed = nil
        }
        if now - windowStart >= 10 {
            Log.info(String(format: "Hand tracking: %.0f frames/s, hand seen in %d%%", Double(frames) / (now - windowStart), frames > 0 ? hands * 100 / frames : 0))
            frames = 0; hands = 0; windowStart = now
        }
    }

    /// The knuckle of the index finger (steady under a pinch) and thumb-to-index distance relative to hand size.
    static func measure(_ hand: VNHumanHandPoseObservation) -> (anchor: CGPoint, pinchRatio: CGFloat)? {
        func p(_ j: VNHumanHandPoseObservation.JointName) -> CGPoint? {
            guard let r = try? hand.recognizedPoint(j), r.confidence > 0.4 else { return nil }
            return r.location
        }
        guard let mcu = p(.indexMCP), let thumb = p(.thumbTip), let tip = p(.indexTip),
              let wrist = p(.wrist), let mid = p(.middleMCP) else { return nil }
        let size = hypot(mid.x - wrist.x, mid.y - wrist.y)
        guard size > 0.02 else { return nil }
        return (mcu, hypot(thumb.x - tip.x, thumb.y - tip.y) / size)
    }

    private func update(anchor: CGPoint, pinchRatio: CGFloat, aspect: CGFloat) {
        // Pinch with hysteresis.
        if !pinched, pinchRatio < Self.pinchClose { pinched = true; syncCursor(); postButton(down: true) }
        else if pinched, pinchRatio > Self.pinchOpen { pinched = false; postButton(down: false) }

        // Light smoothing, then the movement since the last frame (Vision's y is up; the screen's is down).
        let s = smoothed.map { CGPoint(x: $0.x + (anchor.x - $0.x) * 0.6, y: $0.y + (anchor.y - $0.y) * 0.6) } ?? anchor
        defer { smoothed = s }
        guard let prev = smoothed else { syncCursor(); return }
        var dx = s.x - prev.x, dy = (s.y - prev.y) * aspect   // both in units of the image width
        let speed = hypot(dx, dy)
        guard speed > 0.0015 else { return }                  // jitter
        let boost = 1 + 2 * min(speed / 0.03, 1)
        dx *= gain * boost; dy *= gain * boost
        moveCursor(dx: dx, dy: -dy)
    }

    // MARK: cursor

    private func syncCursor() { if let l = CGEvent(source: nil)?.location { cursorPos = l } }

    private func moveCursor(dx: CGFloat, dy: CGFloat) {
        syncCursor()
        var p = CGPoint(x: cursorPos.x + dx, y: cursorPos.y + dy)
        var ids = [CGDirectDisplayID](repeating: 0, count: 16), n: UInt32 = 0
        CGGetActiveDisplayList(16, &ids, &n)
        let union = ids.prefix(Int(n)).map { CGDisplayBounds($0) }.reduce(CGRect.null) { $0.union($1) }
        if !union.isNull { p.x = min(max(p.x, union.minX), union.maxX - 1); p.y = min(max(p.y, union.minY), union.maxY - 1) }
        cursorPos = p
        CGEvent(mouseEventSource: nil, mouseType: pinched ? .leftMouseDragged : .mouseMoved, mouseCursorPosition: p, mouseButton: .left)?
            .post(tap: .cghidEventTap)
    }

    private func postButton(down: Bool) {
        guard let e = CGEvent(mouseEventSource: nil, mouseType: down ? .leftMouseDown : .leftMouseUp, mouseCursorPosition: cursorPos, mouseButton: .left) else { return }
        e.setIntegerValueField(.mouseEventClickState, value: 1)
        e.post(tap: .cghidEventTap)
    }
}
