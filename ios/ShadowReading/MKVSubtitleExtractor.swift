import Foundation

struct MKVCue {
    let start: Double
    var end: Double?
    let text: String
}

/// 最小 Matroska/EBML 文本字幕提取器（Phase 2）。
///
/// 只处理 S_TEXT/UTF8（以及可当纯文本读的 SRT 轨），不处理 ASS/PGS；
/// 先支持用户这类内嵌 SRT 字幕，后续再补 ASS/图像字幕。
final class MKVSubtitleExtractor {
    private struct TrackInfo {
        let number: Int64
        let type: Int64
        let codec: String
        let isDefault: Bool
    }

    private let data: Data
    private let size: Int
    private var timestampScale: Int64 = 1_000_000
    private var tracks: [TrackInfo] = []
    private var selectedTrack: Int64?
    private var cues: [MKVCue] = []

    init(data: Data) {
        self.data = data
        self.size = data.count
    }

    func extract() -> [MKVCue] {
        var position = 0
        while position < size {
            guard let element = readElement(at: position, limit: size) else { break }
            if element.id == 0x18538067 { // Segment
                parseSegment(payloadStart: element.payloadStart, end: min(element.end, size), unknownSize: element.unknownSize)
            }
            position = element.end > position ? element.end : position + 1
        }
        selectTrack()
        guard selectedTrack != nil else { return [] }
        cues.sort { $0.start < $1.start }
        return fillEnds(cues)
    }

    // MARK: - EBML

    private struct Element {
        let id: UInt64
        let payloadStart: Int
        let size: Int
        let end: Int
        let unknownSize: Bool
    }

    private func readElement(at position: Int, limit: Int) -> Element? {
        guard position < limit, position < size else { return nil }
        guard let (id, idLength) = readID(at: position) else { return nil }
        let sizeOffset = position + idLength
        guard let (rawSize, sizeLength) = readVint(at: sizeOffset) else { return nil }
        let payloadStart = sizeOffset + sizeLength
        let unknown = rawSize == (Int64(1) << (7 * sizeLength)) - 1
        let elementSize = Int(rawSize)
        let end = unknown ? limit : min(limit, payloadStart + elementSize)
        guard payloadStart <= limit else { return nil }
        return Element(id: id, payloadStart: payloadStart, size: elementSize, end: max(payloadStart, end), unknownSize: unknown)
    }

    private func readID(at position: Int) -> (UInt64, Int)? {
        guard position < size else { return nil }
        let first = data[position]
        guard first != 0 else { return nil }
        var length = 1
        var mask: UInt8 = 0x80
        while (first & mask) == 0 {
            mask >>= 1
            length += 1
            if length > 4 { return nil }
        }
        guard position + length <= size else { return nil }
        var value: UInt64 = 0
        for index in 0..<length {
            value = (value << 8) | UInt64(data[position + index])
        }
        return (value, length)
    }

    private func readVint(at position: Int) -> (Int64, Int)? {
        guard position < size else { return nil }
        let first = data[position]
        guard first != 0 else { return nil }
        var length = 1
        var mask: UInt8 = 0x80
        while (first & mask) == 0 {
            mask >>= 1
            length += 1
            if length > 8 { return nil }
        }
        guard position + length <= size else { return nil }
        var value = Int64(first & (mask - 1))
        for index in 1..<length {
            value = (value << 8) | Int64(data[position + index])
        }
        return (value, length)
    }

    private func uint(at position: Int, length: Int) -> Int64 {
        guard length > 0, position + length <= size else { return 0 }
        var value: Int64 = 0
        for index in 0..<length {
            value = (value << 8) | Int64(data[position + index])
        }
        return value
    }

    private func string(at position: Int, length: Int) -> String {
        guard length > 0, position + length <= size else { return "" }
        let slice = data.subdata(in: position..<(position + length))
        return String(decoding: slice, as: UTF8.self).trimmingCharacters(in: CharacterSet(charactersIn: "\0"))
    }

    // MARK: - Segment

    private func parseSegment(payloadStart: Int, end: Int, unknownSize: Bool) {
        var position = payloadStart
        while position < end {
            guard let element = readElement(at: position, limit: end) else { break }
            switch element.id {
            case 0x1549A966: // Info
                parseInfo(start: element.payloadStart, end: element.end)
            case 0x1654AE6B: // Tracks
                parseTracks(start: element.payloadStart, end: element.end)
            case 0x1F43B675: // Cluster
                parseCluster(start: element.payloadStart, end: element.end)
            default:
                break
            }
            position = element.end > position ? element.end : position + 1
        }
    }

    private func parseInfo(start: Int, end: Int) {
        var position = start
        while position < end {
            guard let element = readElement(at: position, limit: end) else { break }
            if element.id == 0x2AD7B1 { // TimestampScale
                timestampScale = uint(at: element.payloadStart, length: element.size)
            }
            position = element.end > position ? element.end : position + 1
        }
    }

