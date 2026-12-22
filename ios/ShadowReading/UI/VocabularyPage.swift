import SwiftUI

/// 独立词汇页（首页顶栏「词汇」进入）：今日待复习 / 全部词汇。
/// 每条右侧的播放按钮跳到对应视频该句开头开始播放；NAS 不可用时只提示、不跳转。
struct VocabularyPage: View {
    private enum VocabSort: String, CaseIterable, Identifiable {
        case frequency
        case alphabetical

        var id: String { rawValue }
        var title: String { self == .frequency ? "按频率" : "按字母" }
        var icon: String { self == .frequency ? "chart.bar.fill" : "textformat.abc" }
    }

    @ObservedObject var settings: SettingsStore
    @ObservedObject var launcher: PlaybackLauncher
    @AppStorage("home.displayName") private var displayName = "Eason"
    @StateObject private var network = NetworkMonitor()

    var onHome: () -> Void
    var onShows: () -> Void
    var onLocal: () -> Void
    var onVocab: () -> Void
    var onSearch: () -> Void
    var onParent: () -> Void

    @State private var entries: [GlobalVocabEntry] = []
    @State private var query = ""
    @State private var sortMode: VocabSort = .frequency
    @State private var selected: GlobalVocabEntry?
    @State private var showReview = false
    @State private var reviewEntries: [GlobalVocabEntry] = []
    @State private var stats = VocabReviewStats(total: 0, due: 0, mastered: 0, reviewedToday: 0)
    @State private var autoStartedReview = false
    @State private var autoJumped = false
    @State private var jumpingEntryID: String?
    @State private var alertMessage: String?

