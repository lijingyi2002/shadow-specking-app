import Foundation

/// 首页/节目页共用的播放启动器：准备 SMB 客户端、本地 Range 服务和 PlaybackItem。
@MainActor
final class PlaybackLauncher: ObservableObject {
    @Published var selected: PlaybackItem?
    @Published var opening = false
    @Published var error: String?

    private(set) var client: SMBClient?
    private var server: LocalRangeServer?

    func ensureClient(settings: SettingsStore) async throws -> SMBClient {
        if let client { return client }
        let next = try settings.makeClient()
        try await next.connect()
        client = next
        return next
    }

    func openSMB(path: String, title: String, size: Int64, settings: SettingsStore) async {
        guard !opening else { return }
        opening = true
        defer { opening = false }
        error = nil
        var step = "client"
        do {
            let client = try await ensureClient(settings: settings)
            step = "size"
            let resolvedSize = size > 0 ? size : try await client.size(path: path)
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
            step = "register"
            guard let url = rangeServer.register(path: path, size: resolvedSize, client: client) else {
                throw SMBClientError.invalidAddress
            }
            step = "subtitle"
            let subtitle = try? await client.findSubtitle(for: path)
            step = "select"
            selected = PlaybackItem(
                title: title,
                videoPath: path,
                subtitlePath: subtitle,
                streamURL: url,
                size: resolvedSize
            )
        } catch {
            Diagnostics.log("open smb failed step=\(step) path=\(path) size=\(size) error=\(error.localizedDescription)")
            self.error = "这个视频暂时打不开，请稍后再试。"
        }
    }

    func open(_ episode: VideoEpisode, settings: SettingsStore) async {
        await openSMB(path: episode.path, title: episode.name, size: episode.size, settings: settings)
    }

    func open(_ record: PlaybackHistoryRecord, settings: SettingsStore) async {
        if record.isLocal {
            let url = URL(fileURLWithPath: record.path)
            guard FileManager.default.fileExists(atPath: url.path) else {
                error = "本地视频已经不在 App 里了。"
                return
            }
            let subtitleURL = url.deletingPathExtension().appendingPathExtension("srt")
            let localSubtitle = FileManager.default.fileExists(atPath: subtitleURL.path) ? subtitleURL : nil
            let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
            error = nil
            selected = PlaybackItem(
                title: record.title,
                videoPath: url.path,
                subtitlePath: localSubtitle?.path,
                streamURL: url,
                size: size,
                localSubtitleURL: localSubtitle
            )
        } else {
            await openSMB(path: record.path, title: record.title, size: 0, settings: settings)
        }
    }

    func clearError() {
        error = nil
    }
}
