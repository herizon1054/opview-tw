package org.dragonpilot.opview

import android.content.Context

/**
 * 原生端的介面語言（簡體 / 繁體 / English）：和 Dart 的 lib/common/i18n.dart 同步。
 * 簡體由繁體字串轉成大陸用語（ZhHans），不另外寫。
 * Dart 啟動與切換語言時呼叫 setLanguage；存在 opview_native 偏好，前景服務、通知等沒有 Dart 時也用得到。
 * nativeLog（寫進 log 的內容）固定中文，不經過這裡。
 */
object L {
    private const val KEY = "language"

    /** "zh"（繁體）/ "hans"（簡體）/ "en" */
    @Volatile var lang = "zh"
        private set
    val en get() = lang == "en"
    val hans get() = lang == "hans"

    private fun prefs(ctx: Context) = ctx.getSharedPreferences("opview_native", Context.MODE_PRIVATE)

    fun load(ctx: Context) {
        lang = prefs(ctx).getString(KEY, null) ?: system(java.util.Locale.getDefault())
    }

    /** Dart 還沒通知過時依系統語言決定，規則和 AppLang.resolve 相同 */
    private fun system(l: java.util.Locale): String = when {
        l.language != "zh" -> "en"
        l.script.isNotEmpty() -> if (l.script == "Hant") "zh" else "hans"
        l.country in setOf("TW", "HK", "MO") -> "zh"
        else -> "hans"
    }

    /** 回傳語言有沒有變 */
    fun set(ctx: Context, language: String): Boolean {
        val changed = lang != language
        lang = language
        prefs(ctx).edit().putString(KEY, language).apply()
        return changed
    }

    fun t(zh: String, english: String): String = if (en) english else if (hans) ZhHans.convert(zh) else zh
}
