import SwiftUI

/// 跨视频词汇库：按视频播放顺序 → 视频内首次出现顺序聚合。
struct VocabularyLibraryView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var entries: [GlobalVocabEntry] = []
    @State private var query = ""
    @State private var selected: GlobalVocabEntry?
    @State private var showReview = false
    @State private var reviewEntries: [GlobalVocabEntry] = []
    @State private var stats = VocabReviewStats(total: 0, due: 0, mastered: 0, reviewedToday: 0)
    @State private var autoStartedReview = false

    private var filtered: [GlobalVocabEntry] {
        guard !query.isEmpty else { return entries }
        return entries.filter {
            $0.word.localizedCaseInsensitiveContains(query)
                || $0.videoTitle.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .firstTextBaseline) {
                            Text("今日待复习").font(.headline)
                            Spacer()
                            Text("\(stats.due) 词")
                                .font(.title2.bold())
                                .foregroundStyle(.orange)
                        }
                        Text("总词汇 \(stats.total) · 已掌握 \(stats.mastered) · 今日已复习 \(stats.reviewedToday)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text("每轮最多 20 个，复习完可以再来一轮。")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Button {
                            startReview()
                        } label: {
                            Label("开始复习", systemImage: "rectangle.stack.badge.play")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.orange)
                        .disabled(entries.isEmpty)
                    }
                    .padding(.vertical, 4)
                }
                Section("全部词汇") {
                    ForEach(filtered) { entry in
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
                }
            }
            .searchable(text: $query, prompt: "搜索词汇/视频")
            .navigationTitle("词汇工坊 · \(entries.count)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("复习 \(stats.due)") { startReview() }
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
            .task {
                refresh()
                if ProcessInfo.processInfo.environment["SMR_DEBUG_VOCAB_REVIEW"] == "1", !autoStartedReview {
                    autoStartedReview = true
                    startReview()
                }
            }
            .onChange(of: showReview) { _, showing in
                if !showing { refresh() }
            }
            .sheet(item: $selected) { entry in
                WordMeaningSheet(entry: legacyEntry(entry), videoPath: entry.videoPath)
            }
            .sheet(isPresented: $showReview) {
                ReviewView(entries: reviewEntries)
            }
        }
    }

    private func refresh() {
        entries = VocabularyStore.shared.allWords()
        stats = VocabularyStore.shared.reviewStats()
    }

    private func startReview() {
        reviewEntries = VocabularyStore.shared.reviewQueue()
        showReview = true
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
