import Foundation

struct VideoEpisode: Identifiable, Hashable {
    let path: String
    let name: String
    let size: Int64
    let modified: Date?
    let showTitle: String
    let season: Int?
    let episode: Int?
    let episodeTitle: String?
    let code: String

    var id: String { path }

    var displayTitle: String {
        if let episodeTitle, !episodeTitle.isEmpty { return episodeTitle }
        if let episode { return "第 \(episode) 集" }
        return cleanBase
    }

    var subtitle: String {
        code.isEmpty ? cleanBase : code
    }

    var thumbPath: String? {
        let base = (path as NSString).deletingPathExtension
        return base + "-thumb.jpg"
    }

    var cleanBase: String {
        var text = (name as NSString).deletingPathExtension
        text = text.replacingOccurrences(of: "_", with: " ")
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct ShowSummary: Identifiable, Hashable {
    let path: String
    let title: String
    let seasonCount: Int
    let episodeCount: Int
    let coverThumbPath: String?
    let firstEpisode: VideoEpisode?

    var id: String { path }

    var meta: String {
        if seasonCount > 1 { return "\(seasonCount) 季 · \(episodeCount) 集" }
        return "第 1 季 · \(episodeCount) 集"
    }
}

struct SeasonInfo: Identifiable, Hashable {
    let path: String
    let title: String
    let number: Int?
    let episodes: [VideoEpisode]

    var id: String { path }
}

struct ShowDetail: Identifiable, Hashable {
    let path: String
    let title: String
    let seasons: [SeasonInfo]
    let allEpisodes: [VideoEpisode]

    var id: String { path }

    var coverThumbPath: String? { allEpisodes.first?.thumbPath }

    var summary: ShowSummary {
        ShowSummary(
            path: path,
            title: title,
            seasonCount: max(1, seasons.count),
            episodeCount: allEpisodes.count,
            coverThumbPath: coverThumbPath,
            firstEpisode: allEpisodes.first
        )
    }
}

struct RecentItem: Identifiable, Hashable {
    let record: PlaybackHistoryRecord
    let episode: VideoEpisode
    let showTitle: String
    let recordedCount: Int

    var id: String { record.mediaID }

    var progress: Double {
        guard record.duration > 0 else { return 0 }
        return min(1, max(0, record.position / record.duration))
    }

    var thumbPath: String? {
        record.isLocal ? nil : episode.thumbPath
    }

    var showAndCode: String {
        if episode.code.isEmpty { return showTitle }
        return "\(showTitle) · \(episode.code)"
    }
}

struct RecordingStats {
    let total: Int
    let today: Int
    let week: Int
    let dailyCounts: [Int] // 7 天，从最早到今天
    let countsByMedia: [String: Int]
    let dates: [Date]

    static let empty = RecordingStats(total: 0, today: 0, week: 0, dailyCounts: Array(repeating: 0, count: 7), countsByMedia: [:], dates: [])

    func count(for mediaID: String) -> Int {
        countsByMedia[RecorderController.safeMediaID(mediaID)] ?? 0
    }

    static func load() -> RecordingStats {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("Recordings", isDirectory: true)
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: .skipsHiddenFiles
        ) else {
            return .empty
        }

        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let days: [Date] = (0..<7).reversed().compactMap { offset in
            calendar.date(byAdding: .day, value: -offset, to: today)
        }

        var countsByMedia: [String: Int] = [:]
        var dates: [Date] = []
        var dailyCounts = Array(repeating: 0, count: 7)
        var total = 0

        // 新结构：Recordings/<视频ID>/line-<句号>.m4a；兼容旧扁平文件。
        var allFiles: [URL] = []
        if let enumerator = FileManager.default.enumerator(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) {
            for case let file as URL in enumerator { allFiles.append(file) }
        }
        if allFiles.isEmpty { allFiles = files }

        for file in allFiles where file.pathExtension.lowercased() == "m4a" {
            let parent = file.deletingLastPathComponent()
            let media: String
            let line: Int
            if parent.path != dir.path, let lineNumber = RecorderController.parseLineIndex(from: file) {
                media = parent.lastPathComponent
                line = lineNumber
            } else {
                let parsed = RecorderController.parseMediaAndLine(file)
                media = parsed.mediaID
                line = parsed.line
            }
            guard line >= 0 else { continue }
            let date = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            dates.append(date)
            total += 1
            countsByMedia[media, default: 0] += 1
            let day = calendar.startOfDay(for: date)
            if let index = days.firstIndex(of: day) {
                dailyCounts[index] += 1
            }
        }

        return RecordingStats(
            total: total,
            today: dailyCounts.last ?? 0,
            week: dailyCounts.reduce(0, +),
            dailyCounts: dailyCounts,
            countsByMedia: countsByMedia,
            dates: dates
        )
    }
}

struct HomeData {
    let rootPath: String
    let shows: [ShowSummary]
    let rootEpisodes: [VideoEpisode]
    let details: [String: ShowDetail]
    let recents: [RecentItem]
    let stats: RecordingStats
    let localVideoCount: Int
    let favoriteCount: Int
    let streakDays: Int

