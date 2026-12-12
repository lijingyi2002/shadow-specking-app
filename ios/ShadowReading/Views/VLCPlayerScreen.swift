import SwiftUI
import MobileVLCKit

@MainActor
final class VLCPlayerViewModel: NSObject, ObservableObject, VLCMediaPlayerDelegate {
    let item: PlaybackItem
    let player = VLCMediaPlayer()

    @Published var currentTime: Double = 0
    @Published var duration: Double = 0
    @Published var isPlaying = false
    @Published var rate: Float = 1.0
    @Published var resumedFrom: Double?
    @Published var subtitlesVisible = true
    @Published var error: String?

    private let history = PlaybackHistoryStore.shared
    private var lastSave: Double = 0
    private var lastSubtitleIndex: Int32 = -1
    private var restored = false

    init(item: PlaybackItem) {
        self.item = item
        super.init()
        let saved = UserDefaults.standard.double(forKey: "playback.rate")
        rate = saved > 0 ? Float(saved) : 1.0
        let media = VLCMedia(url: item.streamURL)
        media.addOption(":network-caching=1500")
        player.media = media
        player.delegate = self
        if let record = history.record(for: item.videoPath), record.position > 5 {
            resumedFrom = record.position
        }
        player.play()
        player.rate = rate
        // VLC 解析出时长后再恢复位置。
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            self?.restorePositionIfNeeded()
        }
    }

    func stop() {
        saveHistory(force: true)
        player.stop()
        player.drawable = nil
    }

    func togglePlay() {
        if player.isPlaying {
            player.pause()
        } else {
            player.play()
            player.rate = rate
        }
    }

    func seek(to seconds: Double) {
        player.time = VLCTime(int: Int32(max(0, seconds) * 1000))
    }

    func setRate(_ value: Float) {
        rate = value
        UserDefaults.standard.set(Double(value), forKey: "playback.rate")
        player.rate = value
    }

    func toggleSubtitles() {
        if subtitlesVisible {
            let current = player.currentVideoSubTitleIndex
            if current >= 0 { lastSubtitleIndex = current }
            player.currentVideoSubTitleIndex = -1
            subtitlesVisible = false
        } else {
            var target = lastSubtitleIndex
            if target < 0 {
                let indexes = (player.videoSubTitlesIndexes as? [NSNumber])?.map { $0.int32Value } ?? []
                target = indexes.first(where: { $0 >= 0 }) ?? 0
            }
            player.currentVideoSubTitleIndex = target
            subtitlesVisible = true
        }
    }

    func restart() {
        resumedFrom = nil
        seek(to: 0)
        player.play()
        player.rate = rate
    }

    func mediaPlayerTimeChanged(_ aNotification: Notification) {
        let milliseconds = player.time.value?.doubleValue ?? 0
        currentTime = milliseconds / 1000
        if let length = player.media?.length.value?.doubleValue, length > 0 {
            duration = length / 1000
        }
        saveHistory()
    }

    func mediaPlayerStateChanged(_ aNotification: Notification) {
        isPlaying = player.isPlaying
        if player.state == .error {
            error = "VLC 播放失败（MKV/编码可能不受支持）"
        }
        if !restored, player.state == .playing {
            restorePositionIfNeeded()
        }
    }

    private func restorePositionIfNeeded() {
        guard !restored else { return }
        restored = true
        guard let position = resumedFrom, position > 1 else { return }
        player.time = VLCTime(int: Int32(position * 1000))
    }

    private func saveHistory(force: Bool = false) {
        guard currentTime > 2, duration > 0 else { return }
        if !force, currentTime - lastSave < 5 { return }
        lastSave = currentTime
        history.save(
            mediaID: item.videoPath,
            title: item.title,
            path: item.videoPath,
            isLocal: item.streamURL.isFileURL,
            position: currentTime,
            duration: duration
        )
    }
}

struct VLCPlayerScreen: View {
    @StateObject private var model: VLCPlayerViewModel
    @ObservedObject var settings: SettingsStore
    @Environment(\.dismiss) private var dismiss

    init(item: PlaybackItem, settings: SettingsStore) {
        _model = StateObject(wrappedValue: VLCPlayerViewModel(item: item))
        self.settings = settings
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            ZStack(alignment: .bottom) {
                Color.black
                VLCPlayerView(player: model.player)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                if let resumed = model.resumedFrom {
                    HStack(spacing: 10) {
                        Label("已从 \(formatTime(resumed)) 继续", systemImage: "clock.arrow.circlepath")
                        Button("从头播放") { model.restart() }
                    }
                    .font(.caption)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.black.opacity(0.65), in: Capsule())
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .padding(.top, 12)
                }

                controls
            }
        }
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .statusBarHidden()
        .onDisappear { model.stop() }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Button {
                dismiss()
            } label: {
                Label("返回", systemImage: "chevron.left")
                    .labelStyle(.iconOnly)
                    .font(.title3)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(model.item.title).font(.headline).lineLimit(1)
                HStack(spacing: 8) {
                    Text("VLC · MKV/HEVC")
                    Text("·")
                    Text(String(format: "%.1fs", model.currentTime))
                    if let error = model.error {
                        Text(error).foregroundStyle(.orange)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                model.toggleSubtitles()
            } label: {
                Image(systemName: model.subtitlesVisible ? "eye" : "eye.slash")
            }
            .help("一键关字幕")
            Menu {
                ForEach([0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0], id: \.self) { value in
                    Button {
                        model.setRate(Float(value))
                    } label: {
                        if abs(model.rate - Float(value)) < 0.01 {
                            Label(rateLabel(Double(value)), systemImage: "checkmark")
                        } else {
                            Text(rateLabel(Double(value)))
                        }
                    }
                }
            } label: {
                Text(rateLabel(Double(model.rate))).font(.caption.monospacedDigit())
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial)
    }

    private var controls: some View {
        VStack {
            Spacer()
            HStack(spacing: 12) {
                Button {
                    model.togglePlay()
                } label: {
                    Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                        .font(.title3)
                        .frame(width: 34, height: 34)
                        .background(.black.opacity(0.55), in: Circle())
                }
                Text(formatTime(model.currentTime))
                    .font(.caption.monospacedDigit())
                    .frame(width: 46)
                Slider(
                    value: Binding(
                        get: { min(model.currentTime, max(model.duration, 1)) },
                        set: { model.seek(to: $0) }
                    ),
                    in: 0...max(model.duration, 1)
                )
                .tint(.orange)
                Text(formatTime(model.duration))
                    .font(.caption.monospacedDigit())
                    .frame(width: 46)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .top, endPoint: .bottom))
        }
    }

    private func formatTime(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds)
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    private func rateLabel(_ rate: Double) -> String {
        if abs(rate - 1.0) < 0.01 { return "1×" }
        return String(format: "%.2g×", rate)
    }
}
