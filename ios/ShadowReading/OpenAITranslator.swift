import Foundation

struct AITranslationConfig {
    let baseURL: String
    let model: String
    let apiKey: String

    var isUsable: Bool {
        !baseURL.trimmingCharacters(in: .whitespaces).isEmpty
            && !model.trimmingCharacters(in: .whitespaces).isEmpty
            && !apiKey.trimmingCharacters(in: .whitespaces).isEmpty
    }
}

enum TranslationFailure: LocalizedError {
    case invalidConfig
    case badResponse(String)
    case countMismatch

    var errorDescription: String? {
        switch self {
        case .invalidConfig: return "AI 翻译配置不完整"
        case .badResponse(let message): return "AI 翻译失败：\(message)"
        case .countMismatch: return "AI 返回的句子数量与原文不一致"
        }
    }
}

/// OpenAI 兼容接口（DeepSeek / OpenAI / 自建）的字幕批量翻译。
struct OpenAITranslator {
    func translate(lines: [String], config: AITranslationConfig) async throws -> [String] {
        guard config.isUsable else { throw TranslationFailure.invalidConfig }
        var results: [String] = []
        for chunk in lines.chunked(into: 20) {
            let translated = try await translateChunk(chunk, config: config)
            guard translated.count == chunk.count else { throw TranslationFailure.countMismatch }
            results.append(contentsOf: translated)
        }
        return results
    }

    private func translateChunk(_ chunk: [String], config: AITranslationConfig) async throws -> [String] {
        let inputData = try JSONEncoder().encode(chunk)
        let inputJSON = String(data: inputData, encoding: .utf8) ?? "[]"
        let endpoint = chatEndpoint(baseURL: config.baseURL)
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 90
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization")
        let body: [String: Any] = [
            "model": config.model,
            "temperature": 0.2,
            "messages": [
                [
                    "role": "system",
                    "content": "你是英语学习字幕翻译。把输入 JSON 数组里的每条英文字幕翻译成简体中文；保留人名、感叹词和语气；只输出同长度的 JSON 字符串数组，不要 Markdown、不要解释。",
                ],
                [
                    "role": "user",
                    "content": inputJSON,
                ],
            ],
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw TranslationFailure.badResponse("没有收到 HTTP 响应")
        }
        guard (200..<300).contains(http.statusCode) else {
            let text = String(data: data, encoding: .utf8) ?? ""
            throw TranslationFailure.badResponse("HTTP \(http.statusCode) \(text.prefix(200))")
        }
        let payload = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let choices = payload?["choices"] as? [[String: Any]]
        let message = choices?.first?["message"] as? [String: Any]
        let content = message?["content"] as? String ?? ""
        let jsonText = extractJSONArray(from: content)
        guard let jsonData = jsonText.data(using: .utf8),
              let translated = try? JSONDecoder().decode([String].self, from: jsonData) else {
            throw TranslationFailure.badResponse("返回内容不是 JSON 字符串数组")
        }
        return translated
    }

    private func chatEndpoint(baseURL: String) -> URL {
        var base = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        if base.hasSuffix("/chat/completions") {
            return URL(string: base) ?? URL(string: "https://api.deepseek.com/v1/chat/completions")!
        }
        return URL(string: base + "/chat/completions") ?? URL(string: "https://api.deepseek.com/v1/chat/completions")!
    }

    private func extractJSONArray(from content: String) -> String {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        if let start = trimmed.firstIndex(of: "["), let end = trimmed.lastIndex(of: "]") {
            return String(trimmed[start...end])
        }
        return trimmed
    }
}

extension Array {
    func chunked(into size: Int) -> [[Element]] {
        guard size > 0 else { return [self] }
        return stride(from: 0, to: count, by: size).map {
            Array(self[$0..<Swift.min($0 + size, count)])
        }
    }
}