    private func parseTracks(start: Int, end: Int) {
        var position = start
        while position < end {
            guard let element = readElement(at: position, limit: end) else { break }
            if element.id == 0xAE { // TrackEntry
                parseTrackEntry(start: element.payloadStart, end: element.end)
            }
            position = element.end > position ? element.end : position + 1
        }
        selectTrack()
    }

    private func parseTrackEntry(start: Int, end: Int) {
        var number: Int64 = 0
        var type: Int64 = 0
        var codec = ""
        var isDefault = false
        var position = start
        while position < end {
            guard let element = readElement(at: position, limit: end) else { break }
            switch element.id {
            case 0xD7: number = uint(at: element.payloadStart, length: element.size)
            case 0x83: type = uint(at: element.payloadStart, length: element.size)
            case 0x86: codec = string(at: element.payloadStart, length: element.size)
            case 0x88: isDefault = uint(at: element.payloadStart, length: element.size) != 0
            default: break
            }
            position = element.end > position ? element.end : position + 1
        }
        if number > 0 {
            tracks.append(TrackInfo(number: number, type: type, codec: codec, isDefault: isDefault))
        }
    }

    private func selectTrack() {
        let textTracks = tracks.filter {
            $0.type == 17 && ($0.codec == "S_TEXT/UTF8" || $0.codec == "S_TEXT/ASCII" || $0.codec == "S_TEXT/UTF-8")
        }
        if let preferred = textTracks.first(where: { $0.isDefault }) ?? textTracks.first {
            selectedTrack = preferred.number
        }
    }

    private func parseCluster(start: Int, end: Int) {
        var clusterTime: Int64 = 0
        var blocks: [(start: Int, size: Int, duration: Int64?)] = []
        var position = start
        while position < end {
            guard let element = readElement(at: position, limit: end) else { break }
            switch element.id {
            case 0xE7: // Timestamp
                clusterTime = uint(at: element.payloadStart, length: element.size)
            case 0xA3: // SimpleBlock
                blocks.append((element.payloadStart, element.size, nil))
            case 0xA0: // BlockGroup
                var block: (Int, Int)?
                var duration: Int64?
                var inner = element.payloadStart
                while inner < element.end {
                    guard let child = readElement(at: inner, limit: element.end) else { break }
                    if child.id == 0xA1 {
                        block = (child.payloadStart, child.size)
                    } else if child.id == 0x9B {
                        duration = uint(at: child.payloadStart, length: child.size)
                    }
                    inner = child.end > inner ? child.end : inner + 1
                }
                if let block { blocks.append((block.0, block.1, duration)) }
            default:
                break
            }
            position = element.end > position ? element.end : position + 1
        }
        for block in blocks {
            parseBlock(start: block.start, size: block.size, clusterTime: clusterTime, duration: block.duration)
        }
    }

    private func parseBlock(start: Int, size: Int, clusterTime: Int64, duration: Int64?) {
        guard let selectedTrack, let (track, trackLength) = readVint(at: start), track == selectedTrack else { return }
        let timecodeOffset = start + trackLength
        guard timecodeOffset + 3 <= size + start else { return }
        let relative = Int64(Int16(bitPattern: UInt16(data[timecodeOffset]) << 8 | UInt16(data[timecodeOffset + 1])))
        let flags = data[timecodeOffset + 2]
        guard (flags & 0x06) == 0 else { return } // 暂不支持 lacing
        let frameStart = timecodeOffset + 3
        let frameEnd = min(size + start, frameStart + size)
        guard frameEnd >= frameStart else { return }
        let frame = data.subdata(in: frameStart..<frameEnd)
        var text = String(decoding: frame, as: UTF8.self)
        if let cut = text.firstIndex(where: { char in
            guard let scalar = char.unicodeScalars.first else { return true }
            return char == "\u{FFFD}" || (scalar.value < 0x20 && char != "\n" && char != "\r" && char != "\t")
        }) {
            text = String(text[..<cut])
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let startSeconds = Double(clusterTime + relative) * Double(timestampScale) / 1_000_000_000.0
        let endSeconds = duration.map {
            startSeconds + Double($0) * Double(timestampScale) / 1_000_000_000.0
        }
        cues.append(MKVCue(start: startSeconds, end: endSeconds, text: text))
    }

    private func fillEnds(_ cues: [MKVCue]) -> [MKVCue] {
        var result = cues
        for index in result.indices {
            if result[index].end == nil {
                if index + 1 < result.count {
                    result[index].end = max(result[index].start + 0.1, result[index + 1].start - 0.1)
                } else {
                    result[index].end = result[index].start + 2
                }
            }
        }
        return result
    }
}
