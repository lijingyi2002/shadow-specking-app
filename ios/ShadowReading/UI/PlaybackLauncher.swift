import Foundation

/// 首页/节目页共用的播放启动器：准备 SMB 客户端、本地 Range 服务和 PlaybackItem。
@MainActor
final class PlaybackLauncher: ObservableObject {
    @Published var selected: PlaybackItem?
    @Published var opening = false
    @Published var error: String?

    private(set) var client: SMBClient?
    private var server: LocalRangeServer?
    private var registeredURL: URL?

    /// `registeredURL` 覆盖 openSMB 已注册 Source、但 fullScreenCover 尚未赋值的短暂窗口。
    var hasActivePlayback: Bool { selected != nil || registeredURL != nil }

    func ensureClient(settings: SettingsStore) async throws -> SMBClient {
        Diagnostics.log("launcher.ensureClient begin cached=\(client != nil)")
        if let client {
            if client.isConnected {
                Diagnostics.log("launcher.ensureClient reuse")
                return client
            }
            Diagnostics.log("launcher.ensureClient cached stale; connect new client")
        }
        let next = try settings.makeClient()
        Diagnostics.log("launcher.ensureClient connect begin")
        try await next.connect()
        Diagnostics.log("launcher.ensureClient connect done")
        client = next
        return next
    }

    /// 回前台时：没有播放器就重建监听；活跃播放器必须继续使用原端口与 Source。
    func resetRangeServerForForeground() {
        guard PlaybackRangeResumePolicy.shouldResetRangeServer(hasActivePlayback: hasActivePlayback) else {
            Diagnostics.log("range server retained for active player port=\(server?.port ?? 0) sources=\(server?.sourceCount ?? 0)")
            return
        }
        resetRangeServer()
    }

    /// 空闲回前台或显式调试时重建监听。
    func resetRangeServer() {
        server?.stop()
        server = nil
        registeredURL = nil
        Diagnostics.log("range server reset for foreground")
    }

    /// 播放器关闭后释放 Range Source 及其缓存；不释放会一直占着最多 300MB 的分块缓存。
    func releaseRangeSource() {
        guard let url = registeredURL else { return }
        server?.unregister(url: url)
        registeredURL = nil
    }

    func openSMB(path: String, title: String, size: Int64, settings: SettingsStore, initialSeek: Double? = nil) async {
        Diagnostics.log("openSMB begin title=\(title) path=\(path) size=\(size)")
        guard !opening else { return }
        opening = true
        defer { opening = false }
        error = nil
        var step = "client"
        do {
            let client = try await ensureClient(settings: settings)
            Diagnostics.log("openSMB client ready step=\(step)")
            step = "size"
            let resolvedSize = size > 0 ? size : try await client.size(path: path)
            Diagnostics.log("openSMB size ready value=\(resolvedSize)")
            step = "server"
            let rangeServer: LocalRangeServer
            if let server {
                rangeServer = server
            } else {
                let created = try LocalRangeServer()
                _ = try await created.start()
                server = created
                rangeServer = created
            }
            Diagnostics.log("openSMB server ready")
            step = "register"
            guard let url = rangeServer.register(path: path, size: resolvedSize, client: client) else {
                throw SMBClientError.invalidAddress
            }
            registeredURL = url
            Diagnostics.log("openSMB register done")
            step = "subtitle"
            Diagnostics.log("openSMB subtitle begin")
            let subtitle = try? await client.findSubtitle(for: path)
            Diagnostics.log("openSMB subtitle done")
            step = "select"
            selected = PlaybackItem(
                title: title,
                videoPath: path,
                subtitlePath: subtitle,
                streamURL: url,
                size: resolvedSize,
                initialSeekTime: initialSeek
            )
            Diagnostics.log("openSMB selected \(title)")
        } catch {
            Diagnostics.log("open smb failed step=\(step) path=\(path) size=\(size) error=\(error.localizedDescription)")
            self.error = "这个视频暂时打不开，请稍后再试。"
        }
    }

    func open(_ episode: VideoEpisode, settings: SettingsStore, initialSeek: Double? = nil) async {
        Diagnostics.log("launcher.open episode=\(episode.name)")
        await openSMB(path: episode.path, title: episode.name, size: episode.size, settings: settings, initialSeek: initialSeek)
    }

    func open(_ record: PlaybackHistoryRecord, settings: SettingsStore) async {
        if record.isLocal {
            openLocal(path: record.path, title: record.title, initialSeek: nil)
        } else {
            await openSMB(path: record.path, title: record.title, size: 0, settings: settings)
        }
    }

    /// 收藏句子：打开对应视频并跳到该句开头播放。
    func open(_ favorite: FavoriteSentence, settings: SettingsStore) async {
        if favorite.isLocal {
            openLocal(path: favorite.videoPath, title: favorite.mediaTitle, initialSeek: favorite.start)
        } else {
            await openSMB(
                path: favorite.videoPath,
                title: favorite.mediaTitle,
                size: 0,
                settings: settings,
                initialSeek: favorite.start
            )
        }
    }

    /// 词汇条目：打开对应视频并跳到该句开头播放；NAS 连不上时只设置 error，不打开播放器。
    func open(vocabEntry entry: GlobalVocabEntry, settings: SettingsStore) async {
        if Self.isLocalPath(entry.videoPath) {
            openLocal(path: entry.videoPath, title: entry.videoTitle, initialSeek: entry.time)
        } else {
            await openSMB(
                path: entry.videoPath,
                title: entry.videoTitle,
                size: 0,
                settings: settings,
                initialSeek: entry.time
            )
        }
    }

    /// 本地视频保存在沙盒 Documents/LocalMedia；其余路径都当 NAS(SMB) 处理。
    static func isLocalPath(_ path: String) -> Bool {
        path.contains("/Documents/LocalMedia/")
    }

    private func openLocal(path: String, title: String, initialSeek: Double?) {
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: url.path) else {
            error = "本地视频已经不在 App 里了。"
            return
        }
        let subtitleURL = url.deletingPathExtension().appendingPathExtension("srt")
        let localSubtitle = FileManager.default.fileExists(atPath: subtitleURL.path) ? subtitleURL : nil
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
        error = nil
        selected = PlaybackItem(
            title: title,
            videoPath: url.path,
            subtitlePath: localSubtitle?.path,
            streamURL: url,
            size: size,
            localSubtitleURL: localSubtitle,
            initialSeekTime: initialSeek
        )
    }

    func clearError() {
        error = nil
    }
}