    var allEpisodes: [VideoEpisode] {
        rootEpisodes + details.values.flatMap { $0.allEpisodes }
    }

    var pseudoRootShow: ShowSummary? {
        guard !rootEpisodes.isEmpty else { return nil }
        return ShowSummary(
            path: rootPath,
            title: "我的视频",
            seasonCount: 1,
            episodeCount: rootEpisodes.count,
            coverThumbPath: rootEpisodes.first?.thumbPath,
            firstEpisode: rootEpisodes.first
        )
    }

    var allShows: [ShowSummary] {
        var list = shows
        if let pseudoRootShow { list.insert(pseudoRootShow, at: 0) }
        return list
    }

    var firstEpisode: VideoEpisode? {
        shows.compactMap { details[$0.path]?.allEpisodes.first }.first ?? rootEpisodes.first
    }
}

enum NASLibrary {
    static let videoExtensions: Set<String> = ["mp4", "m4v", "mov", "mkv", "webm", "avi", "ts", "m2ts", "flv", "wmv"]
    static let localMediaDirectory: URL = {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent("LocalMedia", isDirectory: true)
    }()

    // MARK: - 文件/集数解析

    static func isVideo(_ item: SMBItem) -> Bool {
        item.isVideo && !item.name.hasPrefix(".")
    }

    static func parseEpisode(name: String, path: String, showTitle: String, seasonFolder: String? = nil) -> VideoEpisode {
        let base = (name as NSString).deletingPathExtension
        var season: Int? = seasonNumber(from: seasonFolder ?? "")
        var episode: Int?
        var rawTitle: String?
        var matchedPrefix: String?

        if let match = firstMatch(pattern: "(?i)S(\\d{1,2})[ ._-]*E(\\d{1,2})(.*)", in: base) {
            season = Int(match.groups[1]) ?? season
            episode = Int(match.groups[2]) ?? episode
            rawTitle = match.groups[3]
            matchedPrefix = (base as NSString).substring(to: match.range.location)
        } else if let match = firstMatch(pattern: "(?i)(\\d{1,2})x(\\d{1,2})(.*)", in: base) {
            season = Int(match.groups[1]) ?? season
            episode = Int(match.groups[2]) ?? episode
            rawTitle = match.groups[3]
            matchedPrefix = (base as NSString).substring(to: match.range.location)
        }

        let title = cleanEpisodeTitle(rawTitle)

        let code: String
        if let season, let episode {
            code = String(format: "S%dE%02d", season, episode)
        } else {
            code = ""
        }

        let resolvedShow: String = {
            let given = showTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            if !given.isEmpty { return given }
            if let matchedPrefix, let prefix = cleanEpisodeTitle(matchedPrefix), !prefix.isEmpty {
                return prefix
            }
            return "我的视频"
        }()

        return VideoEpisode(
            path: path,
            name: name,
            size: 0,
            modified: nil,
            showTitle: resolvedShow,
            season: season,
            episode: episode,
            episodeTitle: title,
            code: code
        )
    }

    static func cleanEpisodeTitle(_ raw: String?) -> String? {
        guard var text = raw?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        text = text.trimmingCharacters(in: CharacterSet(charactersIn: " ._-–—·"))
        text = text.replacingOccurrences(of: "_", with: " ")
        text = text.replacingOccurrences(of: "  ", with: " ")
        for suffix in ["副本", " copy", " Copy", " COPY"] where text.hasSuffix(suffix) {
            text = String(text.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if text.isEmpty { return nil }
        return text
    }

    static func seasonNumber(from name: String) -> Int? {
        guard let match = firstMatch(pattern: "(?i)(?:season|s)[ ._-]*(\\d{1,2})", in: name) else { return nil }
        return Int(match.groups[1])
    }

    static func seasonTitle(from name: String, fallbackNumber: Int?) -> String {
        if let number = seasonNumber(from: name) ?? fallbackNumber {
            return "第 \(number) 季"
        }
        return name
    }

    private static func firstMatch(pattern: String, in text: String) -> (groups: [String], range: NSRange)? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return nil }
        let ns = text as NSString
        guard let result = regex.firstMatch(in: text, options: [], range: NSRange(location: 0, length: ns.length)) else {
            return nil
        }
        var groups: [String] = []
        for index in 0..<result.numberOfRanges {
            let range = result.range(at: index)
            if range.location == NSNotFound {
                groups.append("")
            } else {
                groups.append(ns.substring(with: range))
            }
        }
        return (groups, result.range(at: 0))
    }

