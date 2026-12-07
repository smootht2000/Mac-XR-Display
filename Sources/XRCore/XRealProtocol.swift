import Foundation
import simd
import zlib

/// XREAL Air-family USB HID protocol.
///
/// Reverse-engineered by the community (TheJackiMonster/nrealAirLinuxDriver, wheaney/XRLinuxDriver)
/// and verified against an Air 2 Pro on macOS. Two HID interfaces matter:
///  - IMU: 1 kHz inertial stream plus calibration download (frame head 0xAA)
///  - MCU: firmware info, display mode, button events (frame head 0xFD)
public enum XRealProtocol {
    public static let vendorID = 0x3318

    /// EDID manufacturer code "MRG" as reported by CGDisplayVendorNumber for the glasses' display.
    public static let displayVendorNumber: UInt32 = 0x3647

    public struct Model: Sendable, Equatable {
        public let productID: Int
        public let name: String
        public let imuInterface: Int
        public let mcuInterface: Int
        public let supported: Bool
        /// Set when the motion data is not on a HID interface but streamed over the glasses' USB
        /// network link (XREAL Aura): the TCP port to connect to. `imuInterface` is then unused.
        public var imuPort: UInt16? = nil
    }

    public static let models: [Model] = [
        Model(productID: 0x0424, name: "XREAL Air", imuInterface: 3, mcuInterface: 4, supported: true),
        Model(productID: 0x0428, name: "XREAL Air 2", imuInterface: 3, mcuInterface: 4, supported: true),
        Model(productID: 0x0432, name: "XREAL Air 2 Pro", imuInterface: 3, mcuInterface: 4, supported: true),
        Model(productID: 0x0426, name: "XREAL Air 2 Ultra", imuInterface: 2, mcuInterface: 0, supported: true),
        // Aura: the control channel is the vendor HID interface 0 (same 0xFD protocol, 1024-byte
        // reports); the 1 kHz IMU stream is a TCP service on the USB network link, see AuraIMUStream.
        Model(productID: 0x043A, name: "XREAL Aura", imuInterface: -1, mcuInterface: 0, supported: true, imuPort: 52998),
    ]

    public static func model(productID: Int) -> Model? {
        models.first { $0.productID == productID }
    }

    // MARK: IMU interface

    public enum IMUMessage: UInt8 {
        case getCalibrationLength = 0x14
        case getCalibrationSegment = 0x15
        case startIMUStream = 0x19
        case getStaticID = 0x1A
    }

    /// Builds an IMU-interface command: AA | crc32 | len16 | msgid | data, zero-padded.
    public static func imuCommand(_ msg: IMUMessage, data: [UInt8] = [], reportSize: Int = 64) -> [UInt8] {
        let length = 3 + data.count
        let body = le16(length) + [msg.rawValue] + data
        return pad(frame(head: 0xAA, body: body), to: reportSize)
    }

    /// If `report` is a reply to an IMU command, returns (msgid, payload bytes after the msgid).
    public static func parseIMUReply(_ report: [UInt8]) -> (msg: UInt8, payload: ArraySlice<UInt8>)? {
        guard report.count >= 8, report[0] == 0xAA else { return nil }
        return (report[7], report[8...])
    }

    // MARK: MCU interface

    public enum MCUMessage: UInt16 {
        case readBrightness = 0x03
        case readDisplayMode = 0x07
        case writeDisplayMode = 0x08
        case readGlassesID = 0x15
        case readDPFirmware = 0x16
        case readDSPFirmware = 0x21
        case readMCUFirmware = 0x26
        /// Wear sensor: data[0] = 1 when the glasses are put on, 0 a few seconds after they come off.
        case eventWorn = 0x6C04
        case eventButtonPressed = 0x6C05
    }

    /// Display modes (MCU msg 0x07/0x08). Side-by-side modes send each eye its own half of a 3840×1080 image.
    public enum DisplayMode {
        public static let mono1080p60: UInt8 = 0x01
        public static let sbs60: UInt8 = 0x03
        public static let sbs72: UInt8 = 0x04
        public static let mono1080p72: UInt8 = 0x05
        public static let sbs90: UInt8 = 0x09
        public static let mono1080p90: UInt8 = 0x0A
        public static let mono1080p120: UInt8 = 0x0B
        public static func isSideBySide(_ m: UInt8) -> Bool { m == sbs60 || m == sbs72 || m == sbs90 }
    }

