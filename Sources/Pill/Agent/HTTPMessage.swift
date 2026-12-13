import Foundation

/// One HTTP/1.1 request, as far as Pill's loopback MCP server needs it.
struct HTTPRequest {
    let method: String
    let path: String
    /// Header names lowercased.
    let headers: [String: String]
    let body: Data
}

/// Incremental HTTP/1.1 request parser: feed it bytes as they arrive, take requests out.
/// Only what the MCP client sends is supported: Content-Length bodies, no chunked uploads.
struct HTTPRequestParser {
    enum Failure: Error, Equatable { case malformed, tooLarge, unsupported }

    static let maxHeaderBytes = 16 * 1024
    static let maxBodyBytes = 4 * 1024 * 1024

    private var buffer = Data()

    mutating func feed(_ data: Data) { buffer.append(data) }

    /// The next complete request, nil if more bytes are needed.
    mutating func next() throws -> HTTPRequest? {
        guard let end = buffer.range(of: Data("\r\n\r\n".utf8)) else {
            if buffer.count > Self.maxHeaderBytes { throw Failure.tooLarge }
            return nil
        }
        guard let head = String(data: buffer[buffer.startIndex..<end.lowerBound], encoding: .utf8) else {
            throw Failure.malformed
        }
        var lines = head.components(separatedBy: "\r\n")
        let start = lines.removeFirst().split(separator: " ")
        guard start.count == 3, start[2].hasPrefix("HTTP/1.") else { throw Failure.malformed }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { throw Failure.malformed }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            headers[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        if headers["transfer-encoding"] != nil { throw Failure.unsupported }
        let length = Int(headers["content-length"] ?? "0") ?? -1
        guard length >= 0 else { throw Failure.malformed }
        guard length <= Self.maxBodyBytes else { throw Failure.tooLarge }
        let bodyStart = end.upperBound
        guard buffer.distance(from: bodyStart, to: buffer.endIndex) >= length else { return nil }
        let bodyEnd = buffer.index(bodyStart, offsetBy: length)
        let request = HTTPRequest(method: String(start[0]), path: String(start[1]),
                                  headers: headers, body: Data(buffer[bodyStart..<bodyEnd]))
        buffer = Data(buffer[bodyEnd...])
        return request
    }
}

/// An HTTP/1.1 response, serialized for the wire.
struct HTTPResponse {
    let status: Int
    var headers: [String: String] = [:]
    var body = Data()

    static func json(_ object: Any, status: Int = 200) -> HTTPResponse {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes])) ?? Data()
        return HTTPResponse(status: status, headers: ["Content-Type": "application/json"], body: data)
    }

    static func empty(_ status: Int) -> HTTPResponse { HTTPResponse(status: status) }

    var data: Data {
        let reason = [200: "OK", 202: "Accepted", 400: "Bad Request", 401: "Unauthorized",
                      403: "Forbidden", 404: "Not Found", 405: "Method Not Allowed",
                      413: "Payload Too Large"][status] ?? "Error"
        var head = "HTTP/1.1 \(status) \(reason)\r\n"
        for (k, v) in headers { head += "\(k): \(v)\r\n" }
        head += "Content-Length: \(body.count)\r\n\r\n"
        return Data(head.utf8) + body
    }
}
