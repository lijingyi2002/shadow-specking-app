import Foundation
import SwiftUI

/// 收藏的一句台词；按视频路径 + 句首时间（毫秒）唯一。
struct FavoriteSentence: Codable, Identifiable, Hashable {
    let id: String
    let videoPath: String
    let mediaTitle: String
    let showTitle: String
    let code: String
    let lineIndex: Int
    /// 视频原始时间轴（已含字幕偏移），用于跳转到该句。
    let start: Double
    let end: Double
    let en: String
    let cn: String?
    let isLocal: Bool
    let createdAt: Double

    var thumbPath: String? {
        guard !isLocal else { return nil }
        let base = (videoPath as NSString).deletingPathExtension
        return base + "-thumb.jpg"
    }

    var meta: String {
        let parts = [showTitle, code].filter { !$0.isEmpty }
        return parts.isEmpty ? mediaTitle : parts.joined(separator: " · ")
    }

    static func key(videoPath: String, start: Double) -> String {
        "\(videoPath)#\(Int((start * 1000).rounded()))"
    }
}

/// 句子收藏（App 沙盒 `Documents/favorites.json`），全局共享。
@MainActor
final class FavoriteSentenceStore: ObservableObject {
    static let shared = FavoriteSentenceStore()

    @Published private(set) var items: [FavoriteSentence] = []

    private let fileURL: URL

    private init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        fileURL = docs.appendingPathComponent("favorites.json")
        load()
    }

    func isFavorite(videoPath: String, start: Double) -> Bool {
        let id = FavoriteSentence.key(videoPath: videoPath, start: start)
        return items.contains { $0.id == id }
    }

    func toggle(_ favorite: FavoriteSentence) {
        if let index = items.firstIndex(where: { $0.id == favorite.id }) {
            items.remove(at: index)
            Diagnostics.log("favorite remove line=\(favorite.lineIndex) id=\(favorite.id)")
        } else {
            items.insert(favorite, at: 0)
            Diagnostics.log("favorite add line=\(favorite.lineIndex) media=\(favorite.mediaTitle)")
        }
        save()
    }

    func remove(id: String) {
        if let index = items.firstIndex(where: { $0.id == id }) {
            items.remove(at: index)
            save()
        }
    }

    func remove(_ favorite: FavoriteSentence) {
        remove(id: favorite.id)
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        do {
            items = try JSONDecoder().decode([FavoriteSentence].self, from: data)
                .sorted { $0.createdAt > $1.createdAt }
        } catch {
            Diagnostics.log("favorite load failed: \(error.localizedDescription)")
        }
    }

    private func save() {
        do {
            let data = try JSONEncoder().encode(items)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            Diagnostics.log("favorite save failed: \(error.localizedDescription)")
        }
    }
}
