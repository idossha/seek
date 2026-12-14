import Darwin
import Foundation

/// A Unix socket the running app listens on, for `Seek --ctl …` (docs/ARCHITECTURE.md §9).
/// One request per connection: newline-separated arguments, then EOF; one response, then close.
/// It is how flows are tested without taking the screen (AGENTS.md rule 2).
public final class ControlServer {
    private var listenFD: Int32 = -1
    private var source: DispatchSourceRead?
    private let handler: @MainActor ([String]) async -> String

    public init(handler: @escaping @MainActor ([String]) async -> String) { self.handler = handler }

    /// Returns false when the socket could not be bound.
    @discardableResult
    public func start(path: String) -> Bool {
        try? FileManager.default.createDirectory(
            atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        unlink(path)  // a socket left by a crashed run would make bind() fail forever
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0, var address = socketAddress(path) else {
            Log.write("control: cannot create socket at \(path)")
            if fd >= 0 { close(fd) }
            return false
        }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0, listen(fd, 8) == 0 else {
            Log.write("control: bind/listen failed errno=\(errno)")
            close(fd)
            return false
        }
        chmod(path, 0o600)  // owner-only: the socket can open files
        listenFD = fd
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        source.setEventHandler { [weak self] in self?.accept() }
        source.resume()
        self.source = source
        Log.write("control: listening at \(path)")
        return true
    }

    private func accept() {
        let client = Darwin.accept(listenFD, nil, nil)
        guard client >= 0 else { return }
        var data = [UInt8]()
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        while data.count < 1 << 20 {
            let count = read(client, &buffer, buffer.count)
            if count <= 0 { break }
            data += buffer[0..<count]
        }
        let arguments = String(decoding: data, as: UTF8.self).components(separatedBy: "\n").filter { !$0.isEmpty }
        let handler = self.handler
        Task { @MainActor in
            var reply = Array(await handler(arguments).utf8)
            if reply.last != UInt8(ascii: "\n") { reply.append(UInt8(ascii: "\n")) }
            var offset = 0
            while offset < reply.count {
                let written = reply[offset...].withUnsafeBufferPointer { write(client, $0.baseAddress, $0.count) }
                if written <= 0 { break }
                offset += written
            }
            close(client)
        }
    }
}

/// The `Seek --ctl …` side, and the single-instance probe (§8.7).
public enum ControlClient {
    /// nil when nothing is listening at `path`.
    public static func send(_ arguments: [String], to path: String) -> String? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        guard var address = socketAddress(path) else { return nil }
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard connected == 0 else { return nil }
        let request = Array((arguments.joined(separator: "\n") + "\n").utf8)
        _ = request.withUnsafeBufferPointer { write(fd, $0.baseAddress, $0.count) }
        shutdown(fd, SHUT_WR)  // EOF ends the request
        var output = [UInt8]()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = read(fd, &buffer, buffer.count)
            if count <= 0 { break }
            output += buffer[0..<count]
        }
        return String(decoding: output, as: UTF8.self)
    }
}

private func socketAddress(_ path: String) -> sockaddr_un? {
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let capacity = MemoryLayout.size(ofValue: address.sun_path)
    guard path.utf8.count < capacity else { return nil }
    withUnsafeMutableBytes(of: &address.sun_path) { raw in
        raw.copyBytes(from: path.utf8)
    }
    return address
}
