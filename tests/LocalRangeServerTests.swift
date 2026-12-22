import Foundation

// LocalRangeServer 本机集成测试：真实起 NWListener + 本机 HTTP，验证 Range 语义、
// Source 淘汰上限与 unregister 生命周期。运行 ./scripts/test-range-server.sh

let chunkSize = Int64(2 * 1024 * 1024)
let payloadSize = Int(5 * chunkSize) + 1234

func makePayload(_ size: Int) -> Data {
    Data((0..<size).map { UInt8($0 % 251) })
}

let testSession: URLSession = {
    let config = URLSessionConfiguration.ephemeral
    config.urlCache = nil
    config.requestCachePolicy = .reloadIgnoringLocalCacheData
    return URLSession(configuration: config)
}()

struct Response {
    let status: Int
    let headers: [String: String]
    let body: Data

    func header(_ name: String) -> String? { headers[name.lowercased()] }
}

func startServer() async throws -> LocalRangeServer {
    let server = try LocalRangeServer()
    _ = try await server.start()
    return server
}

/// register() 返回的是 localhost URL；测试统一走 127.0.0.1 避免 IPv6 解析差异。
func loopbackURL(_ registered: URL, port: UInt16) -> URL {
    URL(string: "http://127.0.0.1:\(port)/v/\(registered.lastPathComponent)")!
}

func send(_ url: URL, method: String = "GET", range: String? = nil) async throws -> Response {
    var request = URLRequest(url: url)
    request.httpMethod = method
    if let range { request.setValue(range, forHTTPHeaderField: "Range") }
    let (data, response) = try await testSession.data(for: request)
    guard let http = response as? HTTPURLResponse else {
        throw NSError(domain: "test", code: -1, userInfo: [NSLocalizedDescriptionKey: "非 HTTP 响应"])
    }
    var headers: [String: String] = [:]
    for (key, value) in http.allHeaderFields {
        guard let key = key as? String else { continue }
        headers[key.lowercased()] = value as? String
    }
    return Response(status: http.statusCode, headers: headers, body: data)
}

@main
struct LocalRangeServerTests {
    static func main() async {
        startWatchdog()
        let payload = makePayload(payloadSize)

        await testFullGetStreamsChunked(payload)
        await testRangeRequest(payload)
        await testSuffixAndOpenEndedRange(payload)
        await testInvalidRange(payload)
        await testUnknownToken(payload)
        await testHeadRequest(payload)
        await testCacheReuse(payload)
        await testUnregisterReleasesSource(payload)
        await testEvictionKeepsRecentSources(payload)
        await testStopClearsSources(payload)

        finish("LocalRangeServer")
    }

    /// 无 Range 的整文件请求：200 + 完整 body，按 2MB 对齐分块读取。
    static func testFullGetStreamsChunked(_ payload: Data) async {
        do {
            let server = try await startServer()
            defer { server.stop() }
            let client = SMBClient(payload: payload)
            guard let registered = server.register(path: "/media/movie.mp4", size: Int64(payload.count), client: client) else {
                check(false, "register 应返回 URL")
                return
            }
            check(server.sourceCount == 1, "注册后应保留 1 个 Source")

            let response = try await send(loopbackURL(registered, port: server.port))
            check(response.status == 200, "整文件请求应返回 200，实际 \(response.status)")
            check(response.header("content-type") == "video/mp4", "mp4 应返回 video/mp4")
            check(response.header("accept-ranges") == "bytes", "应声明 Accept-Ranges")
            check(response.body == payload, "整文件 body 应与源数据一致（\(response.body.count) vs \(payload.count)）")
            let expectedChunks = Int((Int64(payload.count) + chunkSize - 1) / chunkSize)
            check(
                client.readCount == expectedChunks,
                "整文件应按 2MB 对齐读 \(expectedChunks) 块，实际 \(client.readCount)"
            )
            check(
                client.requestedRanges.first?.lowerBound == 0,
                "首个分块应从 0 开始"
            )
        } catch {
            check(false, "整文件请求异常：\(error)")
        }
    }