    /// Builds an MCU command: FD | crc32 | len16 | timestamp64 | msgid16 | reserved[5] | data.
    public static func mcuCommand(_ msg: MCUMessage, data: [UInt8] = [], reportSize: Int = 64) -> [UInt8] {
        let length = 17 + data.count
        let body = le16(length) + [UInt8](repeating: 0, count: 8) + le16(Int(msg.rawValue)) + [0, 0, 0, 0, 0] + data
        return pad(frame(head: 0xFD, body: body), to: reportSize)
    }

    public struct MCUReply: Sendable {
        public let msg: UInt16
        public let status: UInt8
        public let payload: [UInt8]
        public var text: String { String(decoding: payload.prefix { $0 != 0 }, as: UTF8.self) }
    }

    public static func parseMCUReply(_ report: [UInt8]) -> MCUReply? {
        guard report.count >= 23, report[0] == 0xFD else { return nil }
        let length = Int(report[5]) | Int(report[6]) << 8
        let msg = UInt16(report[15]) | UInt16(report[16]) << 8
        let dataEnd = min(report.count, 5 + max(length, 18))
        let payload = dataEnd > 23 ? Array(report[23..<dataEnd]) : []
        return MCUReply(msg: msg, status: report[22], payload: payload)
    }

    // MARK: IMU data packets

    /// One raw inertial sample in the sensor's native axes (gyro deg/s, accel g).
    public struct RawIMUSample: Sendable {
        public var timestampNs: UInt64
        public var gyro: SIMD3<Float>
        public var accel: SIMD3<Float>
        public var temperatureC: Float

        public init(timestampNs: UInt64, gyro: SIMD3<Float>, accel: SIMD3<Float>, temperatureC: Float) {
            self.timestampNs = timestampNs; self.gyro = gyro; self.accel = accel; self.temperatureC = temperatureC
        }
    }

    /// Parses a 64-byte IMU data report (signature 01 02). Returns nil for replies/other packets.
    public static func parseIMUSample(_ p: UnsafeBufferPointer<UInt8>) -> RawIMUSample? {
        guard p.count >= 64, p[0] == 0x01, p[1] == 0x02 else { return nil }
        var ts: UInt64 = 0
        for k in 0..<8 { ts |= UInt64(p[4 + k]) << (8 * k) }
        let gm = Float(i16(p, 12)), gd = Float(i32(p, 14))
        let am = Float(i16(p, 27)), ad = Float(i32(p, 29))
        guard gd != 0, ad != 0 else { return nil }
        let gyro = SIMD3<Float>(Float(i24(p, 18)), Float(i24(p, 21)), Float(i24(p, 24))) * (gm / gd)
        let accel = SIMD3<Float>(Float(i24(p, 33)), Float(i24(p, 36)), Float(i24(p, 39))) * (am / ad)
        // ICM-42688-P: 25 °C offset, 132.48 LSB/°C
        let temp = Float(i16(p, 2)) / 132.48 + 25
        return RawIMUSample(timestampNs: ts, gyro: gyro, accel: accel, temperatureC: temp)
    }

    // MARK: Aura IMU stream

    /// The Aura's IMU packets: 134 bytes, little endian. Observed layout (not documented by XREAL):
    /// u16 magic 0x3628 | .. | u64 device time ns at 14 | u32 counter at 22 | six f32 at 34:
    /// gyro xyz (rad/s), accel xyz (m/s²) | f32 temperature °C at 70 (the Aura's 1 kHz rate and the
    /// ~9.7 m/s² still magnitude are what identify the units).
    public static let auraPacketSize = 134
    public static let auraMagic: UInt16 = 0x3628

