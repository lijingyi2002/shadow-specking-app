import AVFoundation
import AVKit
import SwiftUI

@MainActor
final class PlayerViewModel: ObservableObject {
    let item: PlaybackItem
    let player: AVPlayer
    private let client: SMBClient
    private var timeObserver: Any?

    @Published var lines: [SubtitleLine] = []
    @Published var currentIndex: Int = -1
    @Published var currentTime: Double = 0
    @Published var loopSentence = false
    @Published var showChinese = true
    @Published var error: String?

    init(item: PlaybackItem, client: SMBClient) {
        self.item = item
        self.client = client
        self.player = AVPlayer(url: item.streamURL)
        player.automaticallyWaitsToMinimizeStalling = true
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.1, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            Task { @MainActor in
                self?.tick(seconds: time.seconds)
            }
        }
    }

    deinit {
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
        }
    }

    var currentLine: SubtitleLine? {
        guard currentIndex >= 0, currentIndex < lines.count else { return nil }
        return lines[currentIndex]
    }

    func load() async {
        guard let subtitlePath = item.subtitlePath else {
            error = "没有找到同名字幕（.srt）"
            return
        }
        do {
            let data = try await client.read(path: subtitlePath)
            guard let text = String(data: data, encoding: .utf8)
                ?? String(data: data, encoding: .isoLatin1) else {
                error = "字幕不是可识别的文本编码"
                return
            }
            lines = SharedSRT.parse(text)
            error = lines.isEmpty ? "字幕解析结果为空" : nil
        } catch {
            self.error = "字幕加载失败：\(error.localizedDescription)"
        }
    }

    func play() {
        player.play()
    }

    func stop() {
        player.pause()
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
    }

    func seek(to line: SubtitleLine) {
        player.seek(
            to: CMTime(seconds: max(0, line.start + 0.01), preferredTimescale: 600),
            toleranceBefore: .zero,
            toleranceAfter: .zero
        )
        player.play()
    }

    func jump(by offset: Int) {
        guard !lines.isEmpty else { return }
        let base = currentIndex < 0 ? 0 : currentIndex
        let target = min(max(base + offset, 0), lines.count - 1)
        seek(to: lines[target])
    }

    private func tick(seconds: Double) {
        guard seconds.isFinite else { return }
        currentTime = seconds
        if lines.isEmpty { return }
        if seconds < (lines.first?.start ?? 0) {
            if currentIndex != -1 { currentIndex = -1 }
            return
        }
        var index = lines.count - 1
        for (offset, line) in lines.enumerated() where line.start <= seconds {
            index = offset
        }
        if index != currentIndex {
            currentIndex = index
        }
        guard loopSentence, index < lines.count else { return }
        let line = lines[index]
        if line.end > line.start, seconds >= line.end - 0.06 {
            player.seek(
                to: CMTime(seconds: max(0, line.start + 0.01), preferredTimescale: 600),
                toleranceBefore: .zero,
                toleranceAfter: .zero
            )
        }
    }
}

/// Phase 0 播放页：原生 AVPlayer + 自绘字幕/台本，验证 SMB → Range → 播放 → 字幕同步。
struct PlayerScreen: View {
    @StateObject private var model: PlayerViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var showBar = true

    init(item: PlaybackItem, client: SMBClient) {
        _model = StateObject(wrappedValue: PlayerViewModel(item: item, client: client))
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            HStack(spacing: 0) {
                videoPane
                Divider().overlay(Color.white.opacity(0.08))
                transcriptPane
                    .frame(width: 380)
            }
        }
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .statusBarHidden()
        .task {
            await model.load()
            model.play()
        }
        .onDisappear { model.stop() }
    }

    private var header: some View {
        HStack(spacing: 16) {
            Button {
                dismiss()
            } label: {
                Label("返回", systemImage: "chevron.left")
                    .labelStyle(.iconOnly)
                    .font(.title3)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(model.item.title)
                    .font(.headline)
                    .lineLimit(1)
                HStack(spacing: 8) {
                    Text(model.currentLine.map { "第 \($0.id + 1) 句 / 共 \(model.lines.count) 句" } ?? "字幕加载中…")
                    Text("·")
                    Text(String(format: "%.1fs", model.currentTime))
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
            if let error = model.error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .lineLimit(1)
            }
            Button {
                model.loopSentence.toggle()
            } label: {
                Label("单句循环", systemImage: model.loopSentence ? "repeat.1.circle.fill" : "repeat.1.circle")
                    .labelStyle(.titleAndIcon)
            }
            .tint(model.loopSentence ? .orange : .secondary)
            Button {
                model.showChinese.toggle()
            } label: {
                Text(model.showChinese ? "中" : "EN")
                    .font(.caption.bold())
                    .frame(width: 28, height: 28)
                    .background(Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial)
    }

    private var videoPane: some View {
        ZStack(alignment: .bottom) {
            Color.black
            VideoPlayer(player: model.player)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            subtitleOverlay
                .padding(.horizontal, 24)
                .padding(.bottom, 70)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var subtitleOverlay: some View {
        if let line = model.currentLine {
            VStack(spacing: 8) {
                if !line.en.isEmpty {
                    Text(line.en)
                        .font(.system(size: 30, weight: .medium, design: .serif))
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.9), radius: 8, y: 2)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 8)
                        .background(.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))
                }
                if model.showChinese, let cn = line.cn, !cn.isEmpty {
                    Text(cn)
                        .font(.system(size: 18))
                        .foregroundStyle(.orange.opacity(0.95))
                        .multilineTextAlignment(.center)
                        .shadow(color: .black.opacity(0.9), radius: 6)
                }
            }
        }
    }

    private var transcriptPane: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("逐句台本").font(.subheadline.bold())
                    Text("点句子跳转 · \(model.lines.count) 句")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    model.jump(by: -1)
                } label: {
                    Image(systemName: "chevron.up")
                }
                Button {
                    model.jump(by: 1)
                } label: {
                    Image(systemName: "chevron.down")
                }
            }
            .padding(14)
            Divider().overlay(Color.white.opacity(0.08))
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(Array(model.lines.enumerated()), id: \.element.id) { index, line in
                            Button {
                                model.seek(to: line)
                            } label: {
                                HStack(alignment: .top, spacing: 10) {
                                    Text(formatTime(line.start))
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                        .frame(width: 40, alignment: .leading)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(line.en)
                                            .font(.system(size: 14, design: .serif))
                                            .multilineTextAlignment(.leading)
                                        if model.showChinese, let cn = line.cn {
                                            Text(cn)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .multilineTextAlignment(.leading)
                                        }
                                    }
                                    Spacer(minLength: 0)
                                }
                                .padding(10)
                                .background(
                                    index == model.currentIndex
                                        ? Color.orange.opacity(0.16)
                                        : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 8)
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(index == model.currentIndex ? .white : .secondary)
                            .id(line.id)
                        }
                    }
                    .padding(8)
                }
                .onChange(of: model.currentIndex) { _, index in
                    guard index >= 0, index < model.lines.count else { return }
                    withAnimation(.easeInOut(duration: 0.2)) {
                        proxy.scrollTo(model.lines[index].id, anchor: .center)
                    }
                }
            }
        }
        .background(Color(white: 0.08))
    }

    private func formatTime(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "0:00" }
        let total = Int(seconds)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
