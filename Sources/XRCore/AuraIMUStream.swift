import Foundation
import Darwin

/// Reads the XREAL Aura's IMU stream: a TCP service on the glasses' USB network link.
///
/// The glasses show up as two USB network interfaces (169.254.1.x and 169.254.2.x, glasses at .1);
/// the stream is served on the same port on both. All callbacks run on the run loop passed to
/// `start`, so the owner needs no locking.
final class AuraIMUStream {
    static let hosts = ["169.254.2.1", "169.254.1.1"]

    private let port: UInt16
    private let onSample: (XRealProtocol.RawIMUSample) -> Void
    private let onClosed: () -> Void
    /// Mount and gyro correction applied to every sample; replaced when the factory calibration arrives.
    var correction = AuraCorrection.fallback(pitchDeg: AuraCorrection.defaultPitchDeg)
    private var cfSocket: CFSocket?
    private var source: CFRunLoopSource?
    private var pending = [UInt8]()
    private let readBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 65536)

    init(port: UInt16, onSample: @escaping (XRealProtocol.RawIMUSample) -> Void, onClosed: @escaping () -> Void) {
        self.port = port; self.onSample = onSample; self.onClosed = onClosed
    }

    deinit { stop(); readBuffer.deallocate() }

    /// Connects (waiting up to ~0.6 s per address) and starts delivering samples. False if no address answers.
    func start(on runLoop: CFRunLoop) -> Bool {
        stop()
        for host in Self.hosts {
            guard let fd = Self.openConnection(host: host, port: port) else { continue }
            var ctx = CFSocketContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                      retain: nil, release: nil, copyDescription: nil)
            guard let sock = CFSocketCreateWithNative(kCFAllocatorDefault, fd, CFSocketCallBackType.readCallBack.rawValue, { _, _, _, _, info in
                guard let info else { return }
                Unmanaged<AuraIMUStream>.fromOpaque(info).takeUnretainedValue().readAvailable()
            }, &ctx) else { close(fd); continue }
            CFSocketSetSocketFlags(sock, kCFSocketCloseOnInvalidate | kCFSocketAutomaticallyReenableReadCallBack)
            guard let src = CFSocketCreateRunLoopSource(kCFAllocatorDefault, sock, 0) else { CFSocketInvalidate(sock); continue }
            CFRunLoopAddSource(runLoop, src, .defaultMode)
            cfSocket = sock; source = src; pending.removeAll(keepingCapacity: true)
            return true
        }
        return false
    }

    func stop() {
        if let source { CFRunLoopSourceInvalidate(source) }
        if let cfSocket { CFSocketInvalidate(cfSocket) }   // closes the descriptor
        source = nil; cfSocket = nil
    }

    static func openConnection(host: String, port: UInt16) -> Int32? {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        guard inet_pton(AF_INET, host, &addr.sin_addr) == 1 else { close(fd); return nil }
        let r = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        if r != 0 {
            guard errno == EINPROGRESS else { close(fd); return nil }
            var p = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            guard poll(&p, 1, 600) == 1 else { close(fd); return nil }
            var err: Int32 = 0; var len = socklen_t(MemoryLayout<Int32>.size)
            getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &len)
            guard err == 0 else { close(fd); return nil }
        }
        return fd
    }

    private func readAvailable() {
        guard let cfSocket else { return }
        let fd = CFSocketGetNative(cfSocket)
        while true {
            let n = read(fd, readBuffer, 65536)
            if n > 0 {
                pending.append(contentsOf: UnsafeBufferPointer(start: readBuffer, count: n))
            } else if n == 0 || (errno != EAGAIN && errno != EINTR) {
                stop(); onClosed(); return
            } else { break }
        }
        let size = XRealProtocol.auraPacketSize
        var offset = 0
        pending.withUnsafeBufferPointer { buf in
            while buf.count - offset >= size {
                let packet = UnsafeBufferPointer(rebasing: buf[offset..<(offset + size)])
                if let s = XRealProtocol.parseAuraSample(packet, correction: correction) {
                    offset += size
                    onSample(s)
                } else {
                    offset += 1   // lost sync: slide until the next packet header
                }
            }
        }
        if offset > 0 { pending.removeFirst(offset) }
    }
}
