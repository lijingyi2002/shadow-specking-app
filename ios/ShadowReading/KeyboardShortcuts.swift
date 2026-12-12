import SwiftUI
import UIKit

/// 用 UIKeyCommand 接管空格/左右方向键，避免空格被当前聚焦的按钮/系统控件抢走。
struct KeyboardShortcuts: UIViewControllerRepresentable {
    let onReplay: () -> Void
    let onPrevious: () -> Void
    let onNext: () -> Void

    func makeUIViewController(context: Context) -> KeyboardCommandController {
        let controller = KeyboardCommandController()
        controller.onReplay = onReplay
        controller.onPrevious = onPrevious
        controller.onNext = onNext
        return controller
    }

    func updateUIViewController(_ uiViewController: KeyboardCommandController, context: Context) {
        uiViewController.onReplay = onReplay
        uiViewController.onPrevious = onPrevious
        uiViewController.onNext = onNext
    }
}

final class KeyboardCommandController: UIViewController {
    var onReplay: (() -> Void)?
    var onPrevious: (() -> Void)?
    var onNext: (() -> Void)?

    override var canBecomeFirstResponder: Bool { true }

    override var keyCommands: [UIKeyCommand]? {
        let replay = UIKeyCommand(
            input: " ",
            modifierFlags: [],
            action: #selector(handleReplay),
            discoverabilityTitle: "重播当前句"
        )
        replay.wantsPriorityOverSystemBehavior = true
        let previous = UIKeyCommand(
            input: UIKeyCommand.inputLeftArrow,
            modifierFlags: [],
            action: #selector(handlePrevious),
            discoverabilityTitle: "上一句"
        )
        previous.wantsPriorityOverSystemBehavior = true
        let next = UIKeyCommand(
            input: UIKeyCommand.inputRightArrow,
            modifierFlags: [],
            action: #selector(handleNext),
            discoverabilityTitle: "下一句"
        )
        next.wantsPriorityOverSystemBehavior = true
        return [replay, previous, next]
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        becomeFirstResponder()
    }

    @objc private func handleReplay() { onReplay?() }
    @objc private func handlePrevious() { onPrevious?() }
    @objc private func handleNext() { onNext?() }
}
