import Foundation
import Darwin
import simd

/// The XREAL Aura's control channel: TCP port 52999 on the glasses' USB network link (the IMU stream is 52998).
///
/// Message layout, as documented by the pocket-xr project from captures of the glasses' own traffic:
/// 6-byte header (type u16 BE, body length u32 BE), then either a 33-byte heartbeat or an RPC: a u32 BE id
/// (top bit set on requests) followed by a protobuf whose field 3 is the request and field 4 the response
/// (field 1 result, 0 = ok; field 2 the value).
public enum AuraControl {
    public static let port: UInt16 = 52999
    public static let heartbeatType = 10000
    public static let calibrationGet = 10015      // reply: factory calibration JSON in the response's field 2
    public static let spatialAnchorGet = 10404    // reply: 1 = on
    public static let spatialAnchorSet = 10405    // request field 1: 1 on, 0 off (read back after every set)

    // MARK: building

    static func header(_ type: Int, _ length: Int) -> [UInt8] {
        [UInt8(type >> 8 & 0xFF), UInt8(type & 0xFF),
         UInt8(length >> 24 & 0xFF), UInt8(length >> 16 & 0xFF), UInt8(length >> 8 & 0xFF), UInt8(length & 0xFF)]
    }

    public static func rpcID(_ counter: Int) -> UInt32 { UInt32((counter + 1) & 0x7FFF_FFFF) | 0x8000_0000 }

    /// A protobuf varint field (proto3: zero is left out, as the glasses' own messages do).
    static func varintField(_ field: Int, _ v: UInt64) -> [UInt8] {
        guard v != 0 else { return [] }
        var out = [UInt8(field << 3)]
        var x = v
        while x > 0x7F { out.append(UInt8(x & 0x7F) | 0x80); x >>= 7 }
        out.append(UInt8(x))
        return out
    }

    public static func rpc(type: Int, id: UInt32, request: [UInt8] = []) -> [UInt8] {
        let pb: [UInt8] = [0x1A, UInt8(request.count)] + request   // field 3, length-delimited (requests are tiny)
        let idBytes = [UInt8(id >> 24 & 0xFF), UInt8(id >> 16 & 0xFF), UInt8(id >> 8 & 0xFF), UInt8(id & 0xFF)]
        return header(type, 4 + pb.count) + idBytes + pb
    }

    public static func heartbeat(hostNs: UInt64) -> [UInt8] {
        var body = [UInt8](repeating: 0, count: 33)
        body[0] = 1
        for k in 0..<8 { body[1 + k] = UInt8(hostNs >> (8 * UInt64(k)) & 0xFF) }
        return header(heartbeatType, body.count) + body
    }

    // MARK: parsing

    public enum Message: Equatable {
        case heartbeat
        /// An RPC reply: `result` is response field 1 (0 when absent), `value` field 2 as a varint, `bytes` field 2 as bytes.
        case reply(type: Int, id: UInt32, result: UInt64, value: UInt64?, bytes: [UInt8]?)
        case other(type: Int)
    }

    static let rpcTypes: Set<Int> = [calibrationGet, spatialAnchorGet, spatialAnchorSet]

    enum Field { case varint(UInt64), fixed32(UInt32), fixed64(UInt64), bytes([UInt8]) }

