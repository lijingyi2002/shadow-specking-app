import SwiftUI

/// 节目列表页（顶栏「节目」/「全部节目」进入）：全部节目网格；点节目进入节目页选季/选集。
struct ShowsPage: View {
    let shows: [ShowSummary]
    let recents: [RecentItem]
    @AppStorage("home.displayName") private var displayName = "Eason"

    var onHome: () -> Void
    var onShows: () -> Void
    var onLocal: () -> Void
    var onVocab: () -> Void
    var onSearch: () -> Void
    var onParent: () -> Void
    var onShow: (ShowSummary) -> Void

    var body: some View {
        ZStack {
            SoftBackground()
            VStack(spacing: 0) {
                BrandTopBar(
                    active: .shows,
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
                        VStack(alignment: .leading, spacing: 4) {
                            Text("节目")
                                .font(.system(size: 30, weight: .heavy, design: .rounded))
                                .foregroundStyle(Palette.ink)
                            Text("选一个节目，再选集开始练习")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(Palette.muted)
                        }
                        if shows.isEmpty {
                            emptyState
                        } else {
                            let columns = [GridItem(.adaptive(minimum: 230), spacing: 14)]
                            LazyVGrid(columns: columns, spacing: 14) {
                                ForEach(shows) { show in
                                    Button {
                                        Diagnostics.log("shows page open show title=\(show.title) path=\(show.path)")
                                        onShow(show)
                                    } label: {
                                        card(show)
                                    }
                                    .buttonStyle(PressableCardStyle())
                                }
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
            guard let raw = ProcessInfo.processInfo.environment["SMR_DEBUG_SHOW_OPEN"], !raw.isEmpty else { return }
            guard let show = shows.first(where: { $0.title.localizedCaseInsensitiveContains(raw) }) else {
                Diagnostics.log("shows auto open: no match for \(raw)")
                return
            }
            Diagnostics.log("shows auto open \(show.title)")
            try? await Task.sleep(nanoseconds: 600_000_000)
            onShow(show)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            BrandMark(size: 58)
            Image(systemName: "rectangle.stack")
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(Palette.amber)
            Text("还没有节目")
                .font(.system(size: 22, weight: .heavy, design: .rounded))
                .foregroundStyle(Palette.ink)
            Text("回到首页重新加载，或检查一下 NAS 连接。")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Palette.muted)
            Button("回首页") { onHome() }
                .buttonStyle(.borderedProminent)
                .tint(Palette.coral)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
    }

    private func practicedCount(for show: ShowSummary) -> Int {
        Set(recents.filter {
            $0.record.mediaID.hasPrefix(show.path + "/") || $0.record.mediaID == show.path
        }.map { $0.record.mediaID }).count
    }

    private func card(_ show: ShowSummary) -> some View {
        let practiced = practicedCount(for: show)
        return VStack(alignment: .leading, spacing: 0) {
            RemoteThumbnail(path: show.coverThumbPath, seed: show.title)
                .frame(height: 96)
                .frame(maxWidth: .infinity)
                .clipped()
                .overlay(alignment: .bottom) {
                    LinearGradient(colors: [.clear, Color(hex: 0x14141C).opacity(0.28)], startPoint: .top, endPoint: .bottom)
                }
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(show.title)
                        .font(.system(size: 15, weight: .heavy, design: .rounded))
                        .foregroundStyle(Palette.ink)
                        .lineLimit(1)
                    Text(show.meta)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Palette.muted)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                InfoBadge(
                    text: practiced > 0 ? "已练 \(practiced)" : "\(show.episodeCount) 集",
                    color: practiced > 0 ? Palette.tealDeep : Color(hex: 0x6B6472),
                    background: practiced > 0 ? Palette.tealSoft : Color(hex: 0xF7F0E6)
                )
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
        }
        .cardSurface(cornerRadius: 18)
    }
}