    /// bytes=start-end：206 + Content-Range + 精确字节。
    static func testRangeRequest(_ payload: Data) async {
        do {
            let server = try await startServer()
            defer { server.stop() }
            let client = SMBClient(payload: payload)
            guard let registered = server.register(path: "/media/movie.mp4", size: Int64(payload.count), client: client) else {
                check(false, "register 应返回 URL")
                return
            }

            let response = try await send(loopbackURL(registered, port: server.port), range: "bytes=0-1023")
            check(response.status == 206, "Range 请求应返回 206，实际 \(response.status)")
            check(
                response.header("content-range") == "bytes 0-1023/\(payload.count)",
                "Content-Range 应为 bytes 0-1023/\(payload.count)，实际 \(response.header("content-range") ?? "nil")"
            )
            check(response.body == payload.subdata(in: 0..<1024), "body 应为前 1024 字节")
            check(client.readCount == 1, "单块 Range 应只读 1 次，实际 \(client.readCount)")
        } catch {
            check(false, "Range 请求异常：\(error)")
        }
    }

    /// 后缀 Range（bytes=-N）与开区间 Range（bytes=N-）。
    static func testSuffixAndOpenEndedRange(_ payload: Data) async {
        do {
            let server = try await startServer()
            defer { server.stop() }
            let client = SMBClient(payload: payload)
            guard let registered = server.register(path: "/media/movie.mp4", size: Int64(payload.count), client: client) else {
                check(false, "register 应返回 URL")
                return
            }
            let url = loopbackURL(registered, port: server.port)

            let suffix = try await send(url, range: "bytes=-512")
            check(suffix.status == 206, "后缀 Range 应返回 206，实际 \(suffix.status)")
            check(suffix.body == payload.suffix(512), "后缀 Range 应返回末尾 512 字节")

            let openEnded = try await send(url, range: "bytes=\(payload.count - 100)-")
            check(openEnded.status == 206, "开区间 Range 应返回 206，实际 \(openEnded.status)")
            check(openEnded.body == payload.suffix(100), "开区间 Range 应返回到文件末尾")
        } catch {
            check(false, "后缀/开区间 Range 异常：\(error)")
        }
    }

    /// 越界、end < start、非法数字都应返回 416。
    static func testInvalidRange(_ payload: Data) async {
        do {
            let server = try await startServer()
            defer { server.stop() }
            let client = SMBClient(payload: payload)
            guard let registered = server.register(path: "/media/movie.mp4", size: Int64(payload.count), client: client) else {
                check(false, "register 应返回 URL")
                return
            }
            let url = loopbackURL(registered, port: server.port)

            for spec in ["bytes=\(payload.count)-", "bytes=100-50", "bytes=abc-def", "bytes=-0"] {
                let response = try await send(url, range: spec)
                check(response.status == 416, "\(spec) 应返回 416，实际 \(response.status)")
                check(
                    response.header("content-range") == "bytes */\(payload.count)",
                    "\(spec) 应带 Content-Range: bytes */size"
                )
            }
        } catch {
            check(false, "非法 Range 异常：\(error)")
        }
    }

    /// 未知 token 返回 404。
    static func testUnknownToken(_ payload: Data) async {
        do {
            let server = try await startServer()
            defer { server.stop() }
            _ = SMBClient(payload: payload)
            let url = URL(string: "http://127.0.0.1:\(server.port)/v/deadbeefdeadbeef")!
            let response = try await send(url)
            check(response.status == 404, "未知 token 应返回 404，实际 \(response.status)")
        } catch {
            check(false, "未知 token 请求异常：\(error)")
        }
    }

    /// HEAD 只回响应头，不回 body。
    static func testHeadRequest(_ payload: Data) async {
        do {
            let server = try await startServer()
            defer { server.stop() }
            let client = SMBClient(payload: payload)
            guard let registered = server.register(path: "/media/movie.mp4", size: Int64(payload.count), client: client) else {
                check(false, "register 应返回 URL")
                return
            }

            let response = try await send(loopbackURL(registered, port: server.port), method: "HEAD")
            check(response.status == 200, "HEAD 应返回 200，实际 \(response.status)")
            check(response.header("content-length") == "\(payload.count)", "HEAD 应带 Content-Length")
            check(response.body.isEmpty, "HEAD 不应返回 body")
            check(client.readCount == 0, "HEAD 不应触发 SMB 读取")
        } catch {
            check(false, "HEAD 请求异常：\(error)")
        }
    }

