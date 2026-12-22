import SwiftUI

/// 可交给播放器的视频描述。
struct PlaybackItem: Identifiable {
    let id = UUID()
    let title: String
    let videoPath: String
    let subtitlePath: String?
    let streamURL: URL
    let size: Int64
    /// 本地视频时直接指向沙盒里的 SRT；SMB 视频为 nil。
    let localSubtitleURL: URL?
    /// 收藏句子跳转：打开后直接从这个视频时间开始播放（nil = 沿用历史续播）。
    let initialSeekTime: Double?

    var needsVLC: Bool {
        // Phase 3：默认统一走 VLCKit（MP4/MKV/本地/SMB 都一套播放器与 Session）；
        // 迁移期保留 SMR_PLAYBACK_ENGINE=avplayer 作为 AVPlayer 回退开关。
        switch ProcessInfo.processInfo.environment["SMR_PLAYBACK_ENGINE"]?.lowercased() {
        case "avplayer": return false
        case "vlc": return true
        default: return true
        }
    }

    init(title: String, videoPath: String, subtitlePath: String?, streamURL: URL, size: Int64, localSubtitleURL: URL? = nil, initialSeekTime: Double? = nil) {
        self.title = title
        self.videoPath = videoPath
        self.subtitlePath = subtitlePath
        self.streamURL = streamURL
        self.size = size
        self.localSubtitleURL = localSubtitleURL
        self.initialSeekTime = initialSeekTime
    }
}

/// 通过 SMB 浏览 NAS 目录，选择视频后交给本地 Range + AVPlayer。
struct BrowserView: View {
    @ObservedObject var settings: SettingsStore
    @State private var path = "/"
    @State private var items: [SMBItem] = []
    @State private var client: SMBClient?
    @State private var server: LocalRangeServer?
    @State private var registeredURL: URL?
    @State private var selected: PlaybackItem?
    @State private var loading = true
    @State private var error: String?
    @State private var opening = false
    @State private var showSettings = false
    @State private var showLocalMedia = false
    @State private var showVocabularyLibrary = false
    @State private var autoOpened = false
    @State private var favorites: [String]

    init(settings: SettingsStore) {
        _settings = ObservedObject(wrappedValue: settings)
        _path = State(initialValue: settings.initialPath)
        _favorites = State(initialValue: UserDefaults.standard.stringArray(forKey: "smb.favorites") ?? [])
    }

    private var rootPath: String { settings.initialPath }

    private var currentTitle: String {
        path == rootPath ? "媒体库" : (path as NSString).lastPathComponent
    }