    /// Minimal protobuf reader; nil for malformed input.
    static func parseProto(_ b: ArraySlice<UInt8>) -> [Int: [Field]]? {
        var out = [Int: [Field]]()
        var i = b.startIndex
        func varint() -> UInt64? {
            var shift: UInt64 = 0, v: UInt64 = 0
            while i < b.endIndex && shift < 64 {
                let c = b[i]; i += 1
                v |= UInt64(c & 0x7F) << shift
                if c & 0x80 == 0 { return v }
                shift += 7
            }
            return nil
        }
        while i < b.endIndex {
            guard let key = varint(), key >> 3 > 0 else { return nil }
            let field = Int(key >> 3)
            switch key & 7 {
            case 0: guard let v = varint() else { return nil }; out[field, default: []].append(.varint(v))
            case 5:
                guard i + 4 <= b.endIndex else { return nil }
                var v: UInt32 = 0
                for k in 0..<4 { v |= UInt32(b[i + k]) << (8 * UInt32(k)) }
                i += 4; out[field, default: []].append(.fixed32(v))
            case 1:
                guard i + 8 <= b.endIndex else { return nil }
                var v: UInt64 = 0
                for k in 0..<8 { v |= UInt64(b[i + k]) << (8 * UInt64(k)) }
                i += 8; out[field, default: []].append(.fixed64(v))
            case 2:
                guard let n = varint(), n <= UInt64(b.endIndex - i) else { return nil }
                out[field, default: []].append(.bytes(Array(b[i..<(i + Int(n))]))); i += Int(n)
            default: return nil
            }
        }
        return out
    }

    /// Splits the control byte stream into messages.
    public struct Framer {
        private var buf = [UInt8]()
        static let maxBody = 1 << 20   // the calibration JSON is ~225 KB

        public init() {}

        public mutating func append(_ chunk: UnsafeBufferPointer<UInt8>) -> [Message] {
            buf.append(contentsOf: chunk)
            var out = [Message](), pos = 0
            while buf.count - pos >= 6 {
                let type = Int(buf[pos]) << 8 | Int(buf[pos + 1])
                let body = Int(buf[pos + 2]) << 24 | Int(buf[pos + 3]) << 16 | Int(buf[pos + 4]) << 8 | Int(buf[pos + 5])
                if body > Self.maxBody { pos += 1; continue }   // not a header: slide
                guard buf.count - pos >= 6 + body else { break }
                out.append(Self.decode(type, buf[(pos + 6)..<(pos + 6 + body)]))
                pos += 6 + body
            }
            if pos > 0 { buf.removeFirst(pos) }
            return out
        }

        static func decode(_ type: Int, _ body: ArraySlice<UInt8>) -> Message {
            if type == heartbeatType { return .heartbeat }
            guard rpcTypes.contains(type), body.count >= 4 else { return .other(type: type) }
            let s = body.startIndex
            let id = UInt32(body[s]) << 24 | UInt32(body[s + 1]) << 16 | UInt32(body[s + 2]) << 8 | UInt32(body[s + 3])
            guard id & 0x8000_0000 == 0 else { return .other(type: type) }   // our own request echoed
            let pb = parseProto(body[(s + 4)...])
            guard case .bytes(let rb)? = pb?[4]?.last, let r = parseProto(rb[...]) else {
                return .reply(type: type, id: id, result: 0, value: nil, bytes: nil)
            }
            var result: UInt64 = 0, value: UInt64? = nil, bytes: [UInt8]? = nil
            if case .varint(let v)? = r[1]?.last { result = v }
            switch r[2]?.last {
            case .varint(let v)?: value = v
            case .bytes(let b)?: bytes = b
            default: break
            }
            return .reply(type: type, id: id, result: result, value: value, bytes: bytes)
        }
    }
}

/// What the glasses' factory calibration (and a fallback before it arrives) says about the Aura's IMU and optics.
public struct AuraCorrection: Sendable {
    /// Applied to the raw gyro in the IMU's own frame (`IMU.device_1.imu_intrinsics.gyro_calib_mat`).
    public var gyroMatrix = matrix_identity_float3x3
    /// Display axes (right, up, back) expressed in the IMU's frame, as columns; a vector in the IMU frame
    /// is brought into the display frame with the transpose.
    public var displayToIMU = matrix_identity_float3x3
    /// Average of both eyes' intrinsics for the full panel, pixels, if the calibration had them.
    public var focal: SIMD2<Float>?
    public var summary = "no calibration"

    public init() {}

