package org.dragonpilot.opview

/**
 * 繁體中文（台灣用語）→ 簡體中文（大陸用語），和 Dart 的 lib/common/zh_hans.dart 同一套規則與對照表：
 * 先比對詞（長的優先），沒有對到的逐字轉。用語不對請改 tool/i18n/hans_words.txt 再執行 gen_hans.py。
 */
internal object ZhHans {
    private val chars: Map<Char, Char> by lazy {
        ZhHansTable.FROM.indices.associate { ZhHansTable.FROM[it] to ZhHansTable.TO[it] }
    }

    // 詞的第一個字 → （原文, 簡體），長的在前
    private val words: Map<Char, List<Pair<String, String>>> by lazy {
        ZhHansTable.WORDS.split("\n").filter { it.contains("\t") }
            .map { it.substringBefore("\t") to it.substringAfter("\t") }
            .groupBy { it.first[0] }
            .mapValues { e -> e.value.sortedByDescending { it.first.length } }
    }

    fun convert(s: String): String {
        val b = StringBuilder(s.length)
        var i = 0
        while (i < s.length) {
            val c = s[i]
            val w = words[c]?.firstOrNull { s.startsWith(it.first, i) }
            if (w != null) {
                b.append(w.second)
                i += w.first.length
            } else {
                b.append(chars[c] ?: c)
                i++
            }
        }
        return b.toString()
    }
}
