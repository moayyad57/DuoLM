import Foundation

/// A model as it can be downloaded: one GGUF file, or all parts of a split one.
public struct RemoteModel: Equatable, Sendable, Identifiable, Codable {
    public struct File: Equatable, Sendable, Codable {
        public var path: String, size: Int, sha256: String?
        public init(path: String, size: Int, sha256: String?) { self.path = path; self.size = size; self.sha256 = sha256 }
        public var fileName: String { String(path.split(separator: "/").last ?? "") }
    }
    public var repo: String
    public var files: [File]
    public init(repo: String, files: [File]) { self.repo = repo; self.files = files }
    public var id: String { repo + "/" + (files.first?.path ?? "") }
    public var size: Int { files.reduce(0) { $0 + $1.size } }
    public var title: String { HuggingFace.baseName(files.first?.fileName ?? "") }
}

public enum HuggingFace {
    public struct Target: Equatable, Sendable { public var repo: String, file: String? }

    /// Accepts `owner/name`, `owner/name:Q4_K_M`, a model page link, or a direct link to a file.
    public static func parse(_ input: String) -> Target? {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = URL(string: text), let host = url.host {
            guard ["huggingface.co", "www.huggingface.co", "hf.co"].contains(host.lowercased()) else { return nil }
            text = url.path
        } else {
            for prefix in ["huggingface.co/", "hf.co/"] where text.hasPrefix(prefix) { text.removeFirst(prefix.count) }
        }
        var parts = text.split(separator: "/").map(String.init)
        guard parts.count >= 2 else { return nil }
        var file: String?
        if let colon = parts[1].firstIndex(of: ":") {
            file = String(parts[1][parts[1].index(after: colon)...])
            parts[1] = String(parts[1][..<colon])
        }
        if parts.count > 4, ["resolve", "blob"].contains(parts[2]) { file = parts[4...].joined(separator: "/") }
        let ok = { (s: String) in !s.isEmpty && !s.hasPrefix(".") && s.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || "-_.".unicodeScalars.contains($0) } }
        guard ok(parts[0]), ok(parts[1]) else { return nil }
        return Target(repo: parts[0] + "/" + parts[1], file: file?.isEmpty == true ? nil : file)
    }

    public static func treeURL(_ repo: String) -> URL { URL(string: "https://huggingface.co/api/models/\(repo)/tree/main?recursive=true")! }

    public static func fileURL(_ repo: String, _ path: String) -> URL {
        URL(string: "https://huggingface.co/\(repo)/resolve/main")!.appendingPathComponent(path).appending(queryItems: [URLQueryItem(name: "download", value: "true")])
    }

    public static func searchURL(_ query: String) -> URL {
        var c = URLComponents(string: "https://huggingface.co/api/models")!
        c.queryItems = [.init(name: "search", value: query), .init(name: "filter", value: "gguf"), .init(name: "sort", value: "downloads"), .init(name: "limit", value: "30")]
        return c.url!
    }

    public struct SearchHit: Decodable, Equatable, Sendable, Identifiable {
        public var id: String
        public var downloads: Int?
        public var likes: Int?
    }

    private struct Entry: Decodable {
        struct LFS: Decodable { var oid: String?; var size: Int? }
        var type: String?, path: String, size: Int?, lfs: LFS?
    }

    /// Groups split files and leaves out vision projectors, draft heads and calibration data, which are not models on their own.
    public static func models(repo: String, tree: Data) throws -> [RemoteModel] {
        let entries = try JSONDecoder().decode([Entry].self, from: tree)
        var groups: [String: [RemoteModel.File]] = [:]
        for e in entries where e.path.lowercased().hasSuffix(".gguf") {
            let name = (e.path.split(separator: "/").last ?? "").lowercased()
            if name.hasPrefix("mmproj") || name.hasPrefix("mtp-") || name.hasPrefix("dflash-") || name.contains("imatrix") { continue }
            groups[baseName(e.path), default: []].append(.init(path: e.path, size: e.lfs?.size ?? e.size ?? 0, sha256: e.lfs?.oid))
        }
        return groups.values.compactMap { files in
            let sorted = files.sorted { $0.path < $1.path }
            if let want = splitTotal(sorted[0].path), want != sorted.count { return nil }
            return RemoteModel(repo: repo, files: sorted)
        }.sorted { ($0.size, $0.id) < ($1.size, $1.id) }
    }

    static func splitTotal(_ path: String) -> Int? {
        guard let r = path.range(of: #"-\d{5}-of-\d{5}\.gguf$"#, options: .regularExpression) else { return nil }
        return Int(path[r].dropLast(5).suffix(5))
    }

    /// The name without `.gguf` and without `-00001-of-00002`.
    public static func baseName(_ path: String) -> String {
        path.replacingOccurrences(of: #"(-\d{5}-of-\d{5})?\.gguf$"#, with: "", options: [.regularExpression, .caseInsensitive])
    }
}

/// Cool, lightweight starting points that run comfortably on iPhone Duo without overheating.
/// Supports Agentic tool calling and Vision / OCR workflows.
public struct SuggestedModel: Sendable, Identifiable {
    public var remote: RemoteModel
    public var noteAr: String, noteEn: String
    public var id: String { remote.id }

    public static let all: [SuggestedModel] = [
        .init(remote: .init(repo: "unsloth/Qwen3.5-4B-GGUF", files: [.init(path: "Qwen3.5-4B-Q4_K_M.gguf", size: 2_740_937_888, sha256: nil)]),
              noteAr: "الأنسب لـ iPhone Duo: سريع وبارد، ممتاز للوكيل (Agentic) والأدوات.", noteEn: "Best for iPhone Duo: fast, cool, great for Agentic tools."),
        .init(remote: .init(repo: "unsloth/Qwen2.5-VL-3B-Instruct-GGUF", files: [.init(path: "Qwen2.5-VL-3B-Instruct-Q4_K_M.gguf", size: 1_930_000_000, sha256: nil)]),
              noteAr: "يدعم الرؤية (Vision) والوكيل بحجم خفيف مريح للرام والحرارة.", noteEn: "Vision + Agentic model sized comfortably for RAM and thermals."),
        .init(remote: .init(repo: "unsloth/Qwen3-1.7B-GGUF", files: [.init(path: "Qwen3-1.7B-Q4_K_M.gguf", size: 1_100_000_000, sha256: nil)]),
              noteAr: "خفيف جداً وبارد: استجابة فورية وأقل استهلاك للبطارية والحرارة.", noteEn: "Ultra-light and cool: instant replies with minimal battery and heat."),
    ]
}
