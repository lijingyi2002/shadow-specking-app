import SwiftUI

/// MP4（AVPlayer）与 MKV（VLCKit）共用的逐句台本视图。
///
/// 两个播放引擎不同，但「台本长什么样」只应该有一份实现，避免 MKV 漏中文这类问题。
struct TranscriptPane: View {
    let lines: [SubtitleLine]
    let currentIndex: Int
    let showEnglish: Bool
    let showChinese: Bool
    let onSeek: (SubtitleLine) -> Void
    let onPrevious: () -> Void
    let onNext: () -> Void
    let onClose: () -> Void
    let recordings: [Int: RecordingItem]
    let playingRecordingURL: URL?
    let isPlayingRecording: Bool
    let onPlayRecording: (RecordingItem) -> Void
    let onDeleteRecording: (RecordingItem) -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("逐句台本").font(.subheadline.bold())
                    Text("点句子跳转 · \(lines.count) 句 · 已录 \(recordings.count) 句")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(action: onPrevious) { Image(systemName: "chevron.up") }
                Button(action: onNext) { Image(systemName: "chevron.down") }
                Button(action: onClose) { Image(systemName: "xmark") }
            }
            .padding(14)
            Divider().overlay(Color.white.opacity(0.08))
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(Array(lines.enumerated()), id: \.element.id) { index, line in
                            HStack(alignment: .top, spacing: 8) {
                                Button {
                                    onSeek(line)
                                } label: {
                                    HStack(alignment: .top, spacing: 10) {
                                        Text(formatTime(line.start))
                                            .font(.caption2.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                            .frame(width: 40, alignment: .leading)
                                        VStack(alignment: .leading, spacing: 3) {
                                            if showEnglish {
                                                Text(line.en)
                                                    .font(.system(size: 14, design: .serif))
                                                    .multilineTextAlignment(.leading)
                                            }
                                            if showChinese, let cn = line.cn, !cn.isEmpty {
                                                Text(cn)
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                                    .multilineTextAlignment(.leading)
                                            }
                                        }
                                        Spacer(minLength: 0)
                                    }
                                }
                                .buttonStyle(.plain)

                                recordingControl(index: index)
                            }
                            .padding(10)
                            .background(
                                index == currentIndex ? Color.orange.opacity(0.16) : Color.clear,
                                in: RoundedRectangle(cornerRadius: 8)
                            )
                            .foregroundStyle(index == currentIndex ? .white : .secondary)
                            .contextMenu {
                                if let recording = recordings[index] {
                                    Button("删除这句录音", role: .destructive) {
                                        onDeleteRecording(recording)
                                    }
                                }
                            }
                            .id(line.id)
                        }
                    }
                    .padding(8)
                }
                .onChange(of: currentIndex) { _, index in
                    guard index >= 0, index < lines.count else { return }
                    withAnimation(.easeInOut(duration: 0.2)) {
                        proxy.scrollTo(lines[index].id, anchor: .center)
                    }
                }
            }
        }
        .background(Color(white: 0.08))
    }

    @ViewBuilder
    private func recordingControl(index: Int) -> some View {
        if let recording = recordings[index] {
            HStack(spacing: 4) {
                Button {
                    if isPlayingRecording && playingRecordingURL == recording.url {
                        onPlayRecording(recording) // 由上层 toggle stop
                    } else {
                        onPlayRecording(recording)
                    }
                } label: {
                    Image(systemName: (isPlayingRecording && playingRecordingURL == recording.url) ? "stop.circle.fill" : "play.circle.fill")
                        .foregroundStyle(.orange)
                }
                .buttonStyle(.plain)
                .help("回放这句录音")

                Image(systemName: "mic.fill")
                    .foregroundStyle(.orange)
                    .help("这句已录音")
            }
        } else {
            Image(systemName: "mic")
                .foregroundStyle(.secondary.opacity(0.35))
                .help("这句还没录音")
        }
    }

    private func formatTime(_ seconds: Double) -> String {
        let total = Int(seconds)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