    /// 同一块重复请求应命中 RangeCache，不再走 SMB。
    static func testCacheReuse(_ payload: Data) async {
        do {
            let server = try await startServer()
            defer { server.stop() }
            let client = SMBClient(payload: payload)
            guard let registered = server.register(path: "/media/movie.mp4", size: Int64(payload.count), client: client) else {
                check(false, "register 应返回 URL")
                return
            }
            let url = loopbackURL(registered, port: server.port)

            let first = try await send(url, range: "bytes=0-1023")
            check(first.status == 206, "首次 Range 应返回 206")
            check(client.readCount == 1, "首次应读 1 次，实际 \(client.readCount)")

            let second = try await send(url, range: "bytes=0-1023")
            check(second.status == 206, "再次 Range 应返回 206")
            check(second.body == first.body, "缓存命中应返回相同 body")
            check(client.readCount == 1, "缓存命中不应再读 SMB，实际 \(client.readCount)")
        } catch {
            check(false, "缓存复用异常：\(error)")
        }
    }

    /// unregister 后 Source 及其 RangeCache 释放，URL 失效。
    static func testUnregisterReleasesSource(_ payload: Data) async {
        do {
            let server = try await startServer()
            defer { server.stop() }
            let client = SMBClient(payload: payload)
            guard let registered = server.register(path: "/media/movie.mp4", size: Int64(payload.count), client: client) else {
                check(false, "register 应返回 URL")
                return
            }
            let url = loopbackURL(registered, port: server.port)

            let before = try await send(url, range: "bytes=0-1023")
            check(before.status == 206, "注销前应可读取")

            // 用 register 返回的原始 URL 注销，覆盖 token 解析路径。
            server.unregister(url: registered)
            check(server.sourceCount == 0, "unregister 后不应保留 Source")

            let after = try await send(url, range: "bytes=0-1023")
            check(after.status == 404, "注销后应返回 404，实际 \(after.status)")

            // 重复注销不应崩溃。
            server.unregister(url: registered)
            check(server.sourceCount == 0, "重复 unregister 应保持 0")
        } catch {
            check(false, "unregister 异常：\(error)")
        }
    }

    /// 超过 maxSources 时淘汰最早的 Source，保留最近的。
    static func testEvictionKeepsRecentSources(_ payload: Data) async {
        do {
            let server = try await startServer()
            defer { server.stop() }
            let client = SMBClient(payload: payload)
            var urls: [URL] = []
            for index in 0..<(LocalRangeServer.maxSources + 1) {
                guard let registered = server.register(
                    path: "/media/ep\(index).mp4",
                    size: Int64(payload.count),
                    client: client
                ) else {
                    check(false, "register #\(index) 应返回 URL")
                    return
                }
                urls.append(loopbackURL(registered, port: server.port))
            }

            check(
                server.sourceCount == LocalRangeServer.maxSources,
                "应只保留 \(LocalRangeServer.maxSources) 个 Source，实际 \(server.sourceCount)"
            )

            let evicted = try await send(urls[0], range: "bytes=0-1023")
            check(evicted.status == 404, "最早的 Source 应被淘汰（404），实际 \(evicted.status)")

            for index in 1...LocalRangeServer.maxSources {
                let response = try await send(urls[index], range: "bytes=0-1023")
                check(response.status == 206, "Source #\(index) 应仍可读取，实际 \(response.status)")
            }
        } catch {
            check(false, "淘汰策略异常：\(error)")
        }
    }

    /// stop() 清空全部 Source；停掉后 register 不应再产生 Source。
    static func testStopClearsSources(_ payload: Data) async {
        do {
            let server = try await startServer()
            let client = SMBClient(payload: payload)
            guard server.register(path: "/media/movie.mp4", size: Int64(payload.count), client: client) != nil else {
                check(false, "register 应返回 URL")
                return
            }
            check(server.sourceCount == 1, "注册后应有 1 个 Source")

            server.stop()
            check(server.sourceCount == 0, "stop() 后应清空 Source")

            let afterStop = server.register(path: "/media/other.mp4", size: Int64(payload.count), client: client)
            check(afterStop == nil, "监听已停时 register 应返回 nil")
            check(server.sourceCount == 0, "监听已停时不应留下 Source")
        } catch {
            check(false, "stop 清理异常：\(error)")
        }
    }
}
