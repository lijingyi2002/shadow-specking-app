import SwiftUI

extension Color {
    init(hex: UInt, alpha: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: alpha
        )
    }
}

enum Palette {
    static let bg = Color(hex: 0xFFF8EE)
    static let ink = Color(hex: 0x2B2D42)
    static let inkSoft = Color(hex: 0x5F5B68)
    static let muted = Color(hex: 0x8A8290)
    static let coral = Color(hex: 0xFF7A59)
    static let coralDeep = Color(hex: 0xF2613F)
    static let coralSoft = Color(hex: 0xFFE3D4)
    static let teal = Color(hex: 0x2FB7A8)
    static let tealDeep = Color(hex: 0x1F8E82)
    static let tealSoft = Color(hex: 0xDFF5F0)
    static let amber = Color(hex: 0xFFC857)
    static let amberSoft = Color(hex: 0xFFF1D7)
    static let card = Color.white
    static let border = Color(hex: 0xF1E6D8)
    static let dark = Color(hex: 0x1C1D26)
    static let shadow = Color(hex: 0x503C28)
}

/// 小影的品牌标记：影子 + 播放键。
struct BrandMark: View {
    var size: CGFloat = 38

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.37, style: .continuous)
                .fill(LinearGradient(colors: [Color(hex: 0xFF9B72), Color(hex: 0xF2613F)], startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: size, height: size)
                .shadow(color: Palette.coral.opacity(0.28), radius: size * 0.22, x: 0, y: size * 0.16)
            Circle()
                .fill(Palette.ink.opacity(0.26))
                .frame(width: size * 0.46, height: size * 0.46)
                .offset(x: size * 0.13, y: size * 0.10)
            Circle()
                .fill(Palette.bg)
                .frame(width: size * 0.46, height: size * 0.46)
                .offset(x: -size * 0.06, y: -size * 0.02)
            Image(systemName: "play.fill")
                .font(.system(size: size * 0.24, weight: .bold))
                .foregroundStyle(Palette.ink)
                .offset(x: -size * 0.06, y: -size * 0.02)
        }
    }
}

struct BrandLockup: View {
    var body: some View {
        HStack(spacing: 11) {
            BrandMark(size: 38)
            VStack(alignment: .leading, spacing: 2) {
                Text("小影跟读")
                    .font(.system(size: 21, weight: .heavy, design: .rounded))
                    .foregroundStyle(Palette.ink)
                Text("SHADOW READING")
                    .font(.system(size: 8, weight: .bold))
                    .tracking(1.8)
                    .foregroundStyle(Color(hex: 0xA09385))
            }
        }
    }
}

enum HomeTab {
    case home, shows, local, vocab
}

/// 顶部导航条，首页和节目页共用。
struct BrandTopBar: View {
    let active: HomeTab
    let displayName: String
    var onHome: () -> Void
    var onShows: () -> Void
    var onLocal: () -> Void
    var onVocab: () -> Void
    var onSearch: () -> Void
    var onParent: () -> Void

    private var avatarLetter: String {
        let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        return String(trimmed.first ?? "小").uppercased()
    }

    var body: some View {
        HStack(spacing: 28) {
            Button(action: onHome) {
                BrandLockup()
            }
            .buttonStyle(.plain)

            HStack(spacing: 4) {
                navButton("首页", tab: .home, action: onHome)
                navButton("节目", tab: .shows, action: onShows)
                navButton("本地", tab: .local, action: onLocal)
                navButton("词汇", tab: .vocab, action: onVocab)
            }
            .padding(.leading, 16)

            Spacer(minLength: 12)

            Button(action: onSearch) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Palette.inkSoft)
                    .frame(width: 38, height: 38)
                    .background(Color.white.opacity(0.78), in: Circle())
                    .overlay(Circle().stroke(Palette.border, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("搜索")

            Button(action: onParent) {
                HStack(spacing: 6) {
                    Image(systemName: "shield")
                        .font(.system(size: 12, weight: .semibold))
                    Text("家长")
                        .font(.system(size: 13, weight: .semibold))
                }
                .foregroundStyle(Palette.inkSoft)
                .padding(.horizontal, 14)
                .frame(height: 38)
                .background(Color.white.opacity(0.78), in: Capsule())
                .overlay(Capsule().stroke(Palette.border, lineWidth: 1))
            }
            .buttonStyle(.plain)

            Text(avatarLetter)
                .font(.system(size: 15, weight: .heavy, design: .rounded))
                .foregroundStyle(.white)
                .frame(width: 38, height: 38)
                .background(LinearGradient(colors: [Palette.teal, Palette.tealDeep], startPoint: .topLeading, endPoint: .bottomTrailing), in: Circle())
                .shadow(color: Palette.teal.opacity(0.25), radius: 8, y: 4)
        }
        .padding(.horizontal, 32)
        .frame(height: 64)
    }

    private func navButton(_ title: String, tab: HomeTab, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(active == tab ? Color.white : Color(hex: 0x7A7480))
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(active == tab ? Palette.ink : Color.clear, in: Capsule())
                .shadow(color: active == tab ? Palette.ink.opacity(0.18) : .clear, radius: 6, y: 4)
        }
        .buttonStyle(.plain)
    }
}

