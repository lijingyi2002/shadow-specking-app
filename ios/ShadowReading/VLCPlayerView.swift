import SwiftUI
import UIKit
import VLCKit

/// VLCKit 的视频输出视图。
///
/// 本地 MP4/MKV 起播很快：如果 `play()` 早于 drawable 进入 window 并完成首次布局，
/// VLC 会把视频输出初始化成黑帧，直到下一次 Seek 才恢复。这里等 UIView 真正
/// 进入 window 且拿到非零 bounds 后，再回调 `onReady` 启动播放。
final class VLCPlayerContainerView: UIView {
    var onReady: (() -> Void)?
    private var notified = false

    override func didMoveToWindow() {
        super.didMoveToWindow()
        notifyIfReady()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        notifyIfReady()
    }

    private func notifyIfReady() {
        guard !notified, window != nil, bounds.width > 1, bounds.height > 1 else { return }
        notified = true
        DispatchQueue.main.async { [weak self] in
            self?.onReady?()
        }
    }
}

struct VLCPlayerView: UIViewRepresentable {
    let player: VLCMediaPlayer
    var onReady: (() -> Void)? = nil

    func makeUIView(context: Context) -> VLCPlayerContainerView {
        Diagnostics.log("VLCPlayerView makeUIView")
        let view = VLCPlayerContainerView()
        view.backgroundColor = .black
        player.drawable = view
        view.onReady = { [weak player] in
            guard let player else { return }
            Diagnostics.log("VLCPlayerView ready")
            player.drawable = view
            onReady?()
        }
        return view
    }

    func updateUIView(_ uiView: VLCPlayerContainerView, context: Context) {
        player.drawable = uiView
    }

    static func dismantleUIView(_ uiView: VLCPlayerContainerView, coordinator: ()) {
        // 播放器由 ViewModel 持有，这里不强行清空，避免切换时闪黑。
    }
}
