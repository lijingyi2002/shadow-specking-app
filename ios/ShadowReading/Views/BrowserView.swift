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

    init(title: String, videoPath: String, subtitlePath: String?, streamURL: URL, size: Int64, localSubtitleURL: URL? = nil) {
        self.title = title
        self.videoPath = videoPath
        self.subtitlePath = subtitlePath
        self.streamURL = streamURL
        self.size = size
        self.localSubtitleURL = localSubtitleURL
    }
}

/// 通过 SMB 浏览 NAS 目录，选择视频后交给本地 Range + AVPlayer。
struct BrowserView: View {
    @ObservedObject var settings: SettingsStore
    @State private var path = "/"
    @State private var items: [SMBItem] = []
    @State private var client: SMBClient?
    @State private var server: LocalRangeServer?
    @State private var selected: PlaybackItem?
    @State private var loading = true
    @State private var error: String?
    @State private var opening = false
    @State private var showSettings = false
    @State private var showLocalMedia = false
    @State private var autoOpened = false

    private var currentTitle: String {
        path == "/" ? "媒体库" : (path as NSString).lastPathComponent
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
                    if path != "/" {
                        Button {
                            path = (path as NSString).deletingLastPathComponent
                            if path.isEmpty { path = "/" }
                        } label: {
                            Label("返回上一级", systemImage: "chevron.left")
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
                client = nil
                Task { await reload() }
            }
        }
        .fullScreenCover(item: $selected) { item in
            if let client {
                PlayerScreen(item: item, client: client, settings: settings)
            }
        }
        .task { await reload() }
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

    private func formatBytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }
}
