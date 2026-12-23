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

/// 分段规则升级后，旧收藏可能需要展开成多条新台本行。
/// 这里保持纯函数逻辑，方便用合成数据独立测试；不读写文件和 UI。
enum FavoriteSentenceMigration {
    static let overlapTolerance = 0.05

    static func expandedFavorites(
        from items: [FavoriteSentence],
        videoPath: String,
        lines: [SubtitleLine],
        subtitleOffset: Double
    ) -> [FavoriteSentence] {
        guard !lines.isEmpty else { return items }
        guard items.contains(where: { $0.videoPath == videoPath }) else { return items }

        var existingByID: [String: FavoriteSentence] = [:]
        for item in items where existingByID[item.id] == nil {
            existingByID[item.id] = item
        }

        var emittedIDs = Set<String>()
        var result: [FavoriteSentence] = []
        result.reserveCapacity(items.count)

        for item in items {
            guard item.videoPath == videoPath else {
                result.append(item)
                continue
            }

            // 如果收藏已经精确对应某条新台本，只保留这一行，避免相邻字幕轻微重叠时
            // 在重复 reconcile 中继续向旁边扩展。
            let exactMatch = lines.enumerated().first { _, line in
                let lineStart = line.start + subtitleOffset
                let lineEnd = line.end + subtitleOffset
                return abs(lineStart - item.start) <= overlapTolerance
                    && abs(lineEnd - item.end) <= overlapTolerance
            }
            let matches: [(offset: Int, element: SubtitleLine)]
            if let exactMatch {
                matches = [exactMatch]
            } else {
                matches = lines.enumerated().filter { _, line in
                    let lineStart = line.start + subtitleOffset
                    let lineEnd = line.end + subtitleOffset
                    let overlap = min(item.end, lineEnd) - max(item.start, lineStart)
                    return overlap > overlapTolerance || abs(lineStart - item.start) <= overlapTolerance
                }
            }

            if matches.isEmpty {
                if emittedIDs.insert(item.id).inserted {
                    result.append(item)
                }
                continue
            }

            for (index, line) in matches {
                let lineStart = line.start + subtitleOffset
                let lineEnd = line.end + subtitleOffset
                let id = FavoriteSentence.key(videoPath: videoPath, start: lineStart)
                guard emittedIDs.insert(id).inserted else { continue }

                let template = existingByID[id] ?? item
                result.append(FavoriteSentence(
                    id: id,
                    videoPath: videoPath,
                    mediaTitle: template.mediaTitle,
                    showTitle: template.showTitle,
                    code: template.code,
                    lineIndex: index,
                    start: lineStart,
                    end: lineEnd,
                    en: line.en,
                    cn: line.cn,
                    isLocal: template.isLocal,
                    createdAt: template.createdAt
                ))
            }
        }

        return result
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

    /// 视频台本加载后调用：把因分段规则变化而拆成多行的旧收藏展开。
    /// 对同一视频重复调用是幂等的；不匹配的旧收藏保留，避免数据丢失。
    func reconcile(videoPath: String, lines: [SubtitleLine], subtitleOffset: Double) {
        let oldCount = items.filter { $0.videoPath == videoPath }.count
        let updated = FavoriteSentenceMigration.expandedFavorites(
            from: items,
            videoPath: videoPath,
            lines: lines,
            subtitleOffset: subtitleOffset
        )
        guard updated != items else { return }
        items = updated
        save()
        let newCount = items.filter { $0.videoPath == videoPath }.count
        Diagnostics.log("favorite reconcile video=\(videoPath) old=\(oldCount) expanded=\(newCount)")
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
