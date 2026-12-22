import SwiftUI

/// 节目页：封面、简介、季切换、4 列剧集网格。
struct ShowPage: View {
    let show: ShowSummary
    @ObservedObject var settings: SettingsStore
    @ObservedObject var launcher: PlaybackLauncher
    var onHome: () -> Void
    var onShows: () -> Void
    var onLocal: () -> Void
    var onVocab: () -> Void
    var onSearch: () -> Void
    var onParent: () -> Void

    @EnvironmentObject private var thumbnails: ThumbnailStore
    @AppStorage("home.displayName") private var displayName = "Eason"

    @State private var detail: ShowDetail?
    @State private var loading = true
    @State private var errorMessage: String?
    @State private var selectedSeasonID: String?
    @State private var favorites: [String] = UserDefaults.standard.stringArray(forKey: "smb.favorites") ?? []
    @State private var stats: RecordingStats = .empty
    @State private var historyByPath: [String: PlaybackHistoryRecord] = [:]

    var body: some View {
        ZStack {
            SoftBackground()
            VStack(spacing: 0) {
                BrandTopBar(
                    active: .shows,
                    displayName: displayName,
                    onHome: onHome,
                    onShows: onShows,
                    onLocal: onLocal,
                    onVocab: onVocab,
                    onSearch: onSearch,
                    onParent: onParent
                )
                content
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .task { await load() }
        .onAppear {
            if detail != nil { refreshLocalMeta() }
        }
    }

    // MARK: - 数据

    private func load() async {
        loading = true
        errorMessage = nil
        Diagnostics.log("show load start title=\(show.title) path=\(show.path)")
        do {
            let client = try await launcher.ensureClient(settings: settings)
            thumbnails.bind(client: client)
            let loaded = try await NASLibrary.loadShowDetail(client: client, path: show.path, title: show.title)
            Diagnostics.log("show load ok title=\(show.title) seasons=\(loaded.seasons.count)")
            detail = loaded
            if selectedSeasonID == nil {
                selectedSeasonID = loaded.seasons.first?.id
            }
            refreshLocalMeta()
            loading = false
        } catch {
            Diagnostics.log("show load failed: \(error.localizedDescription)")
            loading = false
            errorMessage = "这个节目暂时打不开，请稍后再试。"
        }
    }

    private func refreshLocalMeta() {
        stats = RecordingStats.load()
        let recent = PlaybackHistoryStore.shared.recent(limit: 200)
        historyByPath = Dictionary(uniqueKeysWithValues: recent.map { ($0.mediaID, $0) })
        favorites = UserDefaults.standard.stringArray(forKey: "smb.favorites") ?? []
    }

    private var seasons: [SeasonInfo] {
        detail?.seasons ?? []
    }

    private var selectedSeason: SeasonInfo? {
        seasons.first { $0.id == selectedSeasonID } ?? seasons.first
    }

    private var episodes: [VideoEpisode] {
        selectedSeason?.episodes ?? []
    }

    private var allEpisodes: [VideoEpisode] {
        detail?.allEpisodes ?? []
    }

    private var latestRecord: PlaybackHistoryRecord? {
        allEpisodes.compactMap { historyByPath[$0.path] }.max { $0.updatedAt < $1.updatedAt }
    }

    private var continueEpisode: VideoEpisode? {
        if let latestRecord, let match = allEpisodes.first(where: { $0.path == latestRecord.mediaID }) {
            return match
        }
        return allEpisodes.first
    }

    private var practicedCount: Int {
        allEpisodes.filter { historyByPath[$0.path] != nil }.count
    }

    private var recordedTotal: Int {
        allEpisodes.reduce(0) { $0 + stats.count(for: $1.path) }
    }

    private var isFavorite: Bool {
        favorites.contains(show.path)
    }

    private func toggleFavorite() {
        if let index = favorites.firstIndex(of: show.path) {
            favorites.remove(at: index)
        } else {
            favorites.append(show.path)
        }
        UserDefaults.standard.set(favorites, forKey: "smb.favorites")
    }

    // MARK: - 布局

    @ViewBuilder
    private var content: some View {
        if loading, detail == nil {
            ScrollView {
                VStack(spacing: 16) {
                    RoundedRectangle(cornerRadius: 22).fill(Color.white.opacity(0.65)).frame(height: 160)
                    RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(0.55)).frame(height: 42)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), spacing: 14)], spacing: 14) {
                        ForEach(0..<4, id: \.self) { _ in
                            RoundedRectangle(cornerRadius: 18).fill(Color.white.opacity(0.55)).frame(height: 190)
                        }
                    }
                }
                .padding(32)
                .redacted(reason: .placeholder)
            }
        } else if let errorMessage, detail == nil {
            VStack(spacing: 14) {
                Spacer(minLength: 40)
                BrandMark(size: 56)
                Text("节目暂时打不开")
                    .font(.system(size: 22, weight: .heavy, design: .rounded))
                    .foregroundStyle(Palette.ink)
                Text(errorMessage)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Palette.muted)
                HStack(spacing: 10) {
                    Button("再试一次") { Task { await load() } }
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 18)
                        .frame(height: 42)
                        .background(Palette.coral, in: Capsule())
                    Button("我的节目") { onHome() }
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Palette.inkSoft)
                        .padding(.horizontal, 18)
                        .frame(height: 42)
                        .background(Color.white.opacity(0.8), in: Capsule())
                        .overlay(Capsule().stroke(Palette.border, lineWidth: 1))
                }
                Spacer(minLength: 40)
            }
            .frame(maxWidth: .infinity)
        } else {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    crumb
                    header
                    seasonRow
                    if episodes.isEmpty {
                        emptyEpisodes
                    } else {
                        episodeGrid
                    }
                }
                .padding(.horizontal, 32)
                .padding(.bottom, 30)
            }
        }
    }

    private var crumb: some View {
        HStack(spacing: 7) {
            Button {
                onHome()
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 11, weight: .bold))
                    Text("我的节目")
                        .font(.system(size: 12, weight: .semibold))
                }
                .foregroundStyle(Palette.inkSoft)
            }
            .buttonStyle(.plain)
            Text("/").font(.system(size: 12)).foregroundStyle(Palette.muted)
            Text(show.title)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(Palette.ink)
                .lineLimit(1)
        }
        .frame(height: 30)
        .padding(.top, 4)
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 22) {
            RemoteThumbnail(path: detail?.coverThumbPath ?? show.coverThumbPath, seed: show.title)
                .frame(width: 286, height: 160)
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .shadow(color: Palette.shadow.opacity(0.18), radius: 16, y: 12)

            VStack(alignment: .leading, spacing: 0) {
                Text(show.title)
                    .font(.system(size: 36, weight: .heavy, design: .rounded))
                    .foregroundStyle(Palette.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                HStack(spacing: 7) {
                    InfoBadge(
                        text: "第 \(selectedSeason?.number ?? 1) 季 · \(episodes.count) 集",
                        color: Palette.tealDeep,
                        background: Palette.tealSoft
                    )
                    InfoBadge(text: "已练 \(practicedCount) 集", color: Palette.coralDeep, background: Palette.coralSoft)
                    if recordedTotal > 0 {
                        Text("已录 \(recordedTotal) 句")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(Palette.muted)
                            .padding(.leading, 2)
                    }
                }
                .padding(.top, 8)
                Text("选一集：先听原声，再跟读、录音。录音会按句保存在本机。")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Palette.inkSoft)
                    .lineSpacing(4)
                    .padding(.top, 9)
                    .frame(maxWidth: 620, alignment: .leading)

                HStack(spacing: 9) {
                    Button {
                        guard let episode = continueEpisode else { return }
                        Task { await launcher.open(episode, settings: settings) }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "play.fill").font(.system(size: 11, weight: .bold))
                            Text(latestRecord != nil ? "继续上次" : "开始练习")
                                .font(.system(size: 13, weight: .bold))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 17)
                        .frame(height: 38)
                        .background(Palette.coral, in: Capsule())
                        .shadow(color: Palette.coral.opacity(0.30), radius: 9, y: 6)
                    }
                    .buttonStyle(PressableCardStyle())

                    Button(action: toggleFavorite) {
                        HStack(spacing: 6) {
                            Image(systemName: isFavorite ? "bookmark.fill" : "bookmark")
                                .font(.system(size: 12, weight: .semibold))
                            Text(isFavorite ? "已收藏" : "收藏")
                                .font(.system(size: 13, weight: .bold))
                        }
                        .foregroundStyle(isFavorite ? Palette.coralDeep : Palette.inkSoft)
                        .padding(.horizontal, 15)
                        .frame(height: 38)
                        .background(Color.white.opacity(0.78), in: Capsule())
                        .overlay(Capsule().stroke(Palette.border, lineWidth: 1))
                    }
                    .buttonStyle(PressableCardStyle())

                    Button {
                        guard let first = allEpisodes.first else { return }
                        Task { await launcher.open(first, settings: settings) }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.right")
                                .font(.system(size: 11, weight: .bold))
                            Text("从第 1 集开始")
                                .font(.system(size: 13, weight: .bold))
                        }
                        .foregroundStyle(Palette.inkSoft)
                        .padding(.horizontal, 15)
                        .frame(height: 38)
                        .background(Color.white.opacity(0.78), in: Capsule())
                        .overlay(Capsule().stroke(Palette.border, lineWidth: 1))
                    }
                    .buttonStyle(PressableCardStyle())
                }
                .padding(.top, 12)
            }
        }
        .padding(.top, 6)
    }

    private var seasonRow: some View {
        HStack(spacing: 8) {
            ForEach(seasons) { season in
                Button {
                    selectedSeasonID = season.id
                } label: {
                    Text(season.title)
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(selectedSeasonID == season.id ? .white : Color(hex: 0x7A7480))
                        .padding(.horizontal, 15)
                        .frame(height: 34)
                        .background(selectedSeasonID == season.id ? Palette.ink : Color.clear, in: Capsule())
                        .shadow(color: selectedSeasonID == season.id ? Palette.ink.opacity(0.16) : .clear, radius: 6, y: 4)
                }
                .buttonStyle(.plain)
            }
            Spacer()
            Text("共 \(allEpisodes.count) 集 · 已练 \(practicedCount) 集")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(Palette.muted)
        }
        .padding(.top, 14)
        .padding(.bottom, 8)
    }

    private var episodeGrid: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), spacing: 14)], spacing: 14) {
            ForEach(episodes) { episode in
                Button {
                    Task { await launcher.open(episode, settings: settings) }
                } label: {
                    episodeCard(episode)
                }
                .buttonStyle(PressableCardStyle())
            }
        }
    }

    private var emptyEpisodes: some View {
        VStack(spacing: 12) {
            BrandMark(size: 48)
            Text("这里还没有剧集")
                .font(.system(size: 18, weight: .heavy, design: .rounded))
                .foregroundStyle(Palette.ink)
            Text("确认 NAS 里这个文件夹下有视频文件。")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Palette.muted)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 40)
    }

    private func episodeCard(_ episode: VideoEpisode) -> some View {
        let record = historyByPath[episode.path]
        let recorded = stats.count(for: episode.path)
        let progress = record.map { $0.duration > 0 ? min(1, max(0, $0.position / $0.duration)) : 0 } ?? 0
        let isContinue = latestRecord?.mediaID == episode.path
        return VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .bottom) {
                RemoteThumbnail(path: episode.thumbPath, seed: episode.showTitle + episode.name)
                    .frame(height: 132)
                    .frame(maxWidth: .infinity)
                    .clipped()
                LinearGradient(colors: [.clear, Color(hex: 0x14141C).opacity(0.42)], startPoint: .top, endPoint: .bottom)
                HStack {
                    if !episode.code.isEmpty {
                        Text(episode.code)
                            .font(.system(size: 10, weight: .heavy))
                            .foregroundStyle(Palette.ink)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 4)
                            .background(Color.white.opacity(0.92), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    Spacer()
                    if isContinue {
                        Text("继续")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 4)
                            .background(Palette.coral, in: Capsule())
                    } else if recorded > 0 {
                        Text("已录 \(recorded) 句")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 4)
                            .background(Palette.teal.opacity(0.94), in: Capsule())
                    }
                }
                .padding(.horizontal, 8)
                .frame(maxHeight: .infinity, alignment: .top)
                .padding(.top, 8)

                if progress > 0 {
                    GeometryReader { bar in
                        ZStack(alignment: .leading) {
                            Capsule().fill(.white.opacity(0.35))
                            Capsule().fill(Color(hex: 0xFF9A76))
                                .frame(width: max(0, bar.size.width * progress))
                        }
                    }
                    .frame(height: 4)
                    .padding(.horizontal, 8)
                    .padding(.bottom, 7)
                }
            }
            .frame(height: 132)
            .overlay(alignment: .bottomTrailing) {
                ZStack {
                    Circle().fill(Color.white.opacity(0.94))
                    Image(systemName: "play.fill")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Palette.ink)
                        .offset(x: 1)
                }
                .frame(width: 30, height: 30)
                .shadow(color: .black.opacity(0.18), radius: 4, y: 2)
                .padding(8)
            }

            HStack(alignment: .top, spacing: 6) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(episode.displayTitle)
                        .font(.system(size: 14, weight: .heavy, design: .rounded))
                        .foregroundStyle(Palette.ink)
                        .lineLimit(1)
                    Text(episode.subtitle)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Palette.muted)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                statusLabel(episode: episode, record: record, recorded: recorded)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 10)
        }
        .cardSurface(cornerRadius: 18)
    }

    @ViewBuilder
    private func statusLabel(episode: VideoEpisode, record: PlaybackHistoryRecord?, recorded: Int) -> some View {
        if recorded > 0 {
            Text("已录 \(recorded) 句")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(Palette.tealDeep)
                .lineLimit(1)
        } else if let record, record.duration > 0, record.position / record.duration >= 0.92 {
            Text("已练完")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(Palette.coralDeep)
                .lineLimit(1)
        } else if let record, record.position > 5, record.duration > 0 {
            Text("练到 \(formatTime(record.position))")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(Palette.coralDeep)
                .lineLimit(1)
        } else {
            Text("未开始")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Palette.muted)
                .lineLimit(1)
        }
    }

    private func formatTime(_ seconds: Double) -> String {
        let total = max(0, Int(seconds))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
