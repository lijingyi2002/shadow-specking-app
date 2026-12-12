import Foundation
import SRTCore

/// KMP 共享字幕解析器的 Swift 适配层。
///
/// Phase 0 用它替换 Swift 本地解析，验证 Kotlin/Native → Swift → SwiftUI 的完整链路。
enum SharedSRT {
    private static let parser = SRTCore.SRTParser()

    static func parse(_ text: String) -> [SubtitleLine] {
        parser.parse(text: text).enumerated().map { index, line in
            SubtitleLine(
                id: index,
                start: line.start,
                end: line.end,
                en: line.en,
                cn: line.cn
            )
        }
    }
}