    // MARK: - 节目/剧集加载

    static func loadShowDetail(client: SMBClient, path: String, title: String) async throws -> ShowDetail {
        let items = try await client.list(path: path)
        let directories = items
            .filter { $0.isDirectory && !$0.name.hasPrefix(".") }
            .sorted { ($0.name).localizedStandardCompare($1.name) == .orderedAscending }
        let rootVideos = items.filter { isVideo($0) }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

        var seasons: [SeasonInfo] = []
        if !directories.isEmpty {
            for (index, directory) in directories.enumerated() {
                let children = try await client.list(path: directory.path)
                let parsed = parseVideos(children.filter { isVideo($0) }, showTitle: title, seasonFolder: directory.name)
                let numbering = seasonNumber(from: directory.name) ?? (index + 1)
                seasons.append(SeasonInfo(
                    path: directory.path,
                    title: seasonTitle(from: directory.name, fallbackNumber: numbering),
                    number: numbering,
                    episodes: parsed
                ))
            }
            // 如果子目录里没有视频，但当前目录有视频，按直接剧集处理。
            if seasons.allSatisfy({ $0.episodes.isEmpty }), !rootVideos.isEmpty {
                seasons = [SeasonInfo(path: path, title: "全部剧集", number: nil, episodes: parseVideos(rootVideos, showTitle: title))]
            }
            seasons = seasons.filter { !$0.episodes.isEmpty }.sorted {
                ($0.number ?? 99) < ($1.number ?? 99)
            }
        } else if !rootVideos.isEmpty {
            seasons = [SeasonInfo(path: path, title: "全部剧集", number: nil, episodes: parseVideos(rootVideos, showTitle: title))]
        }

        let all = seasons.flatMap { $0.episodes }
        return ShowDetail(path: path, title: title, seasons: seasons, allEpisodes: all)
    }

