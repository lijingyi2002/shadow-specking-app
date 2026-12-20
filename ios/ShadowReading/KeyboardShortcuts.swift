import SwiftUI
import UIKit

/// 动态快捷键：按设置里的动作 → 按键列表生成 UIKeyCommand。
struct KeyboardShortcuts: UIViewControllerRepresentable {
    let bindings: [ShortcutAction: String]
    let handlers: [ShortcutAction: () -> Void]
    let onRecordDown: (() -> Void)?
    let onRecordUp: (() -> Void)?
    let isActive: Bool

    init(
        bindings: [ShortcutAction: String],
        handlers: [ShortcutAction: () -> Void],
        onRecordDown: (() -> Void)? = nil,
        onRecordUp: (() -> Void)? = nil,
        isActive: Bool = true
    ) {
        self.bindings = bindings
        self.handlers = handlers
        self.onRecordDown = onRecordDown
        self.onRecordUp = onRecordUp
        self.isActive = isActive
    }

    func makeUIViewController(context: Context) -> KeyboardCommandController {
        let controller = KeyboardCommandController()
        controller.apply(bindings: bindings, handlers: handlers, isActive: isActive)
        controller.onRecordDown = onRecordDown
        controller.onRecordUp = onRecordUp
        return controller
    }

    func updateUIViewController(_ uiViewController: KeyboardCommandController, context: Context) {
        uiViewController.apply(bindings: bindings, handlers: handlers, isActive: isActive)
        uiViewController.onRecordDown = onRecordDown
        uiViewController.onRecordUp = onRecordUp
    }
}

final class KeyboardCommandController: UIViewController {
    private var bindings: [ShortcutAction: String] = [:]
    private var handlers: [ShortcutAction: () -> Void] = [:]
    var onRecordDown: (() -> Void)?
    var onRecordUp: (() -> Void)?
    private var isActive = true

    override var canBecomeFirstResponder: Bool { true }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if isActive, presses.contains(where: isQKey) {
            onRecordDown?()
            return
        }
        super.pressesBegan(presses, with: event)
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if isActive, presses.contains(where: isQKey) {
            onRecordUp?()
            return
        }
        super.pressesEnded(presses, with: event)
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if isActive, presses.contains(where: isQKey) {
            onRecordUp?()
            return
        }
        super.pressesCancelled(presses, with: event)
    }

    private func isQKey(_ press: UIPress) -> Bool {
        guard let key = press.key else { return false }
        return key.charactersIgnoringModifiers.lowercased() == "q"
    }

    /// 词汇页的搜索框等文本输入成为第一响应者时，不要把焦点抢回来。
    private var isTextInputFirstResponder: Bool {
        guard let root = view.window else { return false }
        return Self.firstTextInput(in: root) != nil
    }

    private static func firstTextInput(in view: UIView) -> UIView? {
        if view.isFirstResponder {
            return view is UITextInput ? view : nil
        }
        for subview in view.subviews {
            if let found = firstTextInput(in: subview) { return found }
        }
        return nil
    }

    func apply(bindings: [ShortcutAction: String], handlers: [ShortcutAction: () -> Void], isActive: Bool) {
        self.bindings = bindings
        self.handlers = handlers
        self.isActive = isActive
        reloadInputViews()
        if isActive {
            if view.window != nil, !isFirstResponder, !isTextInputFirstResponder {
                becomeFirstResponder()
            }
        } else if isFirstResponder {
            resignFirstResponder()
        }
    }

    override var keyCommands: [UIKeyCommand]? {
        guard isActive else { return nil }
        var commands: [UIKeyCommand] = []
        for action in ShortcutAction.allCases {
            let keys = (bindings[action] ?? "").split(separator: ",")
            for rawKey in keys {
                if let command = makeCommand(action: action, rawKey: String(rawKey)) {
                    commands.append(command)
                }
            }
        }
        return commands.isEmpty ? nil : commands
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        becomeFirstResponder()
    }

    private func makeCommand(action: ShortcutAction, rawKey: String) -> UIKeyCommand? {
        var key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty else { return nil }
        var flags: UIKeyModifierFlags = []
        if key.hasPrefix("shift+") {
            flags.insert(.shift)
            key = String(key.dropFirst("shift+".count))
        }
        if key.hasPrefix("ctrl+") || key.hasPrefix("control+") {
            flags.insert(.control)
            key = String(key.split(separator: "+", maxSplits: 1).last ?? "")
        }
        let input: String
        switch key {
        case "space": input = " "
        case "left", "arrowleft": input = UIKeyCommand.inputLeftArrow
        case "right", "arrowright": input = UIKeyCommand.inputRightArrow
        case "up", "arrowup": input = UIKeyCommand.inputUpArrow
        case "down", "arrowdown": input = UIKeyCommand.inputDownArrow
        case "return", "enter": input = "\r"
        case "escape", "esc": input = UIKeyCommand.inputEscape
        case "tab": input = "\t"
        case "backspace", "delete": input = "\u{8}"
        default:
            guard key.count == 1 else { return nil }
            input = key
        }
        let command = UIKeyCommand(
            title: action.title,
            image: nil,
            action: #selector(dispatch(_:)),
            input: input,
            modifierFlags: flags,
            propertyList: action.rawValue
        )
        command.wantsPriorityOverSystemBehavior = true
        return command
    }

    @objc private func dispatch(_ sender: UIKeyCommand) {
        guard let raw = sender.propertyList as? String,
              let action = ShortcutAction(rawValue: raw) else { return }
        handlers[action]?()
    }
}
