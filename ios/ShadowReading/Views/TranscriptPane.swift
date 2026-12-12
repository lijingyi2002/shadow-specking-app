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

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("逐句台本").font(.subheadline.bold())
                    Text("点句子跳转 · \(lines.count) 句")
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
                                .padding(10)
                                .background(
                                    index == currentIndex ? Color.orange.opacity(0.16) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 8)
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(index == currentIndex ? .white : .secondary)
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

    private func formatTime(_ seconds: Double) -> String {
        let total = Int(seconds)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