    private var filtered: [GlobalVocabEntry] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = trimmed.isEmpty ? entries : entries.filter {
            $0.word.localizedCaseInsensitiveContains(trimmed)
                || $0.videoTitle.localizedCaseInsensitiveContains(trimmed)
        }
        switch sortMode {
        case .frequency:
            return base.sorted {
                if $0.count != $1.count { return $0.count > $1.count }
                return $0.word.localizedCaseInsensitiveCompare($1.word) == .orderedAscending
            }
        case .alphabetical:
            return base.sorted {
                $0.word.localizedCaseInsensitiveCompare($1.word) == .orderedAscending
            }
        }
    }

    var body: some View {
        ZStack {
            SoftBackground()
            VStack(spacing: 0) {
                BrandTopBar(
                    active: .vocab,
                    displayName: displayName,
                    onHome: onHome,
                    onShows: onShows,
                    onLocal: onLocal,
                    onVocab: onVocab,
                    onSearch: onSearch,
                    onParent: onParent
                )
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 14) {
                        header
                        if entries.isEmpty {
                            emptyState
                        } else {
                            HStack(spacing: 10) {
                                searchField
                                sortMenu
                            }
                            LazyVStack(alignment: .leading, spacing: 10) {
                                ForEach(filtered) { entry in
                                    row(entry)
                                }
                            }
                            if filtered.isEmpty {
                                Text("没有找到「\(query)」相关的词汇。")
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(Palette.muted)
                                    .padding(.top, 6)
                            }
                        }
                    }
                    .padding(.horizontal, 32)
                    .padding(.vertical, 18)
                }
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .task {
            refresh()
            Diagnostics.log("vocab page open words=\(entries.count)")
            if ProcessInfo.processInfo.environment["SMR_DEBUG_VOCAB_REVIEW"] == "1", !autoStartedReview {
                autoStartedReview = true
                startReview()
            }
            if let raw = ProcessInfo.processInfo.environment["SMR_DEBUG_VOCAB_JUMP"], !raw.isEmpty, !autoJumped {
                autoJumped = true
                let target: GlobalVocabEntry?
                if raw == "1" {
                    target = entries.first
                } else {
                    target = entries.first {
                        $0.word.localizedCaseInsensitiveContains(raw)
                            || $0.videoTitle.localizedCaseInsensitiveContains(raw)
                    }
                }
                if let target {
                    try? await Task.sleep(nanoseconds: 800_000_000)
                    jump(to: target)
                }
            }
        }
        .onChange(of: showReview) { _, showing in
            if !showing { refresh() }
        }
        .sheet(item: $selected, onDismiss: { refresh() }) { entry in
            WordMeaningSheet(entry: legacyEntry(entry), videoPath: entry.videoPath)
        }
        .sheet(isPresented: $showReview) {
            ReviewView(entries: reviewEntries)
        }
        .alert("打不开这个视频", isPresented: Binding(
            get: { alertMessage != nil },
            set: { if !$0 { alertMessage = nil } }
        )) {
            Button("知道了", role: .cancel) { alertMessage = nil }
        } message: {
            Text(alertMessage ?? "")
        }
    }

    // MARK: - 区块

    private var header: some View {
        HStack(alignment: .bottom, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("词汇")
                    .font(.system(size: 30, weight: .heavy, design: .rounded))
                    .foregroundStyle(Palette.ink)
                Text("共 \(stats.total) 词 · 已掌握 \(stats.mastered) · 今日待复习 \(stats.due)")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Palette.muted)
            }
            Spacer()
            Button {
                startReview()
            } label: {
                Label("开始复习", systemImage: "rectangle.stack.badge.play")
                    .font(.system(size: 14, weight: .semibold))
            }
            .buttonStyle(.borderedProminent)
            .tint(Palette.coral)
            .disabled(entries.isEmpty)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            BrandMark(size: 58)
            Image(systemName: "text.book.closed")
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(Palette.amber)
            Text("还没有词汇")
                .font(.system(size: 22, weight: .heavy, design: .rounded))
                .foregroundStyle(Palette.ink)
            Text("播放带字幕的视频后，词汇会自动进入这里；之后可以点每条的播放按钮直接跳到那句。")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Palette.muted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 460)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Palette.muted)
            TextField("搜索词汇 / 视频", text: $query)
                .font(.system(size: 14))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Palette.muted)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 42)
        .background(Color.white.opacity(0.8), in: Capsule())
        .overlay(Capsule().stroke(Palette.border, lineWidth: 1))
    }

    private var sortMenu: some View {
        Menu {
            ForEach(VocabSort.allCases) { mode in
                Button {
                    sortMode = mode
                } label: {
                    if mode == sortMode {
                        Label(mode.title, systemImage: "checkmark")
                    } else {
                        Text(mode.title)
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: sortMode.icon).font(.system(size: 12, weight: .semibold))
                Text(sortMode.title).font(.system(size: 13, weight: .semibold))
                Image(systemName: "chevron.down").font(.caption2)
            }
            .foregroundStyle(Palette.inkSoft)
            .padding(.horizontal, 14)
            .frame(height: 42)
            .background(Color.white.opacity(0.8), in: Capsule())
            .overlay(Capsule().stroke(Palette.border, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("词汇排序方式")
    }

    private func row(_ entry: GlobalVocabEntry) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Button {
                selected = entry
            } label: {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        Text(entry.word)
                            .font(.system(size: 17, weight: .heavy, design: .rounded))
                            .foregroundStyle(Palette.ink)
                        Text("\(entry.count) 次")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(Palette.tealDeep)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Palette.tealSoft, in: Capsule())
                        Spacer(minLength: 6)
                        Text(entry.videoTitle)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Palette.muted)
                            .lineLimit(1)
                        Text(formatTime(entry.time))
                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                            .foregroundStyle(Palette.muted)
                    }
                    Text(entry.sentence)
                        .font(.system(size: 14, design: .serif))
                        .foregroundStyle(Palette.inkSoft)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    if let cn = entry.sentenceCN, !cn.isEmpty {
                        Text(cn)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Palette.muted)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)

            Button {
                jump(to: entry)
            } label: {
                Group {
                    if jumpingEntryID == entry.id {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "play.circle.fill")
                            .font(.system(size: 26, weight: .semibold))
                            .foregroundStyle(Palette.coral)
                    }
                }
                .frame(width: 40, height: 40)
            }
            .buttonStyle(.plain)
            .disabled(jumpingEntryID != nil)
            .accessibilityLabel("跳到这句开头播放")
            .help("跳到这句开头播放")
        }
        .padding(12)
        .cardSurface(cornerRadius: 16)
    }

    // MARK: - 数据与动作

    private func refresh() {
        entries = VocabularyStore.shared.allWords()
        stats = VocabularyStore.shared.reviewStats()
    }

    private func startReview() {
        reviewEntries = VocabularyStore.shared.reviewQueue()
        showReview = true
    }

    /// 跳到视频里这句的开头播放；NAS 不可用时只提示、不打开播放器。
    private func jump(to entry: GlobalVocabEntry) {
        guard jumpingEntryID == nil else { return }
        jumpingEntryID = entry.id
        Diagnostics.log("vocab jump word=\(entry.word) video=\(entry.videoTitle) time=\(String(format: "%.2f", entry.time))")
        Task { @MainActor in
            defer { jumpingEntryID = nil }
            if !network.hasPath {
                try? await Task.sleep(nanoseconds: 350_000_000)
            }
            if !PlaybackLauncher.isLocalPath(entry.videoPath), !network.isConnected {
                Diagnostics.log("vocab jump blocked: nas offline")
                alertMessage = "现在连不上 NAS。请确认 WiFi 或虚拟局域网后再试。"
                return
            }
            launcher.clearError()
            await launcher.open(vocabEntry: entry, settings: settings)
            if let error = launcher.error {
                Diagnostics.log("vocab jump failed word=\(entry.word) error=\(error)")
                alertMessage = error
                launcher.clearError()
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
