import SwiftUI
import MobileVLCKit
import UIKit

struct VLCPlayerView: UIViewRepresentable {
    let player: VLCMediaPlayer

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .black
        player.drawable = view
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        player.drawable = uiView
    }

    static func dismantleUIView(_ uiView: UIView, coordinator: ()) {
        // 播放器由 ViewModel 持有，这里不强行清空，避免切换时闪黑。
    }
}
