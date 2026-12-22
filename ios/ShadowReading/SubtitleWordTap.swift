import Foundation
import SwiftUI

struct SubtitleWordLookup: Identifiable, Hashable {
    let id = UUID()
    let word: String
    let sentence: String
    let sentenceCN: String?
    let videoPath: String
}

/// 大字幕按单词切开，每个英文单词保留原样显示但带自定义链接；
/// 点击后由 PlayerScreen 的 OpenURLAction 弹出词义卡。
enum SubtitleWordTap {
    static let scheme = "smrword"
    private static let wordPattern = try! NSRegularExpression(
        pattern: "[A-Za-z]+(?:['’\\-][A-Za-z]+)*"
    )

    static func attributedText(_ text: String) -> AttributedString {
        let ns = text as NSString
        var result = AttributedString()
        var cursor = 0
        for match in wordPattern.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            if match.range.location > cursor {
                result.append(AttributedString(ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))))
            }
            let visible = ns.substring(with: match.range)
            let lookup = normalize(visible)
            var run = AttributedString(visible)
            if !lookup.isEmpty, let url = lookupURL(for: lookup) {
                run.link = url
                run.foregroundColor = .white
            }
            result.append(run)
            cursor = match.range.location + match.range.length
        }
        if cursor < ns.length {
            result.append(AttributedString(ns.substring(from: cursor)))
        }
        // 只在单词 run 上设了白色；标点/括号等非单词片段没有颜色会继承浅色模式的黑色，
        // 在深色视频上看不见。整段统一设置前景色。
        result.foregroundColor = .white
        return result
    }

    static func normalize(_ token: String) -> String {
        token
            .replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "‘", with: "'")
            .lowercased()
            .trimmingCharacters(in: CharacterSet(charactersIn: "'-"))
    }

    static func lookupURL(for word: String) -> URL? {
        var components = URLComponents()
        components.scheme = scheme
        components.host = "lookup"
        components.queryItems = [URLQueryItem(name: "word", value: word)]
        return components.url
    }

    static func word(from url: URL) -> String? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme == scheme,
              components.host == "lookup" else { return nil }
        return components.queryItems?.first(where: { $0.name == "word" })?.value
    }
}
