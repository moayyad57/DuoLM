import Foundation

/// The facts in a GGUF file's header that decide whether and how the phone can run it.
public struct GGUFInfo: Equatable, Sendable, Codable {
    public var architecture = "", name = "", quantization = ""
    public var contextLength = 0, layers = 0, embedding = 0, heads = 0, kvHeads = 0, headSize = 0, experts = 0
    public var tensorCount = 0, splitCount = 1
    public var hasChatTemplate = false, isProjector = false
    public var isMoE: Bool { experts > 1 }

    /// Bytes of conversation memory for each token of context, with 16-bit K and V. An upper bound for hybrid models.
    public var cacheBytesPerToken: Int {
        guard layers > 0, heads > 0 else { return 0 }
        let size = headSize > 0 ? headSize : embedding / heads
        return layers * (kvHeads > 0 ? kvHeads : heads) * size * 2 * 2
    }
}

public enum GGUFError: Error, Equatable, Sendable { case notGGUF, unsupportedVersion(Int), damaged }

public enum GGUFReader {
    public static func read(_ url: URL) throws -> GGUFInfo { try read(Data(contentsOf: url, options: .alwaysMapped)) }

    public static func read(_ data: Data) throws -> GGUFInfo {
        var r = Cursor(data: data)
        guard data.count >= 24, try r.bytes(4) == Data("GGUF".utf8) else { throw GGUFError.notGGUF }
        let version = Int(try r.int(UInt32.self))
        guard (2...3).contains(version) else { throw GGUFError.unsupportedVersion(version) }
        var info = GGUFInfo()
        info.tensorCount = try r.count()
        var numbers: [String: Int] = [:]
        for _ in 0..<(try r.count()) {
            let key = try r.string(), type = try r.int(UInt32.self)
            switch try r.value(type) {
            case .number(let n): numbers[key] = n
            case .string(let s):
                switch key {
                case "general.architecture": info.architecture = s
                case "general.name": info.name = s
                case "general.type": info.isProjector = s == "mmproj"
                case "tokenizer.chat_template": info.hasChatTemplate = !s.isEmpty
                default: break
                }
            case .other: break
            }
        }
        let a = info.architecture
        func n(_ key: String) -> Int { numbers["\(a).\(key)"] ?? 0 }
        info.contextLength = n("context_length"); info.layers = n("block_count"); info.embedding = n("embedding_length")
        info.heads = n("attention.head_count"); info.kvHeads = n("attention.head_count_kv"); info.headSize = n("attention.key_length")
        info.experts = n("expert_count")
        info.splitCount = max(1, numbers["split.count"] ?? 1)
        info.isProjector = info.isProjector || a == "clip"
        return info
    }

    private enum Value { case number(Int), string(String), other }

    private struct Cursor {
        let data: Data
        var at = 0

        mutating func bytes(_ n: Int) throws -> Data {
            guard n >= 0, n <= data.count - at else { throw GGUFError.damaged }
            defer { at += n }
            return data.subdata(in: (data.startIndex + at)..<(data.startIndex + at + n))
        }
        mutating func skip(_ n: Int) throws {
            guard n >= 0, n <= data.count - at else { throw GGUFError.damaged }
            at += n
        }
        mutating func int<T: FixedWidthInteger>(_: T.Type) throws -> T {
            let size = MemoryLayout<T>.size
            guard size <= data.count - at else { throw GGUFError.damaged }
            var v: T = 0
            for i in 0..<size { v |= T(truncatingIfNeeded: data[data.startIndex + at + i]) << T(8 * i) }
            at += size
            return v
        }
        mutating func count() throws -> Int {
            guard let n = Int(exactly: try int(UInt64.self)) else { throw GGUFError.damaged }
            return n
        }
        mutating func string() throws -> String { String(decoding: try bytes(count()), as: UTF8.self) }

        mutating func value(_ type: UInt32) throws -> Value {
            switch type {
            case 0: return .number(Int(try int(UInt8.self)))
            case 1: return .number(Int(try int(Int8.self)))
            case 2: return .number(Int(try int(UInt16.self)))
            case 3: return .number(Int(try int(Int16.self)))
            case 4: return .number(Int(try int(UInt32.self)))
            case 5: return .number(Int(try int(Int32.self)))
            case 6: try skip(4); return .other
            case 7: return .number(Int(try int(UInt8.self)))
            case 8: return .string(try string())
            case 10: return .number(Int(clamping: try int(UInt64.self)))
            case 11: return .number(Int(clamping: try int(Int64.self)))
            case 12: try skip(8); return .other
            case 9:
                let inner = try int(UInt32.self), n = try count()
                guard let width = [0: 1, 1: 1, 2: 2, 3: 2, 4: 4, 5: 4, 6: 4, 7: 1, 10: 8, 11: 8, 12: 8][inner] else {
                    guard inner == 8 || inner == 9 else { throw GGUFError.damaged }
                    for _ in 0..<n { if inner == 8 { try skip(count()) } else { _ = try value(9) } }
                    return .other
                }
                // Some models give one number per layer; the largest is the safe one for sizing memory.
                if n > 0, n <= 1024, [4, 5].contains(inner) {
                    var most = 0
                    for _ in 0..<n { most = max(most, Int(try int(Int32.self))) }
                    return .number(most)
                }
                let (size, overflow) = n.multipliedReportingOverflow(by: width)
                guard !overflow else { throw GGUFError.damaged }
                try skip(size)
                return .other
            default: throw GGUFError.damaged
            }
        }
    }
}

/// How a model will be loaded, worked out from its size and the memory iOS gives the app right now.
public struct LoadPlan: Equatable, Sendable {
    public enum Verdict: String, Sendable { case fits, tight, streamsExperts, tooBig }
    public var verdict: Verdict
    public var contextTokens: Int
    /// For mixture-of-experts models that do not fit: the part of memory that holds the experts in use.
    public var expertCacheBytes: Int

    static let working = 700 << 20   // compute buffers, the app itself

    public static func make(fileBytes: Int, info: GGUFInfo, availableBytes: Int, wantedContext: Int) -> LoadPlan {
        let limit = info.contextLength > 0 ? min(wantedContext, info.contextLength) : wantedContext
        let perToken = max(info.cacheBytesPerToken, 1)
        let room = availableBytes - fileBytes - working
        if room >= perToken * limit { return LoadPlan(verdict: .fits, contextTokens: limit, expertCacheBytes: 0) }
        let possible = room / perToken / 1024 * 1024
        if possible >= 4096 { return LoadPlan(verdict: .tight, contextTokens: min(possible, limit), expertCacheBytes: 0) }
        if info.isMoE, availableBytes > 4 << 30 {
            let context = min(limit, 8192)
            let cache = min((availableBytes - working - perToken * context) / 2, 4 << 30)
            if cache > 1 << 30 { return LoadPlan(verdict: .streamsExperts, contextTokens: context, expertCacheBytes: cache) }
        }
        return LoadPlan(verdict: .tooBig, contextTokens: min(limit, 2048), expertCacheBytes: 0)
    }
}
