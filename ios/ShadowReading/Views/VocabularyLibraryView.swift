import SwiftUI

/// 跨视频词汇库：按视频播放顺序 → 视频内首次出现顺序聚合。
struct VocabularyLibraryView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var entries: [GlobalVocabEntry] = []
    @State private var query = ""
    @State private var selected: GlobalVocabEntry?
    @State private var showReview = false

    private var filtered: [GlobalVocabEntry] {
        guard !query.isEmpty else { return entries }
        return entries.filter {
            $0.word.localizedCaseInsensitiveContains(query)
                || $0.videoTitle.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        NavigationStack {
            List(filtered) { entry in
                Button {
                    selected = entry
                } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text(entry.word).font(.headline)
                            Spacer()
                            Text(entry.videoTitle)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Text(formatTime(entry.time))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Text(entry.sentence)
                            .font(.system(size: 14, design: .serif))
                            .lineLimit(2)
                        if let cn = entry.sentenceCN, !cn.isEmpty {
                            Text(cn)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .buttonStyle(.plain)
            }
            .searchable(text: $query, prompt: "搜索词汇/视频")
            .navigationTitle("词汇工坊 · \(entries.count)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("复习") { showReview = true }
                        .disabled(entries.isEmpty)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .overlay {
                if entries.isEmpty {
                    ContentUnavailableView(
                        "还没有词汇",
                        systemImage: "text.book.closed",
                        description: Text("播放带字幕的视频后，词汇会自动进入这里。")
                    )
                }
            }
            .task { entries = VocabularyStore.shared.allWords() }
            .sheet(item: $selected) { entry in
                WordMeaningSheet(entry: legacyEntry(entry), videoPath: entry.videoPath)
            }
            .sheet(isPresented: $showReview) {
                ReviewView(entries: VocabularyStore.shared.reviewQueue())
            }
        }
    }

    private func legacyEntry(_ entry: GlobalVocabEntry) -> VocabEntry {
        VocabEntry(
            id: entry.word,
            word: entry.word,
            firstLineIndex: entry.lineIndex,
            count: entry.count,
            time: entry.time,
            sentence: entry.sentence,
            sentenceCN: entry.sentenceCN
        )
    }

    private func formatTime(_ seconds: Double) -> String {
        let total = Int(seconds)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

/// 极简复习流程：到期词 → 显示答案 → 认识/不认识 → 下次间隔。
struct ReviewView: View {
    let entries: [GlobalVocabEntry]
    @Environment(\.dismiss) private var dismiss
    @State private var index = 0
    @State private var revealed = false
    @State private var finished = false
    @State private var selected: GlobalVocabEntry?

    private var current: GlobalVocabEntry? {
        guard index >= 0, index < entries.count else { return nil }
        return entries[index]
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 22) {
                if finished || entries.isEmpty {
                    ContentUnavailableView(
                        entries.isEmpty ? "今天没有到期词汇" : "本轮复习完成",
                        systemImage: "checkmark.seal",
                        description: Text(entries.isEmpty ? "继续播放视频积累词汇吧。" : "共复习 \(entries.count) 个词。")
                    )
                    Button("完成") { dismiss() }
                        .buttonStyle(.borderedProminent)
                } else if let current {
                    Spacer()
                    Text(current.word)
                        .font(.system(size: 44, weight: .bold, design: .serif))
                    Text(current.videoTitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    GroupBox {
                        Text(current.sentence)
                            .font(.system(size: 19, design: .serif))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if revealed {
                        GroupBox {
                            VStack(alignment: .leading, spacing: 8) {
                                if let cn = current.sentenceCN, !cn.isEmpty {
                                    Text(cn).font(.body)
                                }
                                Button("查看词卡释义") { selected = current }
                                    .font(.caption)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        HStack(spacing: 16) {
                            Button("不认识") { answer(false) }
                                .buttonStyle(.bordered)
                                .tint(.red)
                            Button("认识") { answer(true) }
                                .buttonStyle(.borderedProminent)
                                .tint(.green)
                        }
                    } else {
                        Button("显示答案") { revealed = true }
                            .buttonStyle(.borderedProminent)
                            .tint(.orange)
                    }
                    Spacer()
                    Text("\(index + 1) / \(entries.count)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .padding(24)
            .navigationTitle("词汇复习")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
            .sheet(item: $selected) { entry in
                WordMeaningSheet(
                    entry: VocabEntry(
                        id: entry.word,
                        word: entry.word,
                        firstLineIndex: entry.lineIndex,
                        count: entry.count,
                        time: entry.time,
                        sentence: entry.sentence,
                        sentenceCN: entry.sentenceCN
                    ),
                    videoPath: entry.videoPath
                )
            }
        }
    }

    private func answer(_ known: Bool) {
        guard let current else { return }
        VocabularyStore.shared.recordReview(word: current.word, known: known)
        if index + 1 >= entries.count {
            finished = true
        } else {
            index += 1
            revealed = false
        }
    }
}
