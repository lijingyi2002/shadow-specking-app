import Foundation

struct AISentenceGrammarPoint: Equatable {
    let title: String
    let explanation: String
}

struct AISentencePhrase: Equatable {
    let text: String
    let meaning: String
}

struct AISentenceWord: Equatable {
    let word: String
    let partOfSpeech: String
    let meaning: String
}

struct AISentenceAnalysis: Equatable {
    let translation: String
    let summary: String
    let grammar: [AISentenceGrammarPoint]
    let phrases: [AISentencePhrase]
    let vocabulary: [AISentenceWord]
    let usage: String

    var isEmpty: Bool {
        translation.isEmpty && summary.isEmpty && grammar.isEmpty && phrases.isEmpty && vocabulary.isEmpty && usage.isEmpty
    }

    var plainText: String {
        var parts: [String] = []
        if !translation.isEmpty { parts.append("整句翻译：\(translation)") }
        if !summary.isEmpty { parts.append("一句话理解：\(summary)") }
        if !grammar.isEmpty {
            parts.append("语法/句型：" + grammar.map { "\($0.title)：\($0.explanation)" }.joined(separator: "；"))
        }
        if !phrases.isEmpty {
            parts.append("重点词组：" + phrases.map { "\($0.text)：\($0.meaning)" }.joined(separator: "；"))
        }
        if !vocabulary.isEmpty {
            parts.append("关键词汇：" + vocabulary.map { "\($0.word) \($0.partOfSpeech)：\($0.meaning)" }.joined(separator: "；"))
        }
        if !usage.isEmpty { parts.append("使用场景：\(usage)") }
        return parts.joined(separator: "\n")
    }
}

enum AISentenceLearningError: LocalizedError {
    case invalidConfig
    case badResponse(String)
    case emptyAnalysis

    var errorDescription: String? {
        switch self {
        case .invalidConfig:
            return "请先在家长设置里填写 AI Base URL、模型和 API Key"
        case .badResponse(let message):
            return "AI 请求失败：\(message)"
        case .emptyAnalysis:
            return "AI 没有返回可用的整句解析，请重试"
        }
    }
}

struct AISentenceCoach {
    let config: AITranslationConfig

    func analyze(sentence: String, currentTranslation: String?, config: AITranslationConfig) async throws -> AISentenceAnalysis {
        guard config.isUsable else { throw AISentenceLearningError.invalidConfig }
        let system = """
        你是一位面向中学生的英语影子跟读教练。请针对一句英文字幕做准确、简洁的整句精读。
        只输出一个 JSON 对象，不要 Markdown、不要代码块、不要额外解释。字段必须为：
        {"translation":"自然的中文翻译","summary":"一句话说明意思、语气或说话人意图","grammar":[{"title":"句型或语法点","explanation":"用简单中文解释"}],"phrases":[{"text":"重点词组或搭配","meaning":"中文意思"}],"vocabulary":[{"word":"关键词","partOfSpeech":"词性","meaning":"在这句里的中文意思"}],"usage":"使用场景、语气或容易误解的地方"}
        grammar、phrases、vocabulary 各最多 3 项；没有内容就给空数组。不要编造原句没有的信息。
        """
        let translationLine = currentTranslation?.isEmpty == false ? "\n已有字幕翻译（可参考，不必照抄）：\(currentTranslation!)" : ""
        let user = "英文字幕：\(sentence)\(translationLine)\n请输出整句精读 JSON。"
        let content = try await request(messages: [
            ["role": "system", "content": system],
            ["role": "user", "content": user],
        ], config: config)
        guard let analysis = Self.parse(content), !analysis.isEmpty else {
            throw AISentenceLearningError.emptyAnalysis
        }
        return analysis
    }

