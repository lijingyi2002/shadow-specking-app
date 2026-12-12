package com.lizhenbang.shadowreading.core

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull

class SRTParserTest {
    private val parser = SRTParser()

    @Test
    fun parsesBilingualSRT() {
        val input = """
            1
            00:00:01,000 --> 00:00:06,000
            A lone traveler crosses a frozen mountain.
            一位孤独的旅人翻越冰封的山脉。

            2
            00:00:07,000 --> 00:00:12,000
            She is searching for something.
            她在寻找某种东西。
        """.trimIndent()
        val lines = parser.parse(input)
        assertEquals(2, lines.size)
        assertEquals(1.0, lines[0].start, 0.001)
        assertEquals("A lone traveler crosses a frozen mountain.", lines[0].en)
        assertEquals("一位孤独的旅人翻越冰封的山脉。", lines[0].cn)
        assertEquals(7.0, lines[1].start, 0.001)
    }

    @Test
    fun keepsOrderAndSkipsInvalidBlocks() {
        val input = """
            2
            00:00:05,000 --> 00:00:06,000
            Second line.

            broken block

            1
            00:00:01,000 --> 00:00:02,000
            First line.
        """.trimIndent()
        val lines = parser.parse(input)
        assertEquals(listOf("First line.", "Second line."), lines.map { it.en })
    }

    @Test
    fun missingValues() {
        assertEquals(0, parser.parse("").size)
        assertNull(parser.parse("not srt").firstOrNull())
    }
}