    /// Used until the glasses' calibration is read. pocket-xr's hand-levelled readings were 14.5° (14.3-14.5 on one
    /// unit, 10.65 on another; the factory value was 8.0). Unverified here, sign included; override with
    /// the XR_AURA_MOUNT_PITCH environment variable (degrees).
    public static let defaultPitchDeg: Float = {
        if let v = ProcessInfo.processInfo.environment["XR_AURA_MOUNT_PITCH"], let f = Float(v), f.isFinite, abs(f) <= 50 { return f }
        return 14.5
    }()

    /// Before the calibration is read: a plain pitch of the IMU against the display, degrees (positive: the
    /// IMU's up has a backward component).
    public static func fallback(pitchDeg: Float) -> AuraCorrection {
        var c = AuraCorrection()
        let r = pitchDeg * .pi / 180, (cs, sn) = (cos(r), sin(r))
        c.displayToIMU = simd_float3x3(columns: (SIMD3(1, 0, 0), SIMD3(0, cs, sn), SIMD3(0, -sn, cs)))
        c.summary = String(format: "fallback mount pitch %.1f°", pitchDeg)
        return c
    }

    func level(_ v: SIMD3<Float>) -> SIMD3<Float> { displayToIMU.transpose * v }

    /// Mount angles of `displayToIMU` as (roll, pitch, twist) degrees, for logging.
    public var mountAngles: SIMD3<Float> {
        let right = displayToIMU.columns.0, up = displayToIMU.columns.1
        let d = 180 / Float.pi
        return SIMD3(atan2(up.x, up.y) * d, atan2(up.z, up.y) * d, atan2(right.z, right.x) * d)
    }

    /// The most the display may be turned from the IMU frame before the calibration is not trusted, degrees.
    static let maxMountDeg: Float = 30

    /// Parses the glasses' calibration JSON. Nil if it has neither a plausible gyro matrix nor a display mount.
    public static func parse(json: Data) -> AuraCorrection? {
        guard let root = try? JSONSerialization.jsonObject(with: json) as? [String: Any] else { return nil }
        func nums(_ any: Any?, _ n: Int) -> [Float]? {
            guard let a = any as? [Any] else { return nil }
            let f = a.compactMap { ($0 as? NSNumber)?.floatValue }
            return f.count == n && f.allSatisfy({ $0.isFinite }) ? f : nil
        }
        var c = AuraCorrection()
        var parts = [String]()
        let imu = ((root["IMU"] as? [String: Any])?["device_1"] as? [String: Any])
        // Row-major, each term within 0.05 of the identity or it is not this calibration.
        if let m = nums((imu?["imu_intrinsics"] as? [String: Any])?["gyro_calib_mat"], 9),
           m.enumerated().allSatisfy({ abs($0.element - ($0.offset % 4 == 0 ? 1 : 0)) < 0.05 }) {
            c.gyroMatrix = simd_float3x3(columns: (SIMD3(m[0], m[3], m[6]), SIMD3(m[1], m[4], m[7]), SIMD3(m[2], m[5], m[8])))
            parts.append(String(format: "gyro scale %.4f %.4f %.4f", m[0], m[4], m[8]))
        }
        let display = root["display"] as? [String: Any]
        if let q = nums(display?["target_q_left_display"], 4) {
            // JPL order (x, y, z, w). Columns of R(q) are the camera axes (x right, y down, z forward) in IMU axes;
            // the display's right, up and back are (cx, -cy, -cz).
            let (x, y, z, w) = (q[0], q[1], q[2], q[3])
            let n = (x * x + y * y + z * z + w * w).squareRoot()
            if n > 0.5, n < 1.5 {
                let (qx, qy, qz, qw) = (x / n, y / n, z / n, w / n)
                let cx = SIMD3<Float>(1 - 2 * (qy * qy + qz * qz), 2 * (qx * qy + qz * qw), 2 * (qx * qz - qy * qw))
                let cy = SIMD3<Float>(2 * (qx * qy - qz * qw), 1 - 2 * (qx * qx + qz * qz), 2 * (qy * qz + qx * qw))
                let cz = SIMD3<Float>(2 * (qx * qz + qy * qw), 2 * (qy * qz - qx * qw), 1 - 2 * (qx * qx + qy * qy))
                let m = simd_float3x3(columns: (cx, -cy, -cz))
                let trace = m.columns.0.x + m.columns.1.y + m.columns.2.z
                let angle = acos(max(-1, min(1, (trace - 1) / 2))) * 180 / .pi
                if angle < maxMountDeg {
                    c.displayToIMU = m
                    let a = c.mountAngles
                    parts.append(String(format: "display mount roll %.2f pitch %.2f twist %.2f°", a.x, a.y, a.z))
                }
            }
        }
        if let l = nums(display?["k_left_display"], 9), let r = nums(display?["k_right_display"], 9),
           let res = nums(display?["resolution"], 2), res[0] == 1920 {
            let f = SIMD2((l[0] + r[0]) / 2, (l[4] + r[4]) / 2)
            if f.x > 800, f.x < 4000, f.y > 800, f.y < 4000 {
                c.focal = f
                parts.append(String(format: "focal %.0f×%.0f", f.x, f.y))
            }
        }
        guard !parts.isEmpty else { return nil }
        c.summary = parts.joined(separator: ", ")
        return c
    }
}