struct PressableCardStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.975 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.8), value: configuration.isPressed)
    }
}

extension View {
    func cardSurface(cornerRadius: CGFloat = 20) -> some View {
        self
            .background(Palette.card, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(Palette.border, lineWidth: 1)
            )
            .shadow(color: Palette.shadow.opacity(0.07), radius: 12, x: 0, y: 8)
    }
}

/// 无封面/加载失败时的暖色渐变 fallback。
struct FallbackCover: View {
    var seed: String
    var symbol: String = "play.rectangle.fill"
    var showsSymbol: Bool = true

    private var palette: [Color] {
        let palettes: [[Color]] = [
            [Color(hex: 0xFFB37F), Color(hex: 0xFF7A59)],
            [Color(hex: 0x5FD0C3), Color(hex: 0x1F8E82)],
            [Color(hex: 0xFFD77A), Color(hex: 0xF2A93B)],
            [Color(hex: 0xA99BF5), Color(hex: 0x7362D8)],
            [Color(hex: 0xF59AB5), Color(hex: 0xDB6C8E)],
        ]
        let sum = seed.unicodeScalars.reduce(0) { $0 + Int($1.value) }
        return palettes[abs(sum) % palettes.count]
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                LinearGradient(colors: palette, startPoint: .topLeading, endPoint: .bottomTrailing)
                Circle()
                    .fill(Color.white.opacity(0.14))
                    .frame(width: max(80, geo.size.height * 0.9), height: max(80, geo.size.height * 0.9))
                    .offset(x: geo.size.width * 0.34, y: -geo.size.height * 0.32)
                Circle()
                    .fill(Color.black.opacity(0.06))
                    .frame(width: max(60, geo.size.height * 0.65), height: max(60, geo.size.height * 0.65))
                    .offset(x: -geo.size.width * 0.32, y: geo.size.height * 0.42)
                if showsSymbol {
                    Image(systemName: symbol)
                        .font(.system(size: min(30, max(20, geo.size.height * 0.30)), weight: .semibold))
                        .foregroundStyle(.white.opacity(0.92))
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
        }
        .clipped()
    }
}

struct SoftBackground: View {
    var body: some View {
        ZStack {
            Palette.bg
            Circle()
                .fill(Palette.coralSoft)
                .frame(width: 620, height: 520)
                .blur(radius: 90)
                .offset(x: 360, y: -340)
            Circle()
                .fill(Palette.tealSoft)
                .frame(width: 580, height: 500)
                .blur(radius: 100)
                .offset(x: -370, y: 390)
        }
        .ignoresSafeArea()
    }
}

struct SectionHeader: View {
    let title: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(.system(size: 17, weight: .heavy, design: .rounded))
                .foregroundStyle(Palette.ink)
            Spacer()
            if let actionTitle, let action {
                Button(action: action) {
                    Text(actionTitle)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color(hex: 0xB0694F))
                }
                .buttonStyle(.plain)
            }
        }
    }
}

struct InfoBadge: View {
    let text: String
    var color: Color = Palette.coral
    var background: Color = Palette.coralSoft

    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(background, in: Capsule())
            .fixedSize()
    }
}
