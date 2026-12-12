import Foundation

/// 一行字幕。Phase 0 先用 Swift 解析；0B 会把它移到 KMP 共享核心。
struct SubtitleLine: Identifiable, Equatable {
    let id: Int
    let start: Double
    let end: Double
    let en: String
    let cn: String?
}

enum SRTParser {
    /// 解析 SRT，支持「一行英文一行中文」以及同行中英混排。
    static func parse(_ text: String) -> [SubtitleLine] {
        let normalized = text
            .replacingOccurrences(of: "\u{FEFF}", with: "")
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let blocks = normalized.components(separatedBy: "\n\n")
        var result: [SubtitleLine] = []
        for block in blocks {
            let lines = block.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            guard let timingIndex = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
            let timingParts = lines[timingIndex].components(separatedBy: "-->")
            guard timingParts.count == 2,
                  let start = time(from: timingParts[0]),
                  let end = time(from: timingParts[1].trimmingCharacters(in: .whitespaces)) else { continue }
            let body = Array(lines[(timingIndex + 1)...])
            let bilingual = splitBilingual(body)
            guard !bilingual.en.isEmpty || !bilingual.cn.isEmpty else { continue }
            result.append(SubtitleLine(
                id: result.count,
                start: start,
                end: max(start, end),
                en: bilingual.en,
                cn: bilingual.cn.isEmpty ? nil : bilingual.cn
            ))
        }
        return result.sorted { $0.start < $1.start }.enumerated().map { index, line in
            SubtitleLine(id: index, start: line.start, end: line.end, en: line.en, cn: line.cn)
        }
    }

    static func time(from raw: String) -> Double? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = trimmed.replacingOccurrences(of: ",", with: ".")
        let parts = normalized.components(separatedBy: ":")
        guard parts.count == 2 || parts.count == 3 else { return nil }
        var hours = 0.0
        var minutes = 0.0
        var seconds = 0.0
        if parts.count == 3 {
            guard let h = Double(parts[0]), let m = Double(parts[1]), let s = Double(parts[2]) else { return nil }
            hours = h; minutes = m; seconds = s
        } else {
            guard let m = Double(parts[0]), let s = Double(parts[1]) else { return nil }
            minutes = m; seconds = s
        }
        guard minutes < 60, seconds < 60 else { return nil }
        return hours * 3600 + minutes * 60 + seconds
    }

    private static func splitBilingual(_ lines: [String]) -> (en: String, cn: String) {
        var enParts: [String] = []
        var cnParts: [String] = []
        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            let hasCJK = line.unicodeScalars.contains(where: isCJK)
            let hasLatin = line.unicodeScalars.contains(where: isLatin)
            if hasCJK && hasLatin {
                if let firstCJK = line.unicodeScalars.firstIndex(where: isCJK) {
                    let latinPart = String(line[..<firstCJK]).trimmingCharacters(in: .whitespaces.union(.punctuationCharacters))
                    let cjkPart = String(line[firstCJK...]).trimmingCharacters(in: .whitespaces.union(.punctuationCharacters))
                    if !latinPart.isEmpty { enParts.append(latinPart) }
                    if !cjkPart.isEmpty { cnParts.append(cjkPart) }
                }
            } else if hasCJK {
                cnParts.append(line)
            } else if hasLatin {
                enParts.append(line)
            }
        }
        return (enParts.joined(separator: " "),
                cnParts.joined(separator: " "))
    }

    private static func isCJK(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF:
            return true
        default:
            return false
        }
    }

    private static func isLatin(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x41...0x5A, 0x61...0x7A:
            return true
        default:
            return false
        }
    }
}
