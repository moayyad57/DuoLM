import Foundation

/// The frames v86 uses to open internet connections for the mini Linux (Wisp protocol, version 1).
public enum WispFrame: Equatable, Sendable {
    case connect(stream: UInt32, host: String, port: UInt16, udp: Bool)
    case data(stream: UInt32, Data)
    case `continue`(stream: UInt32, room: UInt32)
    case close(stream: UInt32, reason: UInt8)

    public init?(_ raw: Data) {
        let b = [UInt8](raw)
        guard b.count >= 5 else { return nil }
        func u32(_ i: Int) -> UInt32 { UInt32(b[i]) | UInt32(b[i + 1]) << 8 | UInt32(b[i + 2]) << 16 | UInt32(b[i + 3]) << 24 }
        let id = u32(1)
        switch b[0] {
        case 1 where b.count > 8:
            self = .connect(stream: id, host: String(decoding: b[8...], as: UTF8.self), port: UInt16(b[6]) | UInt16(b[7]) << 8, udp: b[5] == 2)
        case 2: self = .data(stream: id, Data(b[5...]))
        case 3 where b.count >= 9: self = .continue(stream: id, room: u32(5))
        case 4 where b.count >= 6: self = .close(stream: id, reason: b[5])
        default: return nil
        }
    }

    public var encoded: Data {
        func le(_ v: UInt32) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: v >> (8 * UInt32($0))) } }
        switch self {
        case .connect(let id, let host, let port, let udp):
            return Data([1] + le(id) + [udp ? 2 : 1, UInt8(truncatingIfNeeded: port), UInt8(port >> 8)] + Array(host.utf8))
        case .data(let id, let d): return Data([2] + le(id)) + d
        case .continue(let id, let room): return Data([3] + le(id) + le(room))
        case .close(let id, let reason): return Data([4] + le(id) + [reason])
        }
    }
}
