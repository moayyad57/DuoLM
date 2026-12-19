import DuoCore
import Foundation
import Network

/// The mini Linux's way to the internet: each TCP connection it opens becomes a connection of the app.
/// Also carries visitors the other way for `duo-expose`.
final class WispNetwork: @unchecked Sendable {
    /// Hands a frame to Linux; calls back when it was taken, so a fast server cannot flood the page. Set before use, called on the main actor.
    @MainActor var send: ((Data, @escaping @Sendable () -> Void) -> Void)?

    private let queue = DispatchQueue(label: "duolm.wisp")
    private var links: [UInt32: Link] = [:]
    private var idle: [UInt32] = []          // connections from duo-expose that wait for a visitor
    private var listener: NWListener?
    private let lock = NSLock()
    private var port: UInt16?
    var exposedPort: UInt16? { lock.withLock { port } }

    static let phone = "10.0.0.1", exposeControl: UInt16 = 7001, exposePublic: UInt16 = 8090

    private final class Link {
        var connection: NWConnection?
        var early = Data()      // what Linux said before a visitor came
        var packets: UInt32 = 0
    }

    private func toLinux(_ frame: WispFrame, then next: (@Sendable () -> Void)? = nil) {
        let data = frame.encoded
        DispatchQueue.main.async { self.send?(data) { next?() } }
    }

    func receive(_ frame: WispFrame) { queue.async { self.handle(frame) } }

    func closeAll() {
        queue.async {
            for link in self.links.values { link.connection?.cancel() }
            self.links = [:]; self.idle = []
            self.stopListening()
        }
    }

    private func handle(_ frame: WispFrame) {
        switch frame {
        case .connect(let id, let host, let port, let udp):
            let link = Link()
            links[id] = link
            if host == Self.phone, port == Self.exposeControl {
                idle.append(id)
                listen()
                return
            }
            guard !udp, let target = NWEndpoint.Port(rawValue: port) else { end(id, reason: 0x41); return }
            attach(NWConnection(host: NWEndpoint.Host(host == Self.phone ? "127.0.0.1" : host), port: target, using: .tcp), to: id)
        case .data(let id, let data):
            guard let link = links[id] else { return }
            link.packets += 1
            let refill = link.packets % 64 == 0
            guard let connection = link.connection else { link.early.append(data); return }
            connection.send(content: data, completion: .contentProcessed { _ in
                if refill { self.toLinux(.continue(stream: id, room: 128)) }
            })
        case .close(let id, _):
            idle.removeAll { $0 == id }
            let connection = links.removeValue(forKey: id)?.connection
            // Let what was already sent go out before closing.
            connection?.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in connection?.cancel() })
            if idle.isEmpty, links.values.allSatisfy({ $0.connection != nil }) { scheduleStopListening() }
        case .continue: break
        }
    }

    private func attach(_ connection: NWConnection, to id: UInt32) {
        links[id]?.connection = connection
        connection.stateUpdateHandler = { state in
            switch state {
            case .failed, .waiting: self.end(id, reason: 0x42) // no route or refused: tell Linux now instead of waiting
            default: break
            }
        }
        connection.start(queue: queue)
        read(connection, id)
    }

    private func read(_ connection: NWConnection, _ id: UInt32) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 32 << 10) { data, _, complete, error in
            let go = { @Sendable in self.queue.async { if complete || error != nil { self.end(id, reason: 0x02) } else { self.read(connection, id) } } }
            if let data, !data.isEmpty { self.toLinux(.data(stream: id, data), then: go) } else { go() }
        }
    }

    private func end(_ id: UInt32, reason: UInt8) {
        guard let link = links.removeValue(forKey: id) else { return }
        link.connection?.cancel()
        toLinux(.close(stream: id, reason: reason))
    }

    // MARK: duo-expose

    private func listen() {
        guard listener == nil, let listener = try? NWListener(using: .tcp, on: NWEndpoint.Port(rawValue: Self.exposePublic)!) else { return }
        self.listener = listener
        lock.withLock { port = Self.exposePublic }
        listener.newConnectionHandler = { visitor in self.welcome(visitor, tries: 25) }
        listener.start(queue: queue)
    }

    private func welcome(_ visitor: NWConnection, tries: Int) {
        if let id = idle.first {
            idle.removeFirst()
            attach(visitor, to: id)
            if let early = links[id]?.early, !early.isEmpty { visitor.send(content: early, completion: .idempotent) }
        } else if tries > 0 {
            queue.asyncAfter(deadline: .now() + 0.2) { self.welcome(visitor, tries: tries - 1) }
        } else { visitor.cancel() }
    }

    private func scheduleStopListening() {
        queue.asyncAfter(deadline: .now() + 3) { if self.idle.isEmpty { self.stopListening() } }
    }

    private func stopListening() {
        listener?.cancel()
        listener = nil
        lock.withLock { port = nil }
    }
}

enum NetworkAddress {
    /// The phone's IPv4 address on Wi-Fi (`en0`), for other devices on the same router.
    static var wifi: String? { address(for: ["en0"]) }

    /// The phone's IPv4 address on Personal Hotspot (`bridge100` / `ap1`), works offline with zero cellular internet.
    static var hotspot: String? { address(for: ["bridge100", "ap1"]) }

    /// Best LAN address to share with nearby devices (prefers active Personal Hotspot, then Wi-Fi).
    static var bestLAN: String? { hotspot ?? wifi }

    /// All reachable IP addresses labeled for display.
    static var allEndpoints: [(label: String, ip: String)] {
        var out: [(String, String)] = []
        if let hs = hotspot { out.append((L("نقطة الاتصال (Hotspot)", "Hotspot"), hs)) }
        if let wf = wifi { out.append((L("واي فاي (Wi-Fi)", "Wi-Fi"), wf)) }
        out.append((L("على نفس الجهاز", "This Phone"), "127.0.0.1"))
        return out
    }

    private static func address(for interfaces: Set<String>) -> String? {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0 else { return nil }
        defer { freeifaddrs(first) }
        var item = first
        while let i = item {
            defer { item = i.pointee.ifa_next }
            guard let address = i.pointee.ifa_addr,
                  address.pointee.sa_family == UInt8(AF_INET),
                  interfaces.contains(String(cString: i.pointee.ifa_name)) else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                return String(decoding: host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            }
        }
        return nil
    }
}
