import Foundation
import SwiftUI

enum ShortcutAction: String, CaseIterable, Identifiable {
    case playPause
    case previousSentence
    case nextSentence
    case repeatSentence
    case autoPause
    case toggleEnglish
    case toggleChinese
    case toggleBoth
    case nextPlaybackRate
    case subtitleDelayMinus
    case subtitleDelayPlus
    case cycleLearningSubtitle

    var id: String { rawValue }

    var title: String {
        switch self {
        case .playPause: return "播放 / 暂停"
        case .previousSentence: return "上一句"
        case .nextSentence: return "下一句"
        case .repeatSentence: return "重播当前句"
        case .autoPause: return "切换自动暂停"
        case .toggleEnglish: return "显示/隐藏英文"
        case .toggleChinese: return "显示/隐藏中文"
        case .toggleBoth: return "同时显示/隐藏中英"
        case .nextPlaybackRate: return "切换倍速"
        case .subtitleDelayMinus: return "字幕提前 0.2s"
        case .subtitleDelayPlus: return "字幕延后 0.2s"
        case .cycleLearningSubtitle: return "开始学习 / 切换字幕渐隐"
        }
    }

    var defaultKeys: String {
        switch self {
        case .playPause: return "space,up,w"
        case .previousSentence: return "left,a"
        case .nextSentence: return "right,d"
        case .repeatSentence: return "down,s"
        case .autoPause: return "u"
        case .toggleEnglish: return "e"
        case .toggleChinese: return "c"
        case .toggleBoth: return "b"
        case .nextPlaybackRate: return "p"
        case .subtitleDelayMinus: return "z"
        case .subtitleDelayPlus: return "x"
        case .cycleLearningSubtitle: return "l"
        }
    }
}

@MainActor
final class ShortcutSettings: ObservableObject {
    static let shared = ShortcutSettings()

    @Published var bindings: [ShortcutAction: String] {
        didSet { save() }
    }

    private let defaults = UserDefaults.standard

    private init() {
        var loaded: [ShortcutAction: String] = [:]
        for action in ShortcutAction.allCases {
            loaded[action] = defaults.string(forKey: "shortcut.\(action.rawValue)") ?? action.defaultKeys
        }
        bindings = loaded
    }

    func resetToDashPlayerDefaults() {
        bindings = Dictionary(uniqueKeysWithValues: ShortcutAction.allCases.map { ($0, $0.defaultKeys) })
    }

    func keys(for action: ShortcutAction) -> [String] {
        (bindings[action] ?? "").split(separator: ",").map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }.filter { !$0.isEmpty }
    }

    private func save() {
        for (action, value) in bindings {
            defaults.set(value, forKey: "shortcut.\(action.rawValue)")
        }
    }
}
