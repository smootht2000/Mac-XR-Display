import Foundation
import simd
import XRCore

private let sampleCalibration = """
{"FSN":"TEST00001","IMU":{"device_1":{"imu_intrinsics":{"gyro_calib_mat":[0.9983517037577821,-0.000297,0.000177,0.0001,1.0002,0.0002,0.0001,-0.0002,1.0039]}}},
"display":{"k_left_display":[1743.47,0,956.35,0,1788.77,600.0,0,0,1],"k_right_display":[1753.99,0,955.47,0,1792.44,602.6,0,0,1],
"resolution":[1920,1200],
"target_q_left_display":[0.9964119664426084,0.0008592591143499293,0.04750282017966795,-0.0700423934394485]}}
"""

func auraControlChecks() {
    print("aura control")
    // Requests are byte-identical to pocket-xr's captures: `2822 00000008 <id> 1a020801`, empty request `<type> 00000006 <id> 1a00`.
    let id = AuraControl.rpcID(0)
    check(id == 0x8000_0001, "request ids have the top bit set")
    check(AuraControl.rpc(type: AuraControl.spatialAnchorSet, id: id) == [0x28, 0xA5, 0, 0, 0, 6, 0x80, 0, 0, 1, 0x1A, 0],
          "Spatial Anchor off is an empty 10405 request")
    check(AuraControl.rpc(type: 10274, id: id, request: AuraControl.varintField(1, 1)) == [0x28, 0x22, 0, 0, 0, 8, 0x80, 0, 0, 1, 0x1A, 2, 8, 1],
          "request with a varint field matches the captured layout")
    let hb = AuraControl.heartbeat(hostNs: 0x0102)
    check(hb.count == 39 && hb[0] == 0x27 && hb[1] == 0x10 && hb[5] == 33 && hb[6] == 1 && hb[7] == 2 && hb[8] == 1, "heartbeat layout")

    // A reply: id 1, response (field 4) { result 0, value (field 2) = 1 }.
    func reply(_ type: Int, _ response: [UInt8]) -> [UInt8] {
        let pb: [UInt8] = [0x22, UInt8(response.count)] + response
        return AuraControl.header(type, 4 + pb.count) + [0, 0, 0, 1] + pb
    }
    var framer = AuraControl.Framer()
    let wire = reply(AuraControl.spatialAnchorGet, [0x10, 1]) + AuraControl.heartbeat(hostNs: 5) + reply(AuraControl.spatialAnchorGet, [0x08, 1, 0x10, 0])
    var msgs = [AuraControl.Message]()
    // Feed in awkward chunks: the framer must reassemble.
    for chunk in stride(from: 0, to: wire.count, by: 7) {
        msgs += wire[chunk..<min(chunk + 7, wire.count)].withUnsafeBufferPointer { framer.append($0) }
    }
    check(msgs.count == 3, "framer reassembles messages split across reads (\(msgs.count))")
    check(msgs.first == .reply(type: AuraControl.spatialAnchorGet, id: 1, result: 0, value: 1, bytes: nil), "anchor reply: on")
    check(msgs.last == .reply(type: AuraControl.spatialAnchorGet, id: 1, result: 1, value: 0, bytes: nil) ||
          msgs.last == .reply(type: AuraControl.spatialAnchorGet, id: 1, result: 1, value: nil, bytes: nil), "refused reply carries its result")
    let junk = [UInt8](repeating: 0xFF, count: 40) + reply(AuraControl.spatialAnchorGet, [0x10, 1])
    var f2 = AuraControl.Framer()
    check(junk.withUnsafeBufferPointer { f2.append($0) }.contains(.reply(type: AuraControl.spatialAnchorGet, id: 1, result: 0, value: 1, bytes: nil)),
          "framer resyncs after garbage")

    // Calibration: the sample's display mount must read pitch +8.0, roll -0.5, twist +5.4 (pocket-xr's figures).
    let c = AuraCorrection.parse(json: Data(sampleCalibration.utf8))
    check(c != nil, "factory calibration parses")
    if let c {
        let a = c.mountAngles
        check(near(a.y, 8.0, 0.1) && near(a.x, -0.5, 0.1) && near(a.z, 5.4, 0.1), String(format: "display mount roll %.2f pitch %.2f twist %.2f", a.x, a.y, a.z))
        check(near(c.gyroMatrix.columns.0.x, 0.99835, 1e-4) && near(c.gyroMatrix.columns.2.z, 1.0039, 1e-4), "gyro matrix read row-major")
        check(c.focal != nil && near(c.focal!.x, 1748.7, 0.1), "intrinsics averaged over both eyes")
        // A level display reads gravity along +y once the mount is undone.
        let up = c.displayToIMU.columns.1
        check(near(simd_length(c.level(up) - SIMD3(0, 1, 0)), 0, 1e-5), "the mount maps the IMU's measured up onto the display's up")
    }
    let fb = AuraCorrection.fallback(pitchDeg: 14.5)
    let up = SIMD3<Float>(0, cos(14.5 * .pi / 180), sin(14.5 * .pi / 180))
    check(near(simd_length(fb.level(up) - SIMD3(0, 1, 0)), 0, 1e-5), "fallback pitch levels a tilted gravity vector")
    check(AuraCorrection.parse(json: Data("{}".utf8)) == nil && AuraCorrection.parse(json: Data("not json".utf8)) == nil, "empty or bad JSON gives no correction")
    let steep = sampleCalibration.replacingOccurrences(of: "0.0475028", with: "0.5")
    check(AuraCorrection.parse(json: Data(steep.utf8)).map { $0.mountAngles.y == 0 } ?? true, "a mount steeper than 30° is refused")
}