    func ask(question: String, sentence: String, currentTranslation: String?, analysis: AISentenceAnalysis, history: [AISentenceChatMessage], config: AITranslationConfig) async throws -> String {
        guard config.isUsable else { throw AISentenceLearningError.invalidConfig }
        let system = """
        你是中学生的英语影子跟读教练。请围绕这句英文字幕回答学生的问题。
        用简体中文直接回答，先给结论，再给一个简短例句或记忆提示；不超过 160 字。
        不要输出 Markdown 表格或代码块；如果不确定，直接说不确定，不要编造。
        """
        var context = "当前英文字幕：\(sentence)"
        if let currentTranslation, !currentTranslation.isEmpty {
            context += "\n字幕翻译：\(currentTranslation)"
        }
        context += "\n已经给出的整句解析：\n\(analysis.plainText)"
        var messages: [[String: String]] = [
            ["role": "system", "content": system],
            ["role": "user", "content": context],
        ]
        for item in history.suffix(8) where !item.text.isEmpty {
            messages.append(["role": item.isUser ? "user" : "assistant", "content": item.text])
        }
        messages.append(["role": "user", "content": "学生的问题：\(question)"])
        let answer = try await request(messages: messages, config: config)
        let trimmed = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw AISentenceLearningError.emptyAnalysis }
        return trimmed
    }

    private func request(messages: [[String: String]], config: AITranslationConfig) async throws -> String {
        guard config.isUsable,
              let url = Self.chatEndpoint(baseURL: config.baseURL) else {
            throw AISentenceLearningError.invalidConfig
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 90
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization")
        let body: [String: Any] = [
            "model": config.model,
            "temperature": 0.25,
            "messages": messages,
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw AISentenceLearningError.badResponse("没有收到 HTTP 响应")
        }
        guard (200..<300).contains(http.statusCode) else {
            let text = String(data: data, encoding: .utf8) ?? ""
            throw AISentenceLearningError.badResponse("HTTP \(http.statusCode) \(text.prefix(200))")
        }
        let payload = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let choices = payload?["choices"] as? [[String: Any]]
        let message = choices?.first?["message"] as? [String: Any]
        let content = message?["content"] as? String ?? ""
        guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AISentenceLearningError.badResponse("返回内容为空")
        }
        return content
    }

    private static func chatEndpoint(baseURL: String) -> URL? {
        var base = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        if base.hasSuffix("/chat/completions") { return URL(string: base) }
        return URL(string: base + "/chat/completions")
    }

    static func parse(_ content: String) -> AISentenceAnalysis? {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let start = trimmed.firstIndex(of: "{"),
              let end = trimmed.lastIndex(of: "}"),
              start <= end else { return nil }
        let jsonText = String(trimmed[start...end])
        guard let data = jsonText.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        func text(_ value: Any?) -> String {
            if let value = value as? String { return value.trimmingCharacters(in: .whitespacesAndNewlines) }
            if let value = value as? NSNumber { return value.stringValue }
            return ""
        }
        let grammar: [AISentenceGrammarPoint] = (object["grammar"] as? [[String: Any]] ?? []).compactMap { item in
            let title = text(item["title"] ?? item["point"] ?? item["name"])
            let explanation = text(item["explanation"] ?? item["meaning"] ?? item["detail"])
            guard !title.isEmpty || !explanation.isEmpty else { return nil }
            return AISentenceGrammarPoint(title: title.isEmpty ? "句型" : title, explanation: explanation)
        }
        let phrases: [AISentencePhrase] = (object["phrases"] as? [[String: Any]] ?? []).compactMap { item in
            let phraseText = text(item["text"] ?? item["phrase"] ?? item["expression"])
            let meaning = text(item["meaning"] ?? item["explanation"] ?? item["translation"])
            guard !phraseText.isEmpty || !meaning.isEmpty else { return nil }
            return AISentencePhrase(text: phraseText, meaning: meaning)
        }
        let vocabulary: [AISentenceWord] = (object["vocabulary"] as? [[String: Any]] ?? []).compactMap { item in
            let word = text(item["word"] ?? item["term"])
            let part = text(item["partOfSpeech"] ?? item["part_of_speech"] ?? item["pos"])
            let meaning = text(item["meaning"] ?? item["translation"] ?? item["definition"])
            guard !word.isEmpty || !meaning.isEmpty else { return nil }
            return AISentenceWord(word: word, partOfSpeech: part, meaning: meaning)
        }
        let analysis = AISentenceAnalysis(
            translation: text(object["translation"]),
            summary: text(object["summary"]),
            grammar: grammar,
            phrases: phrases,
            vocabulary: vocabulary,
            usage: text(object["usage"] ?? object["note"])
        )
        return analysis.isEmpty ? nil : analysis
    }
}

struct AISentenceChatMessage: Identifiable, Equatable {
    let id = UUID()
    let text: String
    let isUser: Bool
}

@MainActor
final class AISentenceLearningCache {
    static let shared = AISentenceLearningCache()
    private var entries: [String: AISentenceAnalysis] = [:]

    func key(videoPath: String, sentence: String, config: AITranslationConfig) -> String {
        "\(config.baseURL)|\(config.model)|\(videoPath)|\(sentence)"
    }

    func get(_ key: String) -> AISentenceAnalysis? { entries[key] }
    func set(_ key: String, _ analysis: AISentenceAnalysis) { entries[key] = analysis }
}
