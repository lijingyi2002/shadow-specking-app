package com.lizhenbang.shadowreading.core

/** 一行字幕。Phase 0 只保留播放/叠字所需字段。 */
data class SRTLine(
    val start: Double,
    val end: Double,
    val en: String,
    val cn: String?,
)

/**
 * SRT 解析器（KMP 共享实现）。
 *
 * Phase 0 用来验证 Kotlin/Native → Swift 的跨语言调用链路；规则与 Swift 版一致：
 * 支持双语分行、同行混排、时间轴排序。
 */
class SRTParser {
    fun parse(text: String): List<SRTLine> {
        val normalized = text
            .replace("\uFEFF", "")
            .replace("\r\n", "\n")
            .replace("\r", "\n")
        val result = mutableListOf<SRTLine>()
        val blocks = normalized.split(Regex("\\n{2,}"))
        for (block in blocks) {
            val lines = block.split("\n")
            val timingIndex = lines.indexOfFirst { it.contains("-->") }
            if (timingIndex < 0) continue
            val timing = lines[timingIndex].split("-->")
            if (timing.size != 2) continue
            val start = parseTime(timing[0]) ?: continue
            val end = parseTime(timing[1].trim().substringBefore(" ")) ?: continue
            val body = lines.drop(timingIndex + 1)
            val bilingual = splitBilingual(body)
            if (bilingual.first.isEmpty() && bilingual.second.isEmpty()) continue
            result += SRTLine(
                start = start,
                end = maxOf(start, end),
                en = bilingual.first,
                cn = bilingual.second.ifEmpty { null },
            )
        }
        return result.sortedBy { it.start }
    }

    private fun parseTime(raw: String): Double? {
        val normalized = raw.trim().replace(',', '.')
        val parts = normalized.split(":")
        if (parts.size != 2 && parts.size != 3) return null
        val secondsPart = parts.last()
        val minutesPart = parts[parts.size - 2]
        val hoursPart = if (parts.size == 3) parts[0] else "0"
        val hours = hoursPart.toDoubleOrNull() ?: return null
        val minutes = minutesPart.toDoubleOrNull() ?: return null
        val seconds = secondsPart.toDoubleOrNull() ?: return null
        if (minutes >= 60 || seconds >= 60) return null
        return hours * 3600 + minutes * 60 + seconds
    }

    private fun splitBilingual(lines: List<String>): Pair<String, String> {
        val en = mutableListOf<String>()
        val cn = mutableListOf<String>()
        for (raw in lines) {
            val line = raw.trim()
            if (line.isEmpty()) continue
            val hasCjk = line.any(::isCjk)
            val hasLatin = line.any(::isLatin)
            if (hasCjk && hasLatin) {
                val firstCjk = line.indexOfFirst(::isCjk)
                if (firstCjk > 0) {
                    val enPart = line.substring(0, firstCjk).trim(' ', '\t', '|', '/', '-', '—')
                    val cnPart = line.substring(firstCjk).trim(' ', '\t', '|', '/', '-', '—')
                    if (enPart.isNotEmpty()) en += enPart
                    if (cnPart.isNotEmpty()) cn += cnPart
                }
            } else if (hasCjk) {
                cn += line
            } else if (hasLatin) {
                en += line
            }
        }
        return en.joinToString(" ") to cn.joinToString(" ")
    }

    private fun isCjk(char: Char): Boolean {
        val code = char.code
        return code in 0x3400..0x4DBF || code in 0x4E00..0x9FFF || code in 0xF900..0xFAFF
    }

    private fun isLatin(char: Char): Boolean {
        val code = char.code
        return code in 0x41..0x5A || code in 0x61..0x7A
    }
}
