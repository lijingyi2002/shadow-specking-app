import Foundation

/// 翻译缓存：字幕行原文 -> 目标语言译文，按视频路径/引擎隔离。
///
/// Phase 1 用 JSON 文件；后续词汇/字幕数据迁移 SQLite 时一并替换。
final class TranslationCache {
    static let shared = TranslationCache()

    private var storage: [String: String] = [:]
    private let fileURL: URL

    private init() {
        let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        fileURL = directory.appendingPathComponent("translation-cache.json")
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode([String: String].self, from: data) {
            storage = decoded
        }
    }

    func get(videoPath: String, provider: String, target: String, source: String) -> String? {
        storage[key(videoPath: videoPath, provider: provider, target: target, source: source)]
    }

    func set(videoPath: String, provider: String, target: String, source: String, translation: String) {
        storage[key(videoPath: videoPath, provider: provider, target: target, source: source)] = translation
        save()
    }

    func clear() {
        storage.removeAll()
        try? FileManager.default.removeItem(at: fileURL)
    }

    private func key(videoPath: String, provider: String, target: String, source: String) -> String {
        "\(videoPath)|\(provider)|\(target)|\(source)"
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(storage) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
