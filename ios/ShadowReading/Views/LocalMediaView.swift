import SwiftUI
import UniformTypeIdentifiers
import AVFoundation

struct LocalMediaItem: Identifiable, Hashable {
    var id: URL { videoURL }
    let name: String
    let videoURL: URL
    let subtitleURL: URL?
    let size: Int64
}

/// 本地视频：从「文件」导入 mp4/mov + 同名 srt，直接交给 AVPlayer 播放。
/// 注意：AVPlayer 不支持 MKV/Opus 等格式，那些走 Phase 2 的 VLCKit。
struct LocalMediaView: View {
    @ObservedObject var settings: SettingsStore
    @Environment(\.dismiss) private var dismiss
    @State private var items: [LocalMediaItem] = []
    @State private var selected: PlaybackItem?
    @State private var showImporter = false
    @State private var error: String?
    @State private var importing = false

    private var directory: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent("LocalMedia", isDirectory: true)
    }

    var body: some View {
        NavigationStack {
            List {
                if items.isEmpty {
                    ContentUnavailableView(
                        "还没有本地视频",
                        systemImage: "film.stack",
                        description: Text("从「文件」选择 mp4/mov 和同名 .srt（可选）。")
                    )
                }
                ForEach(items) { item in
                    Button {
                        selected = PlaybackItem(
                            title: item.name,
                            videoPath: item.videoURL.path,
                            subtitlePath: item.subtitleURL?.path,
                            streamURL: item.videoURL,
                            size: item.size,
                            localSubtitleURL: item.subtitleURL
                        )
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "play.rectangle.fill")
                                .foregroundStyle(Color.accentColor)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.name).lineLimit(1)
                                HStack(spacing: 8) {
                                    Text(ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file))
                                    Text(item.subtitleURL == nil ? "无字幕" : "有字幕")
                                        .foregroundStyle(item.subtitleURL == nil ? .orange : .secondary)
                                }
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .onDelete(perform: delete)
            }
            .navigationTitle("本地视频")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showImporter = true
                    } label: {
                        if importing { ProgressView() } else { Label("导入", systemImage: "plus") }
                    }
                    .disabled(importing)
                }
            }
            .overlay(alignment: .bottom) {
                if let error {
                    Text(error)
                        .font(.caption)
                        .padding(10)
                        .background(.red.opacity(0.85), in: Capsule())
                        .foregroundStyle(.white)
                        .padding(.bottom, 12)
                }
            }
            .fileImporter(
                isPresented: $showImporter,
                allowedContentTypes: [.movie, .mpeg4Movie, .quickTimeMovie, .plainText],
                allowsMultipleSelection: true
            ) { result in
                Task { await handleImport(result) }
            }
            .task {
                let env = ProcessInfo.processInfo.environment
                if env["SMR_LOCAL_CLEANUP"] == "1" {
                    // 清理本地 A/B 临时素材（ab-* / mini-test.*），不动用户导入的视频。
                    let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
                    for file in files where file.lastPathComponent.hasPrefix("ab-") || file.lastPathComponent.hasPrefix("mini-test") {
                        try? FileManager.default.removeItem(at: file)
                    }
                }
                load()
                if env["SMR_AUTOOPEN_LOCAL"] == "1", selected == nil {
                    let filter = env["SMR_AUTOOPEN_LOCAL_NAME"]
                    let pick = filter.flatMap { name in items.first { $0.name.localizedCaseInsensitiveContains(name) } } ?? items.first
                    if let first = pick {
                        Diagnostics.log("auto open local \(first.name) engine=\(first.videoURL.pathExtension)")
                        selected = PlaybackItem(
                            title: first.name,
                            videoPath: first.videoURL.path,
                            subtitlePath: first.subtitleURL?.path,
                            streamURL: first.videoURL,
                            size: first.size,
                            localSubtitleURL: first.subtitleURL
                        )
                    }
                }
            }
            .fullScreenCover(item: $selected) { item in
                if item.needsVLC {
                    PlayerScreen(item: item, settings: settings, client: nil)
                } else {
                    LegacyAVPlayerScreen(item: item, client: nil, settings: settings)
                }
            }
        }
    }

    private func load() {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let files = try FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.fileSizeKey],
                options: .skipsHiddenFiles
            )
            let videoExtensions = Set(["mp4", "m4v", "mov", "mkv", "webm", "avi", "ts", "m2ts", "flv", "wmv"])
            items = files
                .filter { videoExtensions.contains($0.pathExtension.lowercased()) }
                .map { url in
                    let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
                    let subtitle = directory.appendingPathComponent(url.deletingPathExtension().lastPathComponent + ".srt")
                    let hasSubtitle = FileManager.default.fileExists(atPath: subtitle.path)
                    return LocalMediaItem(
                        name: url.lastPathComponent,
                        videoURL: url,
                        subtitleURL: hasSubtitle ? subtitle : nil,
                        size: size
                    )
                }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func handleImport(_ result: Result<[URL], Error>) async {
        importing = true
        defer { importing = false }
        do {
            let urls = try result.get()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            for url in urls {
                let accessing = url.startAccessingSecurityScopedResource()
                defer { if accessing { url.stopAccessingSecurityScopedResource() } }
                let target = directory.appendingPathComponent(url.lastPathComponent)
                if FileManager.default.fileExists(atPath: target.path) {
                    try FileManager.default.removeItem(at: target)
                }
                try FileManager.default.copyItem(at: url, to: target)
            }
            load()
        } catch {
            self.error = "导入失败：\(error.localizedDescription)"
        }
    }

    private func delete(at offsets: IndexSet) {
        for index in offsets {
            let item = items[index]
            try? FileManager.default.removeItem(at: item.videoURL)
            if let subtitle = item.subtitleURL {
                try? FileManager.default.removeItem(at: subtitle)
            }
        }
        load()
    }
}