/// Talks to the Aura's control channel on the HID run loop (every callback runs there). It keeps the link alive
/// with the 50 ms heartbeat, turns Spatial Anchor off, and reads the factory calibration.
///
/// Both requests wait until the motion stream has delivered samples (or `startupWait` passes): pocket-xr found
/// that a calibration read sent just as the stream connects can leave the glasses sending that stream nothing.
final class AuraControlLink {
    private let hosts: [String]
    private let trackingStarted: () -> Bool
    private let log: (String) -> Void
    private let onCorrection: (AuraCorrection) -> Void
    private var cfSocket: CFSocket?
    private var source: CFRunLoopSource?
    private var timer: CFRunLoopTimer?
    private var framer = AuraControl.Framer()
    private let readBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 65536)
    private var counter = 0
    private var startedAt = Date()
    private var anchor: Int?                 // last read, nil until answered
    private var anchorOffSends = 0
    private var lastAnchorSend = Date.distantPast
    private var anchorDone = false
    private var calibrationAsked = false
    static let startupWait: TimeInterval = 5, anchorTries = 3, anchorRetry: TimeInterval = 2

    init(hosts: [String] = AuraIMUStream.hosts, trackingStarted: @escaping () -> Bool, log: @escaping (String) -> Void,
         onCorrection: @escaping (AuraCorrection) -> Void) {
        self.hosts = hosts; self.trackingStarted = trackingStarted; self.log = log; self.onCorrection = onCorrection
    }

    deinit { stop(); readBuffer.deallocate() }

    func start(on runLoop: CFRunLoop) -> Bool {
        stop()
        for host in hosts {
            guard let fd = AuraIMUStream.openConnection(host: host, port: AuraControl.port) else { continue }
            var ctx = CFSocketContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
            guard let sock = CFSocketCreateWithNative(kCFAllocatorDefault, fd, CFSocketCallBackType.readCallBack.rawValue, { _, _, _, _, info in
                guard let info else { return }
                Unmanaged<AuraControlLink>.fromOpaque(info).takeUnretainedValue().readAvailable()
            }, &ctx) else { close(fd); continue }
            CFSocketSetSocketFlags(sock, kCFSocketCloseOnInvalidate | kCFSocketAutomaticallyReenableReadCallBack)
            guard let src = CFSocketCreateRunLoopSource(kCFAllocatorDefault, sock, 0) else { CFSocketInvalidate(sock); continue }
            CFRunLoopAddSource(runLoop, src, .defaultMode)
            cfSocket = sock; source = src
            framer = AuraControl.Framer()
            startedAt = Date(); anchor = nil; anchorOffSends = 0; anchorDone = false; calibrationAsked = false
            let t = CFRunLoopTimerCreateWithHandler(kCFAllocatorDefault, CFAbsoluteTimeGetCurrent() + 0.05, 0.05, 0, 0) { [weak self] _ in self?.tick() }
            CFRunLoopAddTimer(runLoop, t, .defaultMode)
            timer = t
            log("Aura control link open on \(host):\(AuraControl.port)")
            return true
        }
        return false
    }

    func stop() {
        if let timer { CFRunLoopTimerInvalidate(timer) }
        timer = nil
        if let source { CFRunLoopSourceInvalidate(source) }
        if let cfSocket { CFSocketInvalidate(cfSocket) }
        source = nil; cfSocket = nil
    }

    private func send(_ bytes: [UInt8]) {
        guard let cfSocket else { return }
        let fd = CFSocketGetNative(cfSocket)
        var off = 0
        while off < bytes.count {
            let n = bytes[off...].withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
            if n > 0 { off += n } else if errno == EINTR { continue } else { return }   // EAGAIN: drop (heartbeats repeat; RPCs are retried)
        }
    }

    private func request(_ type: Int, _ body: [UInt8] = []) {
        counter += 1
        send(AuraControl.rpc(type: type, id: AuraControl.rpcID(counter), request: body))
    }

    private func tick() {
        send(AuraControl.heartbeat(hostNs: DispatchTime.now().uptimeNanoseconds))
        guard trackingStarted() || Date().timeIntervalSince(startedAt) > Self.startupWait else { return }
        if !calibrationAsked {
            calibrationAsked = true
            log("Aura factory calibration read (10015)")
            request(AuraControl.calibrationGet)
        }
        guard !anchorDone, Date().timeIntervalSince(lastAnchorSend) > Self.anchorRetry else { return }
        lastAnchorSend = Date()
        if anchor == 1 {
            guard anchorOffSends < Self.anchorTries else {
                anchorDone = true
                log("Spatial Anchor is still on after \(Self.anchorTries) tries; head tracking may drift")
                return
            }
            anchorOffSends += 1
            log("Spatial Anchor off (10405 = 0), try \(anchorOffSends)")
            request(AuraControl.spatialAnchorSet)           // value 0 is an empty request, as proto3 writes it
        }
        request(AuraControl.spatialAnchorGet)               // first read, or read back after a set
    }

    private func readAvailable() {
        guard let cfSocket else { return }
        let fd = CFSocketGetNative(cfSocket)
        while true {
            let n = read(fd, readBuffer, 65536)
            if n > 0 {
                for m in framer.append(UnsafeBufferPointer(start: readBuffer, count: n)) { handle(m) }
            } else if n == 0 || (errno != EAGAIN && errno != EINTR) {
                stop(); log("Aura control link closed"); return
            } else { break }
        }
    }

    private func handle(_ m: AuraControl.Message) {
        guard case .reply(let type, _, let result, let value, let bytes) = m else { return }
        switch type {
        case AuraControl.spatialAnchorGet:
            anchor = result == 0 ? Int(value ?? 0) : 0       // glasses that refuse have nothing to turn off
            if anchor == 0 && !anchorDone {
                anchorDone = true
                log(anchorOffSends > 0 ? "Spatial Anchor is off" : "Spatial Anchor already off")
            }
        case AuraControl.spatialAnchorSet:
            if result != 0 { log("The glasses did not take Spatial Anchor off (result \(result))") }
        case AuraControl.calibrationGet:
            guard result == 0, let bytes, bytes.first == UInt8(ascii: "{") else {
                log("Aura factory calibration read failed (result \(result))"); return
            }
            if let c = AuraCorrection.parse(json: Data(bytes)) {
                log("Aura factory calibration (\(bytes.count) bytes): \(c.summary)")
                onCorrection(c)
            } else {
                log("Aura factory calibration (\(bytes.count) bytes) had nothing usable; keeping the fallback")
            }
        default: break
        }
    }
}