    var body: some View {
        Group {
            if let error, items.isEmpty {
                ContentUnavailableView {
                    Label("连不上 SMB", systemImage: "externaldrive.badge.xmark")
                } description: {
                    Text(error)
                } actions: {
                    Button("重试") { Task { await reload() } }
                    Button("检查设置") { showSettings = true }
                }
            } else if loading {
                ProgressView("正在读取 NAS…")
            } else {
                List {
                    if path != rootPath {
                        Button {
                            let parent = (path as NSString).deletingLastPathComponent
                            let normalized = parent.isEmpty ? "/" : parent
                            path = normalized.hasPrefix(rootPath) ? normalized : rootPath
                        } label: {
                            Label("返回上一级", systemImage: "chevron.left")
                        }
                    }
                    if path == rootPath, !favorites.isEmpty {
                        Section("收藏夹") {
                            ForEach(favorites, id: \.self) { favorite in
                                Button {
                                    path = favorite
                                } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: "bookmark.fill")
                                            .foregroundStyle(.yellow)
                                            .frame(width: 26)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text((favorite as NSString).lastPathComponent.isEmpty ? favorite : (favorite as NSString).lastPathComponent)
                                                .lineLimit(1)
                                            Text(favorite).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                        }
                                        Spacer()
                                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                                    }
                                    .padding(.vertical, 4)
                                }
                            }
                            .onDelete { offsets in
                                favorites.remove(atOffsets: offsets)
                                saveFavorites()
                            }
                        }
                    }
                    ForEach(items) { item in
                        if item.isDirectory {
                            Button {
                                path = item.path
                            } label: {
                                row(item, systemImage: "folder.fill", color: .orange)
                            }
                        } else if item.isVideo {
                            Button {
                                Task { await open(item) }
                            } label: {
                                row(item, systemImage: "play.rectangle.fill", color: .accentColor)
                            }
                        }
                    }
                    if items.isEmpty {
                        Text("这个目录没有视频").foregroundStyle(.secondary)
                    }
                }
                .listStyle(.insetGrouped)
                .refreshable { await reload() }
            }
        }
        .navigationTitle(currentTitle)
        .toolbar {
            if path != rootPath {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        path = rootPath
                    } label: {
                        Label("媒体库", systemImage: "house")
                    }
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showVocabularyLibrary = true
                } label: {
                    Image(systemName: "text.book.closed")
                }
                .help("词汇工坊")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    toggleFavorite()
                } label: {
                    Image(systemName: favorites.contains(path) ? "bookmark.fill" : "bookmark")
                }
                .disabled(path == rootPath)
                .help("收藏当前文件夹")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showLocalMedia = true
                } label: {
                    Image(systemName: "folder.badge.plus")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showSettings = true
                } label: {
                    Label("设置", systemImage: "gear")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                if opening { ProgressView() }
            }
        }
        .sheet(isPresented: $showLocalMedia) {
            LocalMediaView(settings: settings)
        }
        .sheet(isPresented: $showVocabularyLibrary) {
            VocabularyLibraryView()
        }
        .sheet(isPresented: $showSettings) {
            NavigationStack {
                SettingsView(settings: settings)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button("关闭") { showSettings = false }
                        }
                    }
            }
            .onDisappear {
                // 设置里可能改了 share/子目录；关闭设置后回到新的起始目录。
                path = settings.initialPath
                client = nil
                Task { await reload() }
            }
        }
        .fullScreenCover(item: $selected, onDismiss: {
            if let url = registeredURL {
                server?.unregister(url: url)
                registeredURL = nil
            }
        }) { item in
            if item.needsVLC {
                PlayerScreen(item: item, settings: settings, client: client)
            } else if let client {
                LegacyAVPlayerScreen(item: item, client: client, settings: settings)
            }
        }
        .task {
            if path == "/" && rootPath != "/" { path = rootPath }
            await reload()
        }
        .onChange(of: path) { _, _ in Task { await loadItems() } }
    }

    @ViewBuilder
    private func row(_ item: SMBItem, systemImage: String, color: Color) -> some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage)
                .foregroundStyle(color)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).lineLimit(1)
                if !item.isDirectory {
                    Text("\(formatBytes(item.size)) · \(item.fileExtension.uppercased())")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if !item.isDirectory {
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 4)
    }

    private func ensureClient() async throws -> SMBClient {
        if let client { return client }
        let next = try settings.makeClient()
        try await next.connect()
        client = next
        return next
    }

    private func reload() async {
        loading = true
        error = nil
        client = nil
        do {
            _ = try await ensureClient()
            await loadItems()
            await autoOpenIfRequested()
        } catch {
            self.error = "连接目标 \(settings.host):\(settings.port)/\(settings.share)\n\(error.localizedDescription)"
        }
        loading = false
    }

    /// Phase 0 自动化验证：SMR_AUTOPLAY=1 时自动打开第一个 MP4，便于抓 Range 日志。
    private func autoOpenIfRequested() async {
        guard !autoOpened,
              ProcessInfo.processInfo.environment["SMR_AUTOPLAY"] == "1",
              let video = items.first(where: { item in
                  guard item.isVideo else { return false }
                  guard let name = ProcessInfo.processInfo.environment["SMR_AUTOPLAY_NAME"],
                        !name.isEmpty else { return true }
                  return item.name.localizedCaseInsensitiveContains(name)
              }) else { return }
        autoOpened = true
        await open(video)
    }

    private func loadItems() async {
        do {
            let client = try await ensureClient()
            items = try await client.list(path: path)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func open(_ item: SMBItem) async {
        guard !opening else { return }
        opening = true
        defer { opening = false }
        do {
            let client = try await ensureClient()
            let size = item.size > 0 ? item.size : try await client.size(path: item.path)
            let rangeServer: LocalRangeServer
            if let server {
                rangeServer = server
            } else {
                let created = try LocalRangeServer()
                _ = try await created.start()
                server = created
                rangeServer = created
            }
            guard let url = rangeServer.register(path: item.path, size: size, client: client) else {
                throw SMBClientError.invalidAddress
            }
            registeredURL = url
            let subtitle = try await client.findSubtitle(for: item.path)
            selected = PlaybackItem(
                title: item.name,
                videoPath: item.path,
                subtitlePath: subtitle,
                streamURL: url,
                size: size
            )
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func toggleFavorite() {
        guard path != rootPath else { return }
        if let index = favorites.firstIndex(of: path) {
            favorites.remove(at: index)
        } else {
            favorites.append(path)
        }
        saveFavorites()
    }

    private func saveFavorites() {
        UserDefaults.standard.set(favorites, forKey: "smb.favorites")
    }

    private func formatBytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }
}
