import Foundation

// MARK: - 최소 HTTP/1.1 (NotchBridge 서버 전용)
//
// JSON 요청은 `Content-Length`가 있다. LocalSend 1.18(Rust, reqwest `wrap_stream`)은 업로드 본문 길이를 밝히지 않아
// `Transfer-Encoding: chunked`로 보낸다 — 서버는 `/upload`에서만 청크 본문을 받는다. 파이프라이닝은 받지 않는다.

nonisolated struct BridgeHTTPRequest: Sendable, Equatable {
    var method: String
    var path: String
    var query: [String: String]
    /// 키는 소문자.
    var headers: [String: String]
    /// 청크 본문이면 0(길이 미상) — `isChunked`로 구분한다.
    var contentLength: Int64
    var isChunked = false
}

nonisolated enum BridgeHTTPParseError: Error, Equatable {
    case malformed
    case headerTooLarge
    case unsupportedTransferEncoding
}

nonisolated enum BridgeHTTPParser {
    static let maxHeaderBytes = 64 * 1024
    private static let terminator = Data("\r\n\r\n".utf8)

    /// 버퍼에 헤더 끝(`\r\n\r\n`)이 오면 요청과 헤더 길이를 돌려준다. 아직이면 nil.
    static func parseHead(_ buffer: Data) throws -> (BridgeHTTPRequest, headerLength: Int)? {
        guard let range = buffer.range(of: terminator) else {
            if buffer.count > maxHeaderBytes { throw BridgeHTTPParseError.headerTooLarge }
            return nil
        }
        let headerLength = range.upperBound - buffer.startIndex
        guard headerLength <= maxHeaderBytes else { throw BridgeHTTPParseError.headerTooLarge }
        let text = String(decoding: buffer[buffer.startIndex..<range.lowerBound], as: UTF8.self)
        var lines = text.components(separatedBy: "\r\n")
        guard !lines.isEmpty else { throw BridgeHTTPParseError.malformed }
        let requestLine = lines.removeFirst().split(separator: " ", omittingEmptySubsequences: true)
        guard requestLine.count == 3, requestLine[2].hasPrefix("HTTP/1.") else { throw BridgeHTTPParseError.malformed }

        var headers: [String: String] = [:]
        for line in lines where !line.isEmpty {
            guard let colon = line.firstIndex(of: ":") else { throw BridgeHTTPParseError.malformed }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[key] = value
        }
        var isChunked = false
        if let encoding = headers["transfer-encoding"]?.lowercased(), encoding != "identity" {
            guard encoding == "chunked" else { throw BridgeHTTPParseError.unsupportedTransferEncoding }
            // 길이 표시가 둘이면 해석이 갈린다(request smuggling) — 받지 않는다.
            guard headers["content-length"] == nil else { throw BridgeHTTPParseError.malformed }
            isChunked = true
        }
        let length = Int64(headers["content-length"] ?? "0") ?? -1
        guard length >= 0 else { throw BridgeHTTPParseError.malformed }

        let target = String(requestLine[1])
        let components = URLComponents(string: target)
        var query: [String: String] = [:]
        for item in components?.queryItems ?? [] { query[item.name] = item.value ?? "" }
        let request = BridgeHTTPRequest(method: String(requestLine[0]).uppercased(),
                                        path: components?.path ?? target,
                                        query: query, headers: headers, contentLength: length, isChunked: isChunked)
        return (request, headerLength)
    }
}

/// `Transfer-Encoding: chunked` 본문을 읽는 대로 푼다(RFC 9112 §7.1). 청크 확장은 무시하고 트레일러는 읽고 버린다.
/// 내용 검증(크기·SHA-256)은 업로드 sink가 한다.
nonisolated struct BridgeChunkedDecoder {
    enum Failure: Error, Equatable { case malformed }

    /// 청크 크기 줄·트레일러 줄 한 줄의 상한.
    static let maxLineBytes = 4096
    static let maxTrailerBytes = 64 * 1024

    private enum State: Equatable {
        case size
        case data(remaining: Int64)
        case dataEnd
        case trailer
        case done
    }

    private var state = State.size
    private var line = Data()
    private var trailerBytes = 0

    var isComplete: Bool { state == .done }

    /// 받은 바이트에서 본문 바이트를 꺼낸다. 끝 청크와 트레일러를 읽으면 `isComplete` — 그 뒤 바이트는 무시한다.
    mutating func feed(_ input: Data) throws -> Data {
        var output = Data()
        var index = input.startIndex
        while index < input.endIndex, state != .done {
            if case .data(let remaining) = state {
                let count = Int(min(remaining, Int64(input.endIndex - index)))
                output.append(input[index..<(index + count)])
                index += count
                state = remaining == Int64(count) ? .dataEnd : .data(remaining: remaining - Int64(count))
                continue
            }
            let byte = input[index]
            index += 1
            guard let completed = try appendLineByte(byte) else { continue }
            try consumeLine(completed)
        }
        return output
    }

    /// CRLF로 끝난 줄(CRLF 제외)을 돌려준다. 아직이면 nil.
    private mutating func appendLineByte(_ byte: UInt8) throws -> Data? {
        line.append(byte)
        if state == .trailer {
            trailerBytes += 1
            guard trailerBytes <= Self.maxTrailerBytes else { throw Failure.malformed }
        }
        guard line.count <= Self.maxLineBytes + 2 else { throw Failure.malformed }
        guard byte == 0x0A else { return nil }
        guard line.count >= 2, line[line.endIndex - 2] == 0x0D else { throw Failure.malformed }
        defer { line = Data() }
        return line.dropLast(2)
    }

    private mutating func consumeLine(_ text: Data) throws {
        switch state {
        case .size:
            let size = try Self.chunkSize(text)
            state = size == 0 ? .trailer : .data(remaining: size)
        case .dataEnd:
            guard text.isEmpty else { throw Failure.malformed }
            state = .size
        case .trailer:
            if text.isEmpty { state = .done }
        case .data, .done:
            break
        }
    }

    /// `1A3F;ext=1` → 0x1A3F. hex 15자리(< 2^60)까지만 받아 넘침을 막는다.
    static func chunkSize(_ line: Data) throws -> Int64 {
        let text = String(decoding: line, as: UTF8.self)
        let digits = text.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
        let hex = digits.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
        guard (1...15).contains(hex.count), hex.allSatisfy(\.isHexDigit), let value = Int64(hex, radix: 16) else {
            throw Failure.malformed
        }
        return value
    }
}

