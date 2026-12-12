import Foundation
import Network

/// 把 SMB 文件包装成 App 内 localhost HTTP Range 服务，交给 AVPlayer。
///
/// 这样播放器只认标准 HTTP，不需要知道 SMB；后面加 MKV/VLCKit 时也能复用同一个数据源。
final class LocalRangeServer {
    struct Source {
        let client: SMBClient
        let path: String
        let size: Int64
        let contentType: String
    }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "com.lizhenbang.shadowreading.range", qos: .userInitiated)
    private let lock = NSLock()
    private var sources: [String: Source] = [:]
    private(set) var port: UInt16 = 0
    private var started = false

    init() throws {
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        listener = try NWListener(using: parameters, on: .any)
    }

    /// 启动监听，返回实际端口。
    func start() async throws -> UInt16 {
        if started, port != 0 { return port }
        return try await withCheckedThrowingContinuation { continuation in
            var resumed = false
            listener.stateUpdateHandler = { [weak self] state in
                guard let self, !resumed else { return }
                switch state {
                case .ready:
                    self.port = self.listener.port?.rawValue ?? 0
                    self.started = true
                    resumed = true
                    continuation.resume(returning: self.port)
                case .failed(let error):
                    resumed = true
                    continuation.resume(throwing: error)
                default:
                    break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                self?.handle(connection)
            }
            listener.start(queue: queue)
        }
    }

    func stop() {
        listener.cancel()
        started = false
    }

    /// 注册一个 SMB 文件，返回给 AVPlayer 的 localhost URL。
    func register(path: String, size: Int64, client: SMBClient) -> URL? {
        let token = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let ext = (path as NSString).pathExtension.lowercased()
        let contentType: String
        switch ext {
        case "mp4", "m4v": contentType = "video/mp4"
        case "mov": contentType = "video/quicktime"
        default: contentType = "application/octet-stream"
        }
        lock.lock()
        sources[token] = Source(client: client, path: path, size: size, contentType: contentType)
        lock.unlock()
        guard port != 0, let url = URL(string: "http://localhost:\(port)/v/\(token)") else { return nil }
        return url
    }

    private func source(for token: String) -> Source? {
        lock.lock()
        defer { lock.unlock() }
        return sources[token]
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        receive(connection, buffer: Data())
    }

    private func receive(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else { connection.cancel(); return }
            var accumulated = buffer
            if let data { accumulated.append(data) }
            if let headerRange = accumulated.range(of: Data("\r\n\r\n".utf8)) {
                let headerData = accumulated[..<headerRange.lowerBound]
                self.respond(connection, header: Data(headerData))
            } else if isComplete || error != nil {
                connection.cancel()
            } else if accumulated.count > 64 * 1024 {
                connection.cancel()
            } else {
                self.receive(connection, buffer: accumulated)
            }
        }
    }

    private func respond(_ connection: NWConnection, header: Data) {
        guard let text = String(data: header, encoding: .utf8) else {
            connection.cancel(); return
        }
        let lines = text.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { connection.cancel(); return }
        let parts = requestLine.components(separatedBy: " ")
        guard parts.count >= 2 else { connection.cancel(); return }
        let method = parts[0]
        let rawPath = parts[1]
        guard let token = rawPath.split(separator: "/").last.map(String.init) else {
            sendStatus(connection, code: 400); return
        }
        guard let source = source(for: token) else {
            sendStatus(connection, code: 404); return
        }

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[key] = value
        }

        let parsed = parseRange(headers["range"], size: source.size)
        var requested: (start: Int64, end: Int64)?
        switch parsed {
        case .none:
            requested = nil
        case .range(let start, let end):
            requested = (start, end)
        case .invalid:
            var response = "HTTP/1.1 416 Range Not Satisfiable\r\n"
            response += "Content-Range: bytes */\(source.size)\r\n"
            response += "Connection: close\r\n\r\n"
            connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
            return
        }

        let start = requested?.start ?? 0
        let end = min(requested?.end ?? (source.size - 1), source.size - 1)
        let length = max(0, end - start + 1)
        let status = requested == nil ? "200 OK" : "206 Partial Content"
        var response = "HTTP/1.1 \(status)\r\n"
        response += "Content-Type: \(source.contentType)\r\n"
        response += "Content-Length: \(length)\r\n"
        response += "Accept-Ranges: bytes\r\n"
        response += "Cache-Control: no-store\r\n"
        response += "Connection: close\r\n"
        if requested != nil {
            response += "Content-Range: bytes \(start)-\(end)/\(source.size)\r\n"
        }
        response += "\r\n"
        let headerBytes = Data(response.utf8)

        if method.uppercased() == "HEAD" {
            connection.send(content: headerBytes, completion: .contentProcessed { _ in connection.cancel() })
            return
        }

        print("[Range] \(start)-\(end)/\(source.size) path=\(source.path)")
        Task {
            do {
                try await self.send(headerBytes, on: connection)
                try await self.streamBody(
                    connection: connection,
                    source: source,
                    start: start,
                    end: end
                )
                connection.cancel()
            } catch {
                print("[Range] read failed: \(error.localizedDescription)")
                connection.cancel()
            }
        }
    }

    private enum ParsedRange {
        case none
        case range(start: Int64, end: Int64)
        case invalid
    }

    private func parseRange(_ header: String?, size: Int64) -> ParsedRange {
        guard let header, header.lowercased().hasPrefix("bytes=") else { return .none }
        let spec = header.dropFirst("bytes=".count)
        let parts = spec.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2, size > 0 else { return .invalid }
        let startText = String(parts[0]).trimmingCharacters(in: .whitespaces)
        let endText = String(parts[1]).trimmingCharacters(in: .whitespaces)
        if startText.isEmpty {
            guard let suffix = Int64(endText), suffix > 0 else { return .invalid }
            return .range(start: max(0, size - suffix), end: size - 1)
        }
        guard let start = Int64(startText) else { return .invalid }
        let end = endText.isEmpty ? size - 1 : (Int64(endText) ?? -1)
        guard start >= 0, start < size, end >= start else { return .invalid }
        return .range(start: start, end: min(end, size - 1))
    }


    /// 按块读取并发送，避免把 100MB+ 的 Range 一次性读进内存。
    private func streamBody(connection: NWConnection, source: Source, start: Int64, end: Int64) async throws {
        let chunkSize: Int64 = 2 * 1024 * 1024
        var cursor = start
        while cursor <= end {
            let chunkEnd = min(cursor + chunkSize - 1, end)
            let data = try await source.client.read(path: source.path, range: cursor..<(chunkEnd + 1))
            if data.isEmpty { break }
            try await send(data, on: connection)
            cursor = chunkEnd + 1
        }
    }

    @discardableResult
    private func send(_ data: Data, on connection: NWConnection) async throws -> Bool {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            })
        }
        return true
    }

    private func sendStatus(_ connection: NWConnection, code: Int) {
        let text: String
        switch code {
        case 400: text = "400 Bad Request"
        case 404: text = "404 Not Found"
        case 502: text = "502 Bad Gateway"
        default: text = "500 Internal Server Error"
        }
        let response = "HTTP/1.1 \(text)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
    }
}
