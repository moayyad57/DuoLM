import Foundation

public struct HTTPRequest: Equatable, Sendable {
    public var method: String, path: String, headers: [String: String], body: Data
    public init(method: String, path: String, headers: [String: String] = [:], body: Data = Data()) {
        self.method = method; self.path = path; self.headers = headers; self.body = body
    }
}

/// Collects the bytes of one request. One request per connection, which is what the API needs.
public struct HTTPRequestParser: Sendable {
    public enum State: Equatable, Sendable { case needMore, complete(HTTPRequest), invalid(Int) }
    private var buffer = Data()
    private let maxHeader: Int, maxBody: Int
    public init(maxHeader: Int = 32 << 10, maxBody: Int = 8 << 20) { self.maxHeader = maxHeader; self.maxBody = maxBody }

    public mutating func append(_ data: Data) -> State {
        buffer.append(data)
        guard let end = buffer.range(of: Data("\r\n\r\n".utf8)) else { return buffer.count > maxHeader ? .invalid(431) : .needMore }
        guard end.lowerBound - buffer.startIndex <= maxHeader else { return .invalid(431) }
        let lines = String(decoding: buffer[buffer.startIndex..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let first = lines[0].split(separator: " ")
        guard first.count == 3, first[2].hasPrefix("HTTP/1.") else { return .invalid(400) }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { return .invalid(400) }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        if headers["transfer-encoding"] != nil { return .invalid(411) }
        let length = headers["content-length"].map { Int($0) ?? -1 } ?? 0
        guard length >= 0 else { return .invalid(400) }
        guard length <= maxBody else { return .invalid(413) }
        let have = buffer.endIndex - end.upperBound
        guard have >= length else { return .needMore }
        let path = String(first[1].split(separator: "?", omittingEmptySubsequences: false)[0])
        return .complete(HTTPRequest(method: String(first[0]), path: path, headers: headers,
                                     body: buffer.subdata(in: end.upperBound..<(end.upperBound + length))))
    }
}

public struct HTTPResponse: Equatable, Sendable {
    public var status: Int, contentType: String, body: Data
    public init(_ status: Int, json: JSONValue) { self.status = status; contentType = "application/json"; body = Data(json.text.utf8) }
    public init(_ status: Int, text: String, type: String = "text/plain; charset=utf-8") { self.status = status; contentType = type; body = Data(text.utf8) }
    public init(_ status: Int, data: Data, type: String) { self.status = status; contentType = type; body = data }

    public static func error(_ status: Int, _ message: String) -> HTTPResponse {
        HTTPResponse(status, json: .object(["error": .object(["message": .string(message), "code": .number(Double(status))])]))
    }
    static let reasons = [200: "OK", 204: "No Content", 400: "Bad Request", 401: "Unauthorized", 404: "Not Found", 405: "Method Not Allowed",
                          411: "Length Required", 413: "Content Too Large", 431: "Request Header Fields Too Large", 500: "Internal Server Error", 503: "Service Unavailable"]

    public var encoded: Data { Self.head(status, contentType, length: body.count) + body }

    public static func head(_ status: Int, _ type: String, length: Int?) -> Data {
        var h = "HTTP/1.1 \(status) \(reasons[status] ?? "Status")\r\nContent-Type: \(type)\r\nConnection: close\r\nCache-Control: no-store\r\n"
        if let length { h += "Content-Length: \(length)\r\n" }
        return Data((h + "\r\n").utf8)
    }
}
