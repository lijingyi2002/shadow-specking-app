import SwiftUI

/// 收藏句子列表：点句子跳转到对应视频并从句首开始播放。
struct FavoritesView: View {
    @ObservedObject var settings: SettingsStore
    @ObservedObject private var favorites = FavoriteSentenceStore.shared
    @Environment(\.dismiss) private var dismiss
    @StateObject private var launcher = PlaybackLauncher()

    var body: some View {
        NavigationStack {
            ZStack {
                SoftBackground()
                if favorites.items.isEmpty {
                    emptyState
                } else {
                    ScrollView(showsIndicators: false) {
                        LazyVStack(spacing: 12) {
                            ForEach(favorites.items) { favorite in
                                favoriteRow(favorite)
                            }
                        }
                        .padding(.horizontal, 24)
                        .padding(.vertical, 18)
                    }
                }
            }
            .navigationTitle("收藏句子")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .fullScreenCover(item: $launcher.selected) { item in
                if item.needsVLC {
                    VLCPlayerScreen(item: item, settings: settings, client: launcher.client)
                } else {
                    PlayerScreen(item: item, client: launcher.client, settings: settings)
                }
            }
            .alert("打不开这个视频", isPresented: Binding(
                get: { launcher.error != nil },
                set: { if !$0 { launcher.clearError() } }
            )) {
                Button("知道了", role: .cancel) { launcher.clearError() }
            } message: {
                Text(launcher.error ?? "")
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            BrandMark(size: 58)
            Image(systemName: "star")
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(Palette.amber)
            Text("还没有收藏句子")
                .font(.system(size: 22, weight: .heavy, design: .rounded))
                .foregroundStyle(Palette.ink)
            Text("在播放页点句子旁的星标，就能收藏这句；点收藏的句子会跳到对应视频开始播放。")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Palette.muted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
        }
        .padding(30)
    }

    private func favoriteRow(_ favorite: FavoriteSentence) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Button {
                Task { await launcher.open(favorite, settings: settings) }
            } label: {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 9) {
                        Image(systemName: "star.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Palette.amber)
                            .padding(.top, 2)
                        Text(favorite.en)
                            .font(.system(size: 15, weight: .medium, design: .serif))
                            .foregroundStyle(Palette.ink)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                    }
                    if let cn = favorite.cn, !cn.isEmpty {
                        Text(cn)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Palette.muted)
                            .multilineTextAlignment(.leading)
                    }
                    HStack(spacing: 6) {
                        Text(favorite.meta)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Palette.muted)
                            .lineLimit(1)
                        Spacer()
                        Text("从这句开始播放")
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundStyle(Palette.coralDeep)
                        Image(systemName: "play.circle.fill")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(Palette.coral)
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .cardSurface(cornerRadius: 18)
            }
            .buttonStyle(PressableCardStyle())

            Button {
                favorites.remove(favorite)
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.muted)
                    .frame(width: 34, height: 34)
                    .background(Color.white.opacity(0.8), in: Circle())
                    .overlay(Circle().stroke(Palette.border, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .padding(.top, 6)
            .help("删除收藏")
        }
    }
}
