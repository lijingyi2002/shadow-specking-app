import SwiftUI

struct RecordingFeedbackCard: View {
    let state: RecordingFeedbackController.State
    var onRetry: (() -> Void)? = nil

    @ViewBuilder
    var body: some View {
        switch state {
        case .idle, .checking:
            EmptyView()
        case .result(let result):
            resultCard(result)
        case .failed(let message):
            failedCard(message)
        }
    }

    private func resultCard(_ result: SpeakingFeedbackResult) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if result.reliability != .reliable {
                Label("识别不够清楚，请靠近麦克风重试", systemImage: "questionmark.bubble")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.orange)
            } else {
                let contentComplete = result.missingContentWords.isEmpty
                    && result.missingSmallWordCount == 0
                    && result.extraContentWords.isEmpty
                if contentComplete {
                    Label("内容基本完整", systemImage: "checkmark.circle.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.green)
                } else {
                    if !result.missingContentWords.isEmpty {
                        feedbackLine("可能漏了", result.missingContentWords.joined(separator: "、"))
                    }
                    if result.missingSmallWordCount > 0 {
                        feedbackLine("小词", "有几个可能没读清楚")
                    }
                    if !result.extraContentWords.isEmpty {
                        feedbackLine("可能多说了", result.extraContentWords.joined(separator: "、"))
                    }
                }

                if let pace = result.pace {
                    feedbackLine("语速", paceTitle(pace))
                }
                if result.pausePattern != .unknown {
                    feedbackLine("停顿", pauseTitle(result.pausePattern))
                }
            }

            Text("Apple 本地识别，儿童发音或环境噪音可能造成误判，仅供参考；不评价重音、连读和语调。")
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.68))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: 380, alignment: .leading)
        .background(.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 12))
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.25), radius: 8, y: 3)
    }

    private func failedCard(_ message: String) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(message)
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if let onRetry {
                Button("重试", action: onRetry)
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.bordered)
                    .tint(.orange)
            }
        }
        .padding(12)
        .frame(maxWidth: 380, alignment: .leading)
        .background(.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 12))
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.25), radius: 8, y: 3)
    }

    private func feedbackLine(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Text("\(title)：")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white.opacity(0.72))
            Text(value)
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func paceTitle(_ pace: SpeechPace) -> String {
        switch pace {
        case .fast: return "偏快"
        case .close: return "接近示范"
        case .slow: return "偏慢"
        }
    }

    private func pauseTitle(_ pattern: PausePattern) -> String {
        switch pattern {
        case .smooth: return "较连贯"
        case .choppy: return "中间有明显停顿"
        case .unknown: return "暂无法判断"
        }
    }
}