    static func parseVideos(_ items: [SMBItem], showTitle: String, seasonFolder: String? = nil) -> [VideoEpisode] {
        let parsed: [VideoEpisode] = items.map { item in
            var episode = parseEpisode(name: item.name, path: item.path, showTitle: showTitle, seasonFolder: seasonFolder)
            episode = VideoEpisode(
                path: episode.path,
                name: episode.name,
                size: item.size,
                modified: item.modified,
                showTitle: episode.showTitle,
                season: episode.season,
                episode: episode.episode,
                episodeTitle: episode.episodeTitle,
                code: episode.code
            )
            return episode
        }
        let deduped = dedupe(parsed)
        return deduped.sorted { lhs, rhs in
            if let ls = lhs.season, let rs = rhs.season, ls != rs { return ls < rs }
            if let le = lhs.episode, let re = rhs.episode, le != re { return le < re }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    /// 同一集可能有 `.mkv` 和 `.html5.mp4` 两个版本：按集号合并，优先保留 MKV。
    private static func dedupe(_ episodes: [VideoEpisode]) -> [VideoEpisode] {
        var result: [VideoEpisode] = []
        var indexByCode: [String: Int] = [:]
        for episode in episodes {
            guard !episode.code.isEmpty else {
                result.append(episode)
                continue
            }
            if let existingIndex = indexByCode[episode.code] {
                let existing = result[existingIndex]
                if preference(episode) > preference(existing) {
                    result[existingIndex] = episode
                }
            } else {
                indexByCode[episode.code] = result.count
                result.append(episode)
            }
        }
        return result
    }

    private static func preference(_ episode: VideoEpisode) -> Int {
        switch (episode.name as NSString).pathExtension.lowercased() {
        case "mkv": return 5
        case "mp4": return 4
        case "m4v": return 3
        case "mov": return 2
        default: return 1
        }
    }

    // MARK: - 首页数据

    @MainActor
    static func loadHome(client: SMBClient, settings: SettingsStore) async throws -> HomeData {
        let rootPath = settings.initialPath
        let rootItems = try await client.list(path: rootPath)
        let directories = rootItems
            .filter { $0.isDirectory && !$0.name.hasPrefix(".") }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let rootVideos = rootItems.filter { isVideo($0) }

        var details: [String: ShowDetail] = [:]
        var shows: [ShowSummary] = []
        for directory in directories {
            let detail = try await loadShowDetail(client: client, path: directory.path, title: directory.name)
            guard !detail.allEpisodes.isEmpty else { continue }
            details[directory.path] = detail
            shows.append(detail.summary)
        }

        let rootEpisodes: [VideoEpisode]
        if rootVideos.isEmpty {
            rootEpisodes = []
        } else {
            let parsed = parseVideos(rootVideos, showTitle: "")
            let resolved = parsed.map { episode -> VideoEpisode in
                VideoEpisode(
                    path: episode.path,
                    name: episode.name,
                    size: episode.size,
                    modified: episode.modified,
                    showTitle: episode.showTitle.isEmpty ? "我的视频" : episode.showTitle,
                    season: episode.season,
                    episode: episode.episode,
                    episodeTitle: episode.episodeTitle,
                    code: episode.code
                )
            }
            rootEpisodes = resolved
            // 让剧集页可以通过 rootPath 打开根目录视频。
            details[rootPath] = ShowDetail(path: rootPath, title: "我的视频", seasons: [
                SeasonInfo(path: rootPath, title: "全部剧集", number: nil, episodes: resolved)
            ], allEpisodes: resolved)
        }

        let stats = RecordingStats.load()
        let history = PlaybackHistoryStore.shared.recent(limit: 12)
        let recents = history.map { record -> RecentItem in
            let parsed = parseEpisode(name: record.title, path: record.path, showTitle: "")
            let show = resolveShowTitle(path: record.path, fallback: parsed.showTitle)
            let episode = VideoEpisode(
                path: parsed.path,
                name: parsed.name,
                size: 0,
                modified: nil,
                showTitle: show,
                season: parsed.season,
                episode: parsed.episode,
                episodeTitle: parsed.episodeTitle,
                code: parsed.code
            )
            return RecentItem(
                record: record,
                episode: episode,
                showTitle: show,
                recordedCount: record.isLocal ? 0 : stats.count(for: record.mediaID)
            )
        }

        let localCount = countLocalVideos()
        let favorites = UserDefaults.standard.stringArray(forKey: "smb.favorites") ?? []
        let streak = computeStreak(recordingDates: stats.dates, historyDates: history.map { Date(timeIntervalSince1970: $0.updatedAt) })

        return HomeData(
            rootPath: rootPath,
            shows: shows,
            rootEpisodes: rootEpisodes,
            details: details,
            recents: recents,
            stats: stats,
            localVideoCount: localCount,
            favoriteCount: favorites.count,
            streakDays: streak
        )
    }

    static func resolveShowTitle(path: String, fallback: String) -> String {
        let components = path.split(separator: "/").map(String.init)
        guard components.count >= 2 else {
            let cleaned = cleanEpisodeTitle(fallback) ?? "我的视频"
            return cleaned
        }
        let parent = components[components.count - 2]
        if seasonNumber(from: parent) != nil, components.count >= 3 {
            return components[components.count - 3]
        }
        let base = ((components.last ?? "") as NSString).deletingPathExtension
        if let match = firstMatch(pattern: "(?i)^(.*?)[ ._-]*(?:S\\d{1,2}E\\d{1,2}|\\d{1,2}x\\d{1,2})", in: base),
           match.groups.count > 1 {
            let prefix = cleanEpisodeTitle(match.groups[1]) ?? ""
            if !prefix.isEmpty { return prefix }
        }
        if parent.lowercased() == "media" || parent.lowercased() == "video" || parent.lowercased() == "videos" {
            return "我的视频"
        }
        return parent.isEmpty ? "我的视频" : parent
    }

    static func countLocalVideos() -> Int {
        guard let files = try? FileManager.default.contentsOfDirectory(at: localMediaDirectory, includingPropertiesForKeys: nil) else {
            return 0
        }
        return files.filter { videoExtensions.contains($0.pathExtension.lowercased()) }.count
    }

    private static func computeStreak(recordingDates: [Date], historyDates: [Date]) -> Int {
        let calendar = Calendar.current
        let days = Set((recordingDates + historyDates).map { calendar.startOfDay(for: $0) })
        guard !days.isEmpty else { return 0 }
        var cursor = calendar.startOfDay(for: Date())
        if !days.contains(cursor) {
            guard let yesterday = calendar.date(byAdding: .day, value: -1, to: cursor), days.contains(yesterday) else {
                return 0
            }
            cursor = yesterday
        }
        var streak = 0
        while days.contains(cursor) {
            streak += 1
            guard let previous = calendar.date(byAdding: .day, value: -1, to: cursor) else { break }
            cursor = previous
        }
        return streak
    }
}

struct LocalMediaSummary {
    let count: Int
    let firstVideo: URL?
    let subtitle: URL?
}
