import SwiftUI

/// 首页导航栈里的非节目页路由。
enum HomeRoute: Hashable {
    case vocabulary
    case shows
}

/// 小影跟读首页：暖色故事屋风格，面向青少年，文件路径不上首页。
struct HomeView: View {
    @ObservedObject var settings: SettingsStore

    @StateObject private var launcher = PlaybackLauncher()
    @StateObject private var thumbnails = ThumbnailStore()
    @StateObject private var network = NetworkMonitor()
    @ObservedObject private var favorites = FavoriteSentenceStore.shared
    @AppStorage("home.displayName") private var displayName = "Eason"

    @State private var data: HomeData?
    @State private var loading = true
    @State private var loadError: String?
    @State private var offline = false
    @State private var navigationPath = NavigationPath()
    @State private var showParent = false
    @State private var showLocal = false
    @State private var showSearch = false
    @State private var showRawBrowser = false
    @State private var showFavorites = false
    @State private var showAllRecent = false
    @State private var autoOpened = false
    @State private var autoShown = false
    @State private var autoFavoriteOpened = false

    var body: some View {
        NavigationStack(path: $navigationPath) {
            GeometryReader { geo in
                let wide = geo.size.width >= 900
                ScrollViewReader { proxy in
                    ZStack {
                        SoftBackground()
                        VStack(spacing: 0) {
                            BrandTopBar(
                                active: .home,
                                displayName: displayName,
                                onHome: { withAnimation { proxy.scrollTo("top", anchor: .top) } },
                                onShows: { openShowsPage() },
                                onLocal: { showLocal = true },
                                onVocab: { navigationPath.append(HomeRoute.vocabulary) },
                                onSearch: { showSearch = true },
                                onParent: { showParent = true }
                            )
                            ScrollView(showsIndicators: false) {
                                VStack(spacing: 0) {
                                    Color.clear.frame(height: 0).id("top")
                                    content(wide: wide)
                                }
                                .frame(width: max(0, geo.size.width - 64), alignment: .leading)
                                .padding(.horizontal, 32)
                                .padding(.bottom, 30)
                            }
                        }
                    }
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: ShowSummary.self) { show in
                ShowPage(
                    show: show,
                    settings: settings,
                    launcher: launcher,
                    onHome: { navigationPath = NavigationPath() },
                    onShows: { openShowsPage() },
                    onLocal: { showLocal = true },
                    onVocab: { navigationPath.append(HomeRoute.vocabulary) },
                    onSearch: { showSearch = true },
                    onParent: { showParent = true }
                )
            }
            .navigationDestination(for: HomeRoute.self) { route in
                switch route {
                case .vocabulary:
                    VocabularyPage(
                        settings: settings,
                        launcher: launcher,
                        onHome: { navigationPath = NavigationPath() },
                        onShows: { openShowsPage() },
                        onLocal: { showLocal = true },
                        onVocab: {},
                        onSearch: { showSearch = true },
                        onParent: { showParent = true }
                    )
                case .shows:
                    ShowsPage(
                        shows: data?.allShows ?? [],
                        recents: data?.recents ?? [],
                        onHome: { navigationPath = NavigationPath() },
                        onShows: {},
                        onLocal: { showLocal = true },
                        onVocab: { navigationPath.append(HomeRoute.vocabulary) },
                        onSearch: { showSearch = true },
                        onParent: { showParent = true },
                        onShow: { navigationPath.append($0) }
                    )
                }
            }
            .task {
                if ProcessInfo.processInfo.environment["SMR_AUTOPLAY_ON_RESUME"] == "1",
                   ProcessInfo.processInfo.environment["SMR_AUTOPLAY_INITIAL"] != "1" {
                    autoOpened = true
                }
                await load()
                if ProcessInfo.processInfo.environment["SMR_DEBUG_VOCAB"] == "1" {
                    navigationPath.append(HomeRoute.vocabulary)
                }
                if ProcessInfo.processInfo.environment["SMR_DEBUG_SHOWS"] == "1" {
                    navigationPath.append(HomeRoute.shows)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .smrResumedFromBackground)) { _ in
                launcher.resetRangeServerForForeground()
                guard ProcessInfo.processInfo.environment["SMR_AUTOPLAY_ON_RESUME"] == "1" else { return }
                autoOpened = false
                Task {
                    if let data {
                        await autoOpenIfRequested(data)
                    } else {
                        await load(force: true)
                    }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .smrDidEnterBackground)) { _ in
                if ProcessInfo.processInfo.environment["SMR_DEBUG_STOP_RANGE_ON_BACKGROUND"] == "1" {
                    Diagnostics.log("DEBUG stop range server on background")
                    launcher.resetRangeServer()
                }
            }
            .onChange(of: network.isConnected) { _, connected in
                Diagnostics.log("home network changed connected=\(connected) offline=\(offline) data=\(data != nil)")
                if connected, offline || (data == nil && !loading) {
                    offline = false
                    Task { await load() }
                }
            }
            .fullScreenCover(item: $launcher.selected, onDismiss: {
                launcher.releaseRangeSource()
                Task { await load(silent: true) }
            }) { item in
                let _ = Diagnostics.log("home open player \(item.title) needsVLC=\(item.needsVLC)")
                if item.needsVLC {
                    PlayerScreen(item: item, settings: settings, client: launcher.client)
                } else {
                    LegacyAVPlayerScreen(item: item, client: launcher.client, settings: settings)
                }
            }
            .sheet(isPresented: $showParent, onDismiss: {
                Task { await load(silent: true) }
            }) {
                ParentView(settings: settings)
                    .environmentObject(thumbnails)
            }
            .sheet(isPresented: $showLocal, onDismiss: {
                Task { await load(silent: true) }
            }) {
                LocalMediaView(settings: settings)
            }
            .sheet(isPresented: $showRawBrowser) {
                NavigationStack {
                    BrowserView(settings: settings)
                        .toolbar {
                            ToolbarItem(placement: .topBarLeading) {
                                Button("关闭") { showRawBrowser = false }
                            }
                        }
                }
            }
            .sheet(isPresented: $showFavorites, onDismiss: {
                Task { await load(silent: true) }
            }) {
                FavoritesView(settings: settings)
            }
            .sheet(isPresented: $showSearch) {
                HomeSearchView(
                    shows: data?.allShows ?? [],
                    episodes: data?.allEpisodes ?? [],
                    onShow: { show in
                        showSearch = false
                        navigationPath.append(show)
                    },
                    onEpisode: { episode in
                        showSearch = false
                        Task { await launcher.open(episode, settings: settings) }
                    }
                )
                .environmentObject(thumbnails)
            }
            .alert("打不开这个视频", isPresented: Binding(
                get: { launcher.error != nil },
                set: { if !$0 { launcher.clearError() } }
            )) {
                Button("知道了", role: .cancel) { launcher.clearError() }
            } message: {
                Text(launcher.error ?? "")
            }
        }
        .environmentObject(thumbnails)
    }

    // MARK: - 加载

    /// 顶栏「节目」/「全部节目」：进入节目列表页（先选节目，再在节目页选季/集）。
    private func openShowsPage() {
        navigationPath = NavigationPath()
        navigationPath.append(HomeRoute.shows)
    }

    private func load(silent: Bool = false, force: Bool = false) async {
        let forcedOffline = ProcessInfo.processInfo.environment["SMR_DEBUG_OFFLINE"] == "1"
        if !network.hasPath {
            try? await Task.sleep(nanoseconds: 350_000_000)
        }
        if !force, forcedOffline || !network.isConnected {
            offline = true
            loading = false
            loadError = nil
            if ProcessInfo.processInfo.environment["SMR_DEBUG_LOCAL"] == "1" {
                showLocal = true
            }
            Diagnostics.log("home load skipped: offline forced=\(forcedOffline) hasPath=\(network.hasPath)")
            return
        }
        offline = false
        if !silent {
            if data == nil { loading = true }
        }
        loadError = nil
        let started = Date()
        Diagnostics.log("home load start")
        let watchdog = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 12_000_000_000)
            guard !Task.isCancelled else { return }
            if loading, data == nil {
                loading = false
                loadError = "NAS 连接超时。检查一下 Wi-Fi，或者稍后再试。"
                Diagnostics.log("home load watchdog timeout")
            }
        }
        defer { watchdog.cancel() }
        do {
            let client = try await launcher.ensureClient(settings: settings)
            thumbnails.bind(client: client)
            let loaded = try await NASLibrary.loadHome(client: client, settings: settings)
            watchdog.cancel()
            data = loaded
            loading = false
            offline = false
            loadError = nil
            Diagnostics.log("home load ok duration=\(String(format: "%.2f", Date().timeIntervalSince(started)))")
            if !autoOpened {
                autoOpened = true
                await autoOpenIfRequested(loaded)
            }
            if !autoShown {
                autoShown = true
                if let name = ProcessInfo.processInfo.environment["SMR_AUTOSHOW_NAME"], !name.isEmpty,
                   let show = loaded.allShows.first(where: { $0.title.localizedCaseInsensitiveContains(name) }) {
                    navigationPath.append(show)
                }
            }
            if ProcessInfo.processInfo.environment["SMR_DEBUG_PARENT"] == "1", !showParent {
                showParent = true
            }
            if ProcessInfo.processInfo.environment["SMR_DEBUG_FAVORITES"] == "1", !showFavorites {
                showFavorites = true
            }
            if ProcessInfo.processInfo.environment["SMR_DEBUG_LOCAL"] == "1", !showLocal {
                showLocal = true
            }
            let env = ProcessInfo.processInfo.environment
            if env["SMR_AUTOOPEN_FAVORITE"] == "1", !autoFavoriteOpened {
                let index = Int(env["SMR_AUTOOPEN_FAVORITE_INDEX"] ?? "0") ?? 0
                if favorites.items.indices.contains(index) {
                    autoFavoriteOpened = true
                    let pick = favorites.items[index]
                    Diagnostics.log("auto open favorite index=\(index) id=\(pick.id) start=\(String(format: "%.2f", pick.start))")
                    await launcher.open(pick, settings: settings)
                }
            }
        } catch {
            watchdog.cancel()
            Diagnostics.log("home load failed duration=\(String(format: "%.2f", Date().timeIntervalSince(started))) error=\(error.localizedDescription)")
            loading = false
            offline = !network.isConnected
            if offline {
                loadError = nil
            } else {
                loadError = "暂时找不到内容。检查一下 Wi-Fi，或者请家长看看 NAS 设置。"
            }
        }
    }

    private func autoOpenIfRequested(_ data: HomeData) async {
        guard ProcessInfo.processInfo.environment["SMR_AUTOPLAY"] == "1" else { return }
        let name = (ProcessInfo.processInfo.environment["SMR_AUTOPLAY_NAME"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let candidates = data.rootEpisodes + data.shows.flatMap { data.details[$0.path]?.allEpisodes ?? [] }
        let target: VideoEpisode?
        if name.isEmpty {
            target = candidates.first
        } else {
            target = candidates.first { $0.name.localizedCaseInsensitiveContains(name) }
        }
        guard let target else {
            Diagnostics.log("autoplay: no match for \(name)")
            return
        }
        // 自动化：等首页/窗口稳定后再弹全屏播放器，避免 VLC 在窗口出现前起播（state=0）。
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        await launcher.open(target, settings: settings)
    }

    // MARK: - 页面内容

    @ViewBuilder
    private func content(wide: Bool) -> some View {
        if let data {
            if data.allShows.isEmpty, data.recents.isEmpty {
                emptyState
            } else {
                loadedContent(data, wide: wide)
            }
        } else if offline {
            offlineState
        } else if loading {
            loadingState
        } else {
            errorState
        }
    }

    private var greeting: String {
        let hour = Calendar.current.component(.hour, from: Date())
        let prefix: String
        switch hour {
        case 0..<5: prefix = "夜深了"
        case 5..<12: prefix = "早上好"
        case 12..<18: prefix = "下午好"
        default: prefix = "晚上好"
        }
        let name = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? prefix : "\(prefix)，\(name)"
    }

    private func loadedContent(_ data: HomeData, wide: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            welcomeRow(data)

            if let hero = heroItem(data) {
                if wide {
                    HStack(alignment: .top, spacing: 16) {
                        heroCard(hero)
                        statsColumn(data).frame(width: 310)
                    }
                } else {
                    VStack(spacing: 14) {
                        heroCard(hero)
                        statsColumn(data)
                    }
                }
            }

            SectionHeader(title: "我的节目", actionTitle: "全部节目", action: { openShowsPage() })
                .padding(.top, 18)
                .padding(.bottom, 10)
                .id("shows")

            showGrid(data, wide: wide)

            if !data.recents.isEmpty {
                SectionHeader(
                    title: "最近练习",
                    actionTitle: data.recents.count > 4 ? (showAllRecent ? "收起" : "查看全部") : nil,
                    action: data.recents.count > 4 ? { showAllRecent.toggle() } : nil
                )
                .padding(.top, 20)
                .padding(.bottom, 10)

                recentGrid(Array(data.recents.prefix(showAllRecent ? 12 : 4)), wide: wide)
            }
        }
    }

    private func welcomeRow(_ data: HomeData) -> some View {
        HStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 5) {
                Text(greeting)
                    .font(.system(size: 30, weight: .heavy, design: .rounded))
                    .foregroundStyle(Palette.ink)
                Text("今天想练哪一集？")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Palette.muted)
            }
            Spacer()
            if data.streakDays > 0 {
                HStack(spacing: 6) {
                    Image(systemName: "flame.fill")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Color(hex: 0xF0A12F))
                    Text("连续 \(data.streakDays) 天")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Color(hex: 0xA56A12))
                }
                .padding(.horizontal, 13)
                .padding(.vertical, 7)
                .background(Palette.amberSoft, in: Capsule())
            }
        }
        .padding(.top, 10)
        .padding(.bottom, 14)
    }

    // MARK: Hero

    private struct HeroModel {
        let showTitle: String
        let code: String
        let title: String
        let eyebrow: String
        let thumbPath: String?
        let badge: String
        let progress: Double
        let timeText: String?
        let record: PlaybackHistoryRecord?
        let episode: VideoEpisode?
    }

    private func heroItem(_ data: HomeData) -> HeroModel? {
        if let recent = data.recents.first {
            let episode = recent.episode
            let rawTitle = episode.episodeTitle
            let display: String
            if let rawTitle, !rawTitle.isEmpty {
                display = rawTitle
            } else if episode.episode != nil {
                display = "\(recent.showTitle) · 第 \(episode.episode!) 集"
            } else {
                display = episode.displayTitle
            }
            let eyebrow = [recent.showTitle, episode.code].filter { !$0.isEmpty }.joined(separator: " · ")
            let progress = recent.progress
            let timeText: String? = recent.record.duration > 0
                ? "已看 \(formatTime(recent.record.position)) / \(formatTime(recent.record.duration))"
                : nil
            return HeroModel(
                showTitle: recent.showTitle,
                code: episode.code,
                title: display,
                eyebrow: eyebrow,
                thumbPath: recent.thumbPath,
                badge: "继续上次",
                progress: progress,
                timeText: timeText,
                record: recent.record,
                episode: episode
            )
        }
        if let episode = data.firstEpisode {
            let display: String
            if let raw = episode.episodeTitle, !raw.isEmpty {
                display = raw
            } else if episode.episode != nil {
                display = "\(episode.showTitle) · 第 \(episode.episode!) 集"
            } else {
                display = episode.displayTitle
            }
            let eyebrow = [episode.showTitle, episode.code].filter { !$0.isEmpty }.joined(separator: " · ")
            return HeroModel(
                showTitle: episode.showTitle,
                code: episode.code,
                title: display,
                eyebrow: eyebrow,
                thumbPath: episode.thumbPath,
                badge: "开始练习",
                progress: 0,
                timeText: nil,
                record: nil,
                episode: episode
            )
        }
        return nil
    }

    private func heroCard(_ hero: HeroModel) -> some View {
        Button {
            Task {
                if let record = hero.record {
                    await launcher.open(record, settings: settings)
                } else if let episode = hero.episode {
                    await launcher.open(episode, settings: settings)
                }
            }
        } label: {
            Color.clear
                .frame(height: 208)
                .overlay {
                    RemoteThumbnail(path: hero.thumbPath, seed: hero.showTitle)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipped()
                }
                .overlay {
                    LinearGradient(
                        stops: [
                            .init(color: Color(hex: 0x101118).opacity(0.86), location: 0),
                            .init(color: Color(hex: 0x101118).opacity(0.58), location: 0.42),
                            .init(color: Color(hex: 0x101118).opacity(0.08), location: 0.80),
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                }
                .overlay {
                    LinearGradient(colors: [Color(hex: 0x101118).opacity(0.58), .clear], startPoint: .bottom, endPoint: .top)
                }
                .overlay(alignment: .bottomLeading) {
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: 5) {
                            Image(systemName: "play.fill").font(.system(size: 9, weight: .bold))
                            Text(hero.badge).font(.system(size: 11, weight: .bold))
                        }
                        .foregroundStyle(Palette.ink)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(Palette.bg.opacity(0.94), in: Capsule())
                        Spacer(minLength: 8)
                        Text(hero.eyebrow.uppercased())
                            .font(.system(size: 10.5, weight: .bold))
                            .tracking(1.2)
                            .foregroundStyle(Color(hex: 0xFFC9B8))
                            .lineLimit(1)
                        Text(hero.title)
                            .font(.system(size: 27, weight: .heavy, design: .rounded))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                            .padding(.top, 4)
                        if hero.progress > 0 || hero.timeText != nil {
                            HStack(spacing: 10) {
                                GeometryReader { bar in
                                    ZStack(alignment: .leading) {
                                        Capsule().fill(.white.opacity(0.24))
                                        Capsule().fill(LinearGradient(colors: [Color(hex: 0xFFB37F), Palette.coral], startPoint: .leading, endPoint: .trailing))
                                            .frame(width: max(0, min(bar.size.width, bar.size.width * hero.progress)))
                                    }
                                }
                                .frame(width: 260, height: 5)
                                if let timeText = hero.timeText {
                                    Text(timeText)
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundStyle(.white.opacity(0.82))
                                }
                            }
                            .padding(.top, 12)
                        }
                    }
                    .padding(20)
                    .padding(.trailing, 76)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                }
                .frame(height: 208)
                .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .stroke(Color.white.opacity(0.08), lineWidth: 1)
                )
                .shadow(color: Palette.shadow.opacity(0.18), radius: 16, x: 0, y: 12)
                .overlay(alignment: .bottomTrailing) {
                    ZStack {
                        Circle().fill(Palette.coral)
                        Image(systemName: "play.fill")
                            .font(.system(size: 19, weight: .bold))
                            .foregroundStyle(.white)
                            .offset(x: 1)
                    }
                    .frame(width: 54, height: 54)
                    .shadow(color: Palette.coral.opacity(0.42), radius: 12, y: 8)
                    .padding(18)
                }
        }
        .buttonStyle(PressableCardStyle())
    }

    // MARK: 统计

    private func statsColumn(_ data: HomeData) -> some View {
        VStack(spacing: 12) {
            weekCard(data.stats)
            goalCard(data.stats)
        }
    }

    private func weekCard(_ stats: RecordingStats) -> some View {
        let maxBar = max(1, stats.dailyCounts.max() ?? 1)
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("本周练习")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Color(hex: 0x77707C))
                Spacer()
                Text(stats.today > 0 ? "今天 \(stats.today) 句" : "开始跟读")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Palette.tealDeep)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Palette.tealSoft, in: Capsule())
            }
            HStack(alignment: .bottom) {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text("\(stats.week)")
                        .font(.system(size: 32, weight: .heavy, design: .rounded))
                        .foregroundStyle(Palette.ink)
                    Text("句")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Palette.muted)
                }
                Spacer()
                HStack(alignment: .bottom, spacing: 5) {
                    ForEach(Array(stats.dailyCounts.enumerated()), id: \.offset) { index, count in
                        Capsule()
                            .fill(count > 0 ? AnyShapeStyle(LinearGradient(colors: [Color(hex: 0xFF9E7A), Palette.coral], startPoint: .top, endPoint: .bottom)) : AnyShapeStyle(Color(hex: 0xF0DFCC)))
                            .frame(width: 7, height: max(6, CGFloat(count) / CGFloat(maxBar) * 34))
                    }
                }
                .frame(height: 34, alignment: .bottom)
            }
            .padding(.top, 4)
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface(cornerRadius: 20)
    }

    private func goalCard(_ stats: RecordingStats) -> some View {
        let goal = 5
        let progress = min(1, Double(stats.today) / Double(goal))
        return VStack(alignment: .leading, spacing: 0) {
            Text("今日目标")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(Color(hex: 0x77707C))
            HStack(spacing: 13) {
                ZStack {
                    Circle().stroke(Palette.border, lineWidth: 5)
                    Circle()
                        .trim(from: 0, to: progress)
                        .stroke(Palette.teal, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Text("\(min(stats.today, goal))/\(goal)")
                        .font(.system(size: 12, weight: .heavy, design: .rounded))
                        .foregroundStyle(Palette.ink)
                }
                .frame(width: 48, height: 48)
                VStack(alignment: .leading, spacing: 3) {
                    Text(stats.today >= goal ? "今天已完成" : "再录 \(goal - stats.today) 句完成")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Palette.ink)
                    Text("已录 \(stats.today) 句 · 本周 \(stats.week) 句")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Palette.muted)
                }
            }
            .padding(.top, 8)
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface(cornerRadius: 20)
    }

    // MARK: 节目 / 最近

    private func showGrid(_ data: HomeData, wide: Bool) -> some View {
        let columns = [GridItem(.adaptive(minimum: wide ? 230 : 190), spacing: 14)]
        return LazyVGrid(columns: columns, spacing: 14) {
            ForEach(data.allShows) { show in
                let practicedCount = Set(data.recents.filter {
                    $0.record.mediaID.hasPrefix(show.path + "/") || $0.record.mediaID == show.path
                }.map { $0.record.mediaID }).count
                Button {
                    Diagnostics.log("home open show title=\(show.title) path=\(show.path)")
                    navigationPath.append(show)
                } label: {
                    showCard(show: show, practicedCount: practicedCount)
                }
                .buttonStyle(PressableCardStyle())
            }
            Button {
                showLocal = true
            } label: {
                localCard(data)
            }
            .buttonStyle(PressableCardStyle())

            Button {
                showFavorites = true
            } label: {
                favoriteCard(data)
            }
            .buttonStyle(PressableCardStyle())
        }
    }

    private func showCard(show: ShowSummary, practicedCount: Int) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            RemoteThumbnail(path: show.coverThumbPath, seed: show.title)
                .frame(height: 88)
                .frame(maxWidth: .infinity)
                .clipped()
                .overlay(alignment: .bottom) {
                    LinearGradient(colors: [.clear, Color(hex: 0x14141C).opacity(0.28)], startPoint: .top, endPoint: .bottom)
                }
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(show.title)
                        .font(.system(size: 14, weight: .heavy, design: .rounded))
                        .foregroundStyle(Palette.ink)
                        .lineLimit(1)
                    Text(show.meta)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Palette.muted)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                InfoBadge(
                    text: practicedCount > 0 ? "已练 \(practicedCount)" : "\(show.episodeCount) 集",
                    color: practicedCount > 0 ? Palette.tealDeep : Color(hex: 0x6B6472),
                    background: practicedCount > 0 ? Palette.tealSoft : Color(hex: 0xF7F0E6)
                )
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
        }
        .cardSurface(cornerRadius: 18)
    }

    private func localCard(_ data: HomeData) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            FallbackCover(seed: "local", symbol: "play.rectangle.on.rectangle", showsSymbol: true)
                .frame(height: 88)
                .frame(maxWidth: .infinity)
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("本地视频")
                        .font(.system(size: 14, weight: .heavy, design: .rounded))
                        .foregroundStyle(Palette.ink)
                    Text("\(data.localVideoCount) 个视频")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Palette.muted)
                }
                Spacer(minLength: 4)
                InfoBadge(text: "导入", color: Color(hex: 0x6B6472), background: Color(hex: 0xF7F0E6))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
        }
        .cardSurface(cornerRadius: 18)
    }

    private func favoriteCard(_ data: HomeData) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Group {
                if let latest = favorites.items.first {
                    RemoteThumbnail(path: latest.thumbPath, seed: latest.mediaTitle, symbol: "star.fill")
                } else {
                    FallbackCover(seed: "favorite", symbol: "star.fill", showsSymbol: true)
                }
            }
            .frame(height: 88)
            .frame(maxWidth: .infinity)
            .clipped()
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("收藏句子")
                        .font(.system(size: 14, weight: .heavy, design: .rounded))
                        .foregroundStyle(Palette.ink)
                    Text("\(favorites.items.count) 句")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Palette.muted)
                }
                Spacer(minLength: 4)
                InfoBadge(text: favorites.items.isEmpty ? "去星标" : "已收藏", color: Color(hex: 0x6B6472), background: Color(hex: 0xF7F0E6))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
        }
        .cardSurface(cornerRadius: 18)
    }

    private func recentGrid(_ items: [RecentItem], wide: Bool) -> some View {
        let columns = [GridItem(.adaptive(minimum: wide ? 230 : 190), spacing: 14)]
        return LazyVGrid(columns: columns, spacing: 14) {
            ForEach(items) { item in
                Button {
                    Task { await launcher.open(item.record, settings: settings) }
                } label: {
                    recentCard(item)
                }
                .buttonStyle(PressableCardStyle())
            }
        }
    }

    private func recentCard(_ item: RecentItem) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .bottom) {
                RemoteThumbnail(path: item.thumbPath, seed: item.showTitle)
                    .frame(height: 94)
                    .frame(maxWidth: .infinity)
                    .clipped()
                LinearGradient(colors: [.clear, Color(hex: 0x14141C).opacity(0.36)], startPoint: .top, endPoint: .bottom)
                HStack {
                    if !item.episode.code.isEmpty {
                        Text(item.episode.code)
                            .font(.system(size: 9.5, weight: .heavy))
                            .foregroundStyle(Palette.ink)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 4)
                            .background(Color.white.opacity(0.92), in: Capsule())
                    }
                    Spacer()
                    if item.recordedCount > 0 {
                        Text("已录 \(item.recordedCount) 句")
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
                if item.progress > 0 {
                    GeometryReader { bar in
                        ZStack(alignment: .leading) {
                            Capsule().fill(.white.opacity(0.35))
                            Capsule().fill(Color(hex: 0xFF9A76))
                                .frame(width: max(0, bar.size.width * item.progress))
                        }
                    }
                    .frame(height: 4)
                    .padding(.horizontal, 8)
                    .padding(.bottom, 7)
                }
            }
            .frame(height: 94)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.episode.episodeTitle ?? item.episode.displayTitle)
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .foregroundStyle(Palette.ink)
                    .lineLimit(1)
                HStack {
                    Text(item.showAndCode)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Palette.muted)
                        .lineLimit(1)
                    Spacer()
                    if item.record.duration > 0 {
                        Text("\(formatTime(item.record.position)) / \(formatTime(item.record.duration))")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(Palette.muted)
                    }
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 9)
        }
        .cardSurface(cornerRadius: 18)
    }

    // MARK: 状态页

    private var loadingState: some View {
        VStack(spacing: 18) {
            Spacer(minLength: 40)
            BrandMark(size: 64)
            Text("正在打开小影…")
                .font(.system(size: 20, weight: .heavy, design: .rounded))
                .foregroundStyle(Palette.ink)
            Text("马上就好")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Palette.muted)
            VStack(spacing: 12) {
                RoundedRectangle(cornerRadius: 24).fill(Color.white.opacity(0.65)).frame(height: 190)
                HStack(spacing: 14) {
                    RoundedRectangle(cornerRadius: 18).fill(Color.white.opacity(0.55)).frame(height: 130)
                    RoundedRectangle(cornerRadius: 18).fill(Color.white.opacity(0.55)).frame(height: 130)
                    RoundedRectangle(cornerRadius: 18).fill(Color.white.opacity(0.55)).frame(height: 130)
                    RoundedRectangle(cornerRadius: 18).fill(Color.white.opacity(0.55)).frame(height: 130)
                }
            }
            .padding(.top, 14)
            .redacted(reason: .placeholder)
            Spacer(minLength: 40)
        }
        .frame(maxWidth: .infinity)
    }

    private var offlineState: some View {
        VStack(spacing: 16) {
            Spacer(minLength: 40)
            BrandMark(size: 58)
            Image(systemName: "wifi.slash")
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(Palette.coral)
            Text("现在没有网络")
                .font(.system(size: 24, weight: .heavy, design: .rounded))
                .foregroundStyle(Palette.ink)
            Text("连上 Wi-Fi 后就能继续看 NAS 上的节目；使用 VPN/虚拟局域网时如果仍显示离线，可点「再试一次」直接连接；也可以先看本地视频。")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Palette.muted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 460)
            HStack(spacing: 10) {
                Button {
                    showLocal = true
                } label: {
                    Label("看本地视频", systemImage: "play.rectangle.on.rectangle")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 18)
                        .frame(height: 42)
                        .background(Palette.coral, in: Capsule())
                }
                .buttonStyle(PressableCardStyle())

                Button {
                    Task { await load(force: true) }
                } label: {
                    Label("再试一次", systemImage: "arrow.clockwise")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Palette.inkSoft)
                        .padding(.horizontal, 18)
                        .frame(height: 42)
                        .background(Color.white.opacity(0.8), in: Capsule())
                        .overlay(Capsule().stroke(Palette.border, lineWidth: 1))
                }
                .buttonStyle(PressableCardStyle())

                Button {
                    showParent = true
                } label: {
                    Label("家长设置", systemImage: "shield")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Palette.inkSoft)
                        .padding(.horizontal, 18)
                        .frame(height: 42)
                        .background(Color.white.opacity(0.8), in: Capsule())
                        .overlay(Capsule().stroke(Palette.border, lineWidth: 1))
                }
                .buttonStyle(PressableCardStyle())
            }
            Spacer(minLength: 40)
        }
        .frame(maxWidth: .infinity)
    }

    private var errorState: some View {
        VStack(spacing: 16) {
            Spacer(minLength: 50)
            BrandMark(size: 58)
            Text("暂时找不到内容")
                .font(.system(size: 24, weight: .heavy, design: .rounded))
                .foregroundStyle(Palette.ink)
            Text(loadError ?? "检查一下 Wi-Fi，或者请家长看看 NAS 设置。")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Palette.muted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            HStack(spacing: 10) {
                Button {
                    Task { await load(force: true) }
                } label: {
                    Label("再试一次", systemImage: "arrow.clockwise")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 18)
                        .frame(height: 42)
                        .background(Palette.coral, in: Capsule())
                }
                .buttonStyle(PressableCardStyle())

                Button {
                    showParent = true
                } label: {
                    Label("家长设置", systemImage: "shield")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Palette.inkSoft)
                        .padding(.horizontal, 18)
                        .frame(height: 42)
                        .background(Color.white.opacity(0.8), in: Capsule())
                        .overlay(Capsule().stroke(Palette.border, lineWidth: 1))
                }
                .buttonStyle(PressableCardStyle())
            }
            Spacer(minLength: 50)
        }
        .frame(maxWidth: .infinity)
    }

    private var emptyState: some View {
        VStack(spacing: 16) {
            Spacer(minLength: 50)
            BrandMark(size: 58)
            Text("这里还没有节目")
                .font(.system(size: 24, weight: .heavy, design: .rounded))
                .foregroundStyle(Palette.ink)
            Text("让家长在设置里连接 NAS，或者从本地导入视频。")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Palette.muted)
                .multilineTextAlignment(.center)
            HStack(spacing: 10) {
                Button {
                    showLocal = true
                } label: {
                    Label("导入本地视频", systemImage: "folder.badge.plus")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 18)
                        .frame(height: 42)
                        .background(Palette.coral, in: Capsule())
                }
                .buttonStyle(PressableCardStyle())

                Button {
                    showParent = true
                } label: {
                    Label("家长设置", systemImage: "shield")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Palette.inkSoft)
                        .padding(.horizontal, 18)
                        .frame(height: 42)
                        .background(Color.white.opacity(0.8), in: Capsule())
                        .overlay(Capsule().stroke(Palette.border, lineWidth: 1))
                }
                .buttonStyle(PressableCardStyle())
            }
            Spacer(minLength: 50)
        }
        .frame(maxWidth: .infinity)
    }

    private func formatTime(_ seconds: Double) -> String {
        let total = max(0, Int(seconds))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

/// 首页搜索：只列已加载的节目/剧集，结果直接可点。
struct HomeSearchView: View {
    let shows: [ShowSummary]
    let episodes: [VideoEpisode]
    let onShow: (ShowSummary) -> Void
    let onEpisode: (VideoEpisode) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @FocusState private var focused: Bool

    private var trimmed: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var matchedShows: [ShowSummary] {
        guard !trimmed.isEmpty else { return shows }
        return shows.filter { $0.title.localizedCaseInsensitiveContains(trimmed) }
    }

    private var matchedEpisodes: [VideoEpisode] {
        guard !trimmed.isEmpty else { return [] }
        return episodes.filter {
            $0.name.localizedCaseInsensitiveContains(trimmed)
                || $0.displayTitle.localizedCaseInsensitiveContains(trimmed)
                || $0.showTitle.localizedCaseInsensitiveContains(trimmed)
        }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                SoftBackground()
                VStack(spacing: 0) {
                    HStack(spacing: 10) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(Palette.muted)
                        TextField("搜节目、剧集", text: $query)
                            .font(.system(size: 15, weight: .medium))
                            .focused($focused)
                            .submitLabel(.search)
                        if !query.isEmpty {
                            Button {
                                query = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(Palette.muted)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 14)
                    .frame(height: 46)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 14))
                    .overlay(RoundedRectangle(cornerRadius: 14).stroke(Palette.border, lineWidth: 1))
                    .padding(20)

                    List {
                        if !matchedShows.isEmpty {
                            Section("节目") {
                                ForEach(matchedShows) { show in
                                    Button {
                                        onShow(show)
                                    } label: {
                                        HStack(spacing: 12) {
                                            Image(systemName: "play.rectangle.fill")
                                                .foregroundStyle(Palette.coral)
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(show.title).font(.system(size: 15, weight: .bold))
                                                Text(show.meta).font(.caption).foregroundStyle(.secondary)
                                            }
                                            Spacer()
                                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                                        }
                                    }
                                }
                            }
                        }
                        if !matchedEpisodes.isEmpty {
                            Section("剧集") {
                                ForEach(matchedEpisodes) { ep in
                                    Button {
                                        onEpisode(ep)
                                    } label: {
                                        HStack(spacing: 12) {
                                            Image(systemName: "play.circle.fill")
                                                .foregroundStyle(Palette.teal)
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(ep.displayTitle).font(.system(size: 15, weight: .semibold))
                                                Text([ep.showTitle, ep.code].filter { !$0.isEmpty }.joined(separator: " · "))
                                                    .font(.caption).foregroundStyle(.secondary)
                                            }
                                            Spacer()
                                        }
                                    }
                                }
                            }
                        }
                        if matchedShows.isEmpty, matchedEpisodes.isEmpty {
                            ContentUnavailableView("没有找到", systemImage: "magnifyingglass", description: Text("换个关键词试试"))
                                .listRowBackground(Color.clear)
                        }
                    }
                    .scrollContentBackground(.hidden)
                }
            }
            .navigationTitle("搜索")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") { dismiss() }
                }
            }
            .task {
                try? await Task.sleep(nanoseconds: 150_000_000)
                focused = true
            }
        }
    }
}
