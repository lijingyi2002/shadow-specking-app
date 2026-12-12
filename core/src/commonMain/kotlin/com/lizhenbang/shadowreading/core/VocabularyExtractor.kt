package com.lizhenbang.shadowreading.core

/** 一个从字幕里抽出的词。 */
data class VocabWord(
    val word: String,
    val firstLineIndex: Int,
    val count: Int,
)

/**
 * 从英文字幕抽取学习词：
 * - 只保留实词，过滤掉功能词/停用词；
 * - 按「字幕出现顺序」返回，同一个词只保留第一次出现的位置；
 * - 不做词形还原词库，只做轻量复数/ing/ed 归一。
 */
class VocabularyExtractor {
    private val stopwords = setOf(
        "the", "a", "an", "and", "or", "but", "if", "then", "than", "so", "because", "as", "while",
        "of", "to", "in", "on", "at", "by", "for", "with", "about", "against", "between", "into",
        "through", "during", "before", "after", "above", "below", "from", "up", "down", "out", "off",
        "over", "under", "again", "further", "once", "here", "there", "when", "where", "why", "how",
        "all", "any", "both", "each", "few", "more", "most", "other", "some", "such", "no", "nor",
        "not", "only", "own", "same", "too", "very", "can", "will", "just", "should", "now",
        "i", "me", "my", "myself", "we", "our", "ours", "ourselves", "you", "your", "yours",
        "yourself", "yourselves", "he", "him", "his", "himself", "she", "her", "hers", "herself",
        "it", "its", "itself", "they", "them", "their", "theirs", "themselves", "what", "which",
        "who", "whom", "this", "that", "these", "those", "am", "is", "are", "was", "were", "be",
        "been", "being", "have", "has", "had", "having", "do", "does", "did", "doing", "would",
        "could", "ought", "might", "must", "shall", "may", "need", "dare", "used", "get", "got",
        "go", "goes", "went", "gone", "going", "make", "made", "say", "says", "said", "see", "saw",
        "seen", "look", "looks", "looked", "come", "came", "coming", "know", "knew", "known",
        "think", "thought", "take", "took", "taken", "give", "gave", "given", "let", "put", "tell",
        "told", "well", "also", "yeah", "yes", "oh", "hey", "hi", "hello", "okay", "ok", "please",
        "thank", "thanks", "sorry", "gonna", "wanna", "gotta", "um", "uh", "ah", "la", "na",
        "everything", "something", "nothing", "anything", "everyone", "everybody", "someone",
        "somebody", "anyone", "anybody", "morning", "evening", "during", "thing", "things",
    )

    fun extract(lines: List<String>): List<VocabWord> {
        val firstLine = mutableMapOf<String, Int>()
        val counts = mutableMapOf<String, Int>()
        val order = mutableListOf<String>()
        lines.forEachIndexed { lineIndex, line ->
            tokens(line).forEach { raw ->
                val original = raw.lowercase().trim('\'', '’', '-')
                if (original in stopwords) return@forEach
                val word = normalize(raw)
                if (!valid(word)) return@forEach
                if (!counts.containsKey(word)) {
                    order += word
                    firstLine[word] = lineIndex
                }
                counts[word] = (counts[word] ?: 0) + 1
            }
        }
        return order.map { word ->
            VocabWord(word = word, firstLineIndex = firstLine.getValue(word), count = counts.getValue(word))
        }
    }

    private fun tokens(line: String): List<String> {
        val result = mutableListOf<String>()
        val buffer = StringBuilder()
        for (char in line) {
            when {
                char.isLetter() || char == '\'' || char == '’' || char == '-' -> buffer.append(char)
                else -> {
                    if (buffer.length >= 2) result += buffer.toString()
                    buffer.clear()
                }
            }
        }
        if (buffer.length >= 2) result += buffer.toString()
        return result
    }

    private fun normalize(raw: String): String {
        var word = raw.lowercase().trim('\'', '’', '-')
        word = word.removeSuffix("'s").removeSuffix("’s")
        if (word.contains("'") || word.contains("’")) return ""
        if (word.length <= 3) return word
        if (word.endsWith("ies") && word.length > 4) {
            word = word.dropLast(3) + "y"
        } else if (word.endsWith("es") && word.length > 4) {
            val stem = word.dropLast(2)
            if (stem.endsWith("s") || stem.endsWith("x") || stem.endsWith("ch") || stem.endsWith("sh") || stem.endsWith("z")) {
                word = stem
            }
        } else if (word.endsWith("s") && !word.endsWith("ss") && word.length > 4) {
            word = word.dropLast(1)
        }
        if (word.endsWith("ing") && word.length > 5) {
            var stem = word.dropLast(3)
            if (stem.length >= 2 && stem.last() == stem[stem.length - 2]) {
                stem = stem.dropLast(1)
            }
            word = knownBase(stem) ?: word
        } else if (word.endsWith("ed") && word.length > 4) {
            var stem = word.dropLast(2)
            if (stem.length >= 2 && stem.last() == stem[stem.length - 2]) {
                stem = stem.dropLast(1)
            }
            word = knownBase(stem) ?: word
        }
        return word
    }

    /** 只在能确定原形时归一，避免 everything → everyth / making → mak 这类截断。 */
    private fun knownBase(stem: String): String? {
        if (stem in knownBases) return stem
        val withE = stem + "e"
        if (withE in knownBases) return withE
        return null
    }

    private val knownBases = setOf(
        "run", "jump", "walk", "look", "play", "love", "live", "give", "make", "take",
        "come", "go", "do", "see", "watch", "talk", "help", "work", "learn", "read",
        "write", "speak", "listen", "try", "cry", "stop", "sit", "get", "put", "open",
        "close", "start", "end", "feel", "keep", "find", "think", "know", "say", "tell",
        "ask", "answer", "call", "move", "turn", "show", "sing", "dance", "smile",
        "laugh", "use", "need", "want", "like", "hope", "wish", "dream", "wait", "stay",
        "leave", "arrive", "bring", "carry", "hold", "catch", "throw", "build", "break",
        "change", "choose", "decide", "explain", "follow", "happen", "learn", "listen",
        "meet", "miss", "pay", "plan", "prepare", "remember", "repeat", "return", "save",
        "share", "spend", "stand", "teach", "travel", "understand", "visit", "wake",
        "wear", "win", "worry", "become", "begin", "believe", "belong", "continue",
        "enjoy", "finish", "forget", "grow", "hear", "improve", "include", "introduce",
        "join", "lose", "mean", "notice", "offer", "practice", "produce", "protect",
        "provide", "reach", "realize", "receive", "record", "reduce", "remain", "remind",
        "report", "require", "rest", "result", "rise", "roll", "serve", "set", "settle",
        "shout", "shut", "sign", "sit", "sleep", "sound", "smell", "study", "succeed",
        "suffer", "suggest", "supply", "support", "suppose", "surprise", "survive",
        "swim", "teach", "thank", "treat", "trust", "try", "turn", "wonder", "worry",
    )

    private fun valid(word: String): Boolean {
        if (word.length < 3) return false
        if (word in stopwords) return false
        if (word.all { it.isDigit() }) return false
        return true
    }
}
