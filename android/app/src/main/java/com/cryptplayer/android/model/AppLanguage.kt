package com.cryptplayer.android.model

import androidx.compose.runtime.compositionLocalOf

enum class AppLanguage(val code: String, val displayName: String) {
    EN("en", "English"),
    JA("ja", "日本語");

    fun t(en: String, ja: String): String = if (this == JA) ja else en

    companion object {
        fun fromCode(code: String?): AppLanguage =
            entries.firstOrNull { it.code == code } ?: EN
    }
}

/**
 * Thread-safe localization helper for non-Composable code (ViewModel, Repository, Models).
 * Defaults to English (EN) unless the user switches to Japanese (JA) in Settings.
 */
object L10n {
    @Volatile
    var current: AppLanguage = AppLanguage.EN

    fun t(en: String, ja: String): String = current.t(en, ja)
}

val LocalAppLanguage = compositionLocalOf { AppLanguage.EN }