/// 파일 본문을 메모리에 올리지 않고 조각씩 보내는 응답(가져가기 내려받기). 같은 인스턴스일 때만 같다고 본다.
nonisolated final class BridgeFileStream: @unchecked Sendable, Equatable {
    let url: URL
    let length: Int64
    let onProgress: @Sendable (Int64) -> Void
    let onFinish: @Sendable (Bool) -> Void

    init(url: URL, length: Int64, onProgress: @escaping @Sendable (Int64) -> Void, onFinish: @escaping @Sendable (Bool) -> Void) {
        self.url = url
        self.length = length
        self.onProgress = onProgress
        self.onFinish = onFinish
    }

    static func == (lhs: BridgeFileStream, rhs: BridgeFileStream) -> Bool { lhs === rhs }
}

/// 연결을 넘겨받을 쪽. `accept`가 false면 연결을 닫는다.
nonisolated final class BridgeUpgradeHandoff: Sendable, Equatable {
    let protocolName: String
    let accept: @Sendable (BridgeDisplayStream) -> Bool
    init(protocolName: String, accept: @escaping @Sendable (BridgeDisplayStream) -> Bool) { self.protocolName = protocolName; self.accept = accept }
    static func == (a: BridgeUpgradeHandoff, b: BridgeUpgradeHandoff) -> Bool { a === b }
    var head: Data { Data("HTTP/1.1 101 Switching Protocols\r\nUpgrade: \(protocolName)\r\nConnection: Upgrade\r\n\r\n".utf8) }
}

nonisolated struct BridgeHTTPResponse: Sendable, Equatable {
    var status: Int
    var body: Data
    var contentType: String?
    /// 있으면 `body` 대신 이 파일을 조각씩 보낸다(Content-Length = 파일 길이).
    var stream: BridgeFileStream? = nil
    /// 있으면 101로 답하고 이 연결을 화면 흐름으로 넘긴다(v0.1.4 B2) — 그 뒤로 HTTP가 아니다.
    var upgrade: BridgeUpgradeHandoff? = nil

    static func json<T: Encodable>(_ value: T, status: Int = 200) -> BridgeHTTPResponse {
        let data = (try? BridgeJSON.encoder().encode(value)) ?? Data("{}".utf8)
        return BridgeHTTPResponse(status: status, body: data, contentType: "application/json; charset=utf-8")
    }

    static func status(_ status: Int, message: String? = nil) -> BridgeHTTPResponse {
        guard let message else { return BridgeHTTPResponse(status: status, body: Data(), contentType: nil) }
        return json(BridgeErrorBody(message: message), status: status)
    }

    func serialized() -> Data {
        var head = "HTTP/1.1 \(status) \(Self.reason(status))\r\n"
        if let contentType { head += "Content-Type: \(contentType)\r\n" }
        head += "Content-Length: \(stream?.length ?? Int64(body.count))\r\nConnection: close\r\n\r\n"
        return stream == nil ? Data(head.utf8) + body : Data(head.utf8)
    }

    static func reason(_ status: Int) -> String {
        switch status {
        case 200: return "OK"
        case 204: return "No Content"
        case 400: return "Bad Request"
        case 401: return "Unauthorized"
        case 403: return "Forbidden"
        case 404: return "Not Found"
        case 409: return "Conflict"
        case 411: return "Length Required"
        case 413: return "Payload Too Large"
        case 422: return "Unprocessable Entity"
        case 429: return "Too Many Requests"
        case 503: return "Service Unavailable"
        default:  return status >= 500 ? "Internal Server Error" : "Error"
        }
    }
}
