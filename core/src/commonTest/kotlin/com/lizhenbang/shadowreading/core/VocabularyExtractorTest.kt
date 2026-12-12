package com.lizhenbang.shadowreading.core

import kotlin.test.Test
import kotlin.test.assertEquals

class VocabularyExtractorTest {
    private val extractor = VocabularyExtractor()

    @Test
    fun keepsFirstAppearanceOrderAndCounts() {
        val words = extractor.extract(
            listOf(
                "The monster is happy.",
                "The monster runs and the bunny runs.",
            )
        )
        assertEquals(listOf("monster", "happy", "runs", "bunny"), words.map { it.word })
        assertEquals(2, words.first { it.word == "monster" }.count)
        assertEquals(0, words.first { it.word == "monster" }.firstLineIndex)
        assertEquals(1, words.first { it.word == "bunny" }.firstLineIndex)
    }

    @Test
    fun normalizesPluralAndIng() {
        val words = extractor.extract(listOf("bunnies running jumped boxes"))
        assertEquals(listOf("bunny", "run", "jump", "box"), words.map { it.word })
    }

    @Test
    fun doesNotTruncateIngWords() {
        val words = extractor.extract(listOf("everything something morning spring"))
        assertEquals(listOf("everything", "something", "morning", "spring"), words.map { it.word })
    }

    @Test
    fun filtersStopwordsAndShortWords() {
        val words = extractor.extract(listOf("I am a very happy ok go monster"))
        assertEquals(listOf("happy", "monster"), words.map { it.word })
    }

    @Test
    fun handlesApostrophes() {
        val words = extractor.extract(listOf("The monster's friend isn't here."))
        assertEquals(listOf("monster", "friend"), words.map { it.word })
    }
}