    /// How far the Aura's IMU is pitched against its display, degrees: the IMU's "up" while the display
    /// is level has a +z (backward) component of tan(pitch). pocket-xr measured 14.5 / 14.5 / 14.3 by
    /// hand-levelling, +10.65 on another unit, and +8.0 from the glasses' own calibration; none of these
    /// is verified here (sign included). Without it the screens sit tilted by this much on level ground.
    /// Override with the XR_AURA_MOUNT_PITCH environment variable (degrees) to tune.
    public static var auraMountPitchDeg: Float = {
        if let v = ProcessInfo.processInfo.environment["XR_AURA_MOUNT_PITCH"], let f = Float(v), f.isFinite, abs(f) <= 50 { return f }
        return 14.5
    }()

    /// Parses one Aura packet into the Air's raw sensor convention, so the rest of the pipeline
    /// (axis mapping, filter, prediction) is shared. The Aura's axes are already x right, y up,
    /// z backward (verified by turning and nodding); the Air's raw axes are head = (-x, z, y), so
    /// air = (-x, z, y). The Air reports gyro in °/s and accel in g.
    public static func parseAuraSample(_ p: UnsafeBufferPointer<UInt8>) -> RawIMUSample? {
        guard p.count >= auraPacketSize, UInt16(p[0]) | UInt16(p[1]) << 8 == auraMagic else { return nil }
        var ts: UInt64 = 0
        for k in 0..<8 { ts |= UInt64(p[14 + k]) << (8 * k) }
        func f(_ o: Int) -> Float {
            Float(bitPattern: UInt32(p[o]) | UInt32(p[o + 1]) << 8 | UInt32(p[o + 2]) << 16 | UInt32(p[o + 3]) << 24)
        }
        let r = auraMountPitchDeg * .pi / 180
        let (c, sn) = (cos(r), sin(r))
        /// IMU frame -> display frame: undo the IMU's pitch about x so a level display reads level.
        func level(_ v: SIMD3<Float>) -> SIMD3<Float> { SIMD3(v.x, v.y * c + v.z * sn, -v.y * sn + v.z * c) }
        let g = level(SIMD3<Float>(f(34), f(38), f(42))) * (180 / .pi)
        let a = level(SIMD3<Float>(f(46), f(50), f(54))) / 9.80665
        guard g.x.isFinite, g.y.isFinite, g.z.isFinite, a.x.isFinite, a.y.isFinite, a.z.isFinite,
              simd_length(g) < 4000, simd_length(a) < 20 else { return nil }
        let t = f(70)
        return RawIMUSample(timestampNs: ts, gyro: SIMD3(-g.x, g.z, g.y), accel: SIMD3(-a.x, a.z, a.y),
                            temperatureC: t.isFinite ? t : 0)
    }

    // MARK: helpers

    public static func crc32(_ bytes: [UInt8]) -> UInt32 {
        bytes.withUnsafeBufferPointer { UInt32(zlib.crc32(0, $0.baseAddress, uInt($0.count))) }
    }

    static func frame(head: UInt8, body: [UInt8]) -> [UInt8] {
        let c = crc32(body)
        return [head, UInt8(c & 0xFF), UInt8((c >> 8) & 0xFF), UInt8((c >> 16) & 0xFF), UInt8(c >> 24)] + body
    }

    static func pad(_ bytes: [UInt8], to size: Int) -> [UInt8] {
        bytes.count >= size ? bytes : bytes + [UInt8](repeating: 0, count: size - bytes.count)
    }

    static func le16(_ v: Int) -> [UInt8] { [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)] }

    static func i16(_ p: UnsafeBufferPointer<UInt8>, _ o: Int) -> Int32 {
        Int32(Int16(bitPattern: UInt16(p[o]) | UInt16(p[o + 1]) << 8))
    }

    static func i24(_ p: UnsafeBufferPointer<UInt8>, _ o: Int) -> Int32 {
        var v = Int32(p[o]) | Int32(p[o + 1]) << 8 | Int32(p[o + 2]) << 16
        if p[o + 2] & 0x80 != 0 { v |= Int32(bitPattern: 0xFF00_0000) }
        return v
    }

    static func i32(_ p: UnsafeBufferPointer<UInt8>, _ o: Int) -> Int32 {
        Int32(bitPattern: UInt32(p[o]) | UInt32(p[o + 1]) << 8 | UInt32(p[o + 2]) << 16 | UInt32(p[o + 3]) << 24)
    }
}
