// Started by Chrome for the add-on. Passes messages between Chrome (length-prefixed) and the
// recorder's local socket (one JSON object per line). Keeps nothing.
import Foundation

signal(SIGPIPE, SIG_IGN)
let path = ProcessInfo.processInfo.environment["SBC_SOCKET"] ?? {
    // The installer writes the socket's place next to this program for test installs.
    let side = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("socket-path")
    if let s = try? String(contentsOf: side, encoding: .utf8) { return s.trimmingCharacters(in: .whitespacesAndNewlines) }
    return NSHomeDirectory() + "/.pineapple-bug-capture/run/app.sock"
}()

let lock = NSLock()
nonisolated(unsafe) var sock: Int32 = -1

func readExactly(_ fd: Int32, _ n: Int) -> Data? {
    var d = Data(capacity: n), b = [UInt8](repeating: 0, count: 65536)
    while d.count < n {
        let r = read(fd, &b, min(b.count, n - d.count))
        if r <= 0 { return nil }
        d.append(contentsOf: b[0..<r])
    }
    return d
}
func writeAll(_ fd: Int32, _ d: Data) -> Bool {
    d.withUnsafeBytes { p in
        var at = 0
        while at < d.count { let w = write(fd, p.baseAddress! + at, d.count - at); if w <= 0 { return false }; at += w }
        return true
    }
}
func toChrome(_ line: Data) {
    var n = UInt32(line.count).littleEndian
    if !writeAll(1, Data(bytes: &n, count: 4) + line) { exit(0) }
}
func connectOnce() -> Int32 {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    var a = sockaddr_un(); a.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8.prefix(103))
    withUnsafeMutableBytes(of: &a.sun_path) { $0.copyBytes(from: bytes) }
    let ok = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
    if ok != 0 { close(fd); return -1 }
    return fd
}

Thread.detachNewThread {
    while true {
        let fd = connectOnce()
        if fd < 0 { Thread.sleep(forTimeInterval: 2); continue }
        lock.lock(); sock = fd; lock.unlock()
        toChrome(Data(#"{"type":"connected"}"#.utf8))
        var rest = Data(), b = [UInt8](repeating: 0, count: 4096)
        while true {
            let r = read(fd, &b, b.count)
            if r <= 0 { break }
            rest.append(contentsOf: b[0..<r])
            while let i = rest.firstIndex(of: 10) { toChrome(Data(rest[rest.startIndex..<i])); rest = Data(rest[(i + 1)...]) }
        }
        lock.lock(); sock = -1; lock.unlock(); close(fd)
        toChrome(Data(#"{"type":"recording","on":false}"#.utf8))
        Thread.sleep(forTimeInterval: 1)
    }
}

while let head = readExactly(0, 4) {
    let n = Int(head.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).littleEndian })
    guard n > 0, n < 4_000_000, let body = readExactly(0, n) else { break }
    lock.lock(); let fd = sock; lock.unlock()
    if fd >= 0 { _ = writeAll(fd, body + [10]) }
}
exit(0)
