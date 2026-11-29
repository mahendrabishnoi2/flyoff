package io.github.mahendrabishnoi2.flyoff.ui.theme

import android.annotation.SuppressLint
import android.content.Context
import android.content.SharedPreferences
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

/**
 * The "Map theme" setting: the maps and the app's colours are light, dark, or follow the phone's
 * dark mode ([SYSTEM], the default). [key] is what is stored; keep it as it is.
 */
enum class ThemeChoice(val key: String) {
    SYSTEM("system"),
    LIGHT("light"),
    DARK("dark"),
    ;

    /** Whether the app is dark with this choice, while the phone's dark mode is [systemDark]. */
    fun isDark(systemDark: Boolean): Boolean = when (this) {
        SYSTEM -> systemDark
        LIGHT -> false
        DARK -> true
    }

    companion object {
        /** The choice stored as [key], or [SYSTEM] for none or an unknown one. */
        fun fromKey(key: String?): ThemeChoice = entries.firstOrNull { it.key == key } ?: SYSTEM
    }
}

/** Keeps the [ThemeChoice] in [prefs]. */
// The KTX `edit {}` would need androidx.core:core-ktx as a direct dependency for one call.
@SuppressLint("UseKtx")
class ThemeStore(private val prefs: SharedPreferences) {

    fun load(): ThemeChoice = ThemeChoice.fromKey(prefs.getString(KEY, null))

    fun save(choice: ThemeChoice) {
        prefs.edit().putString(KEY, choice.key).apply()
    }

    companion object {
        const val FILE = "settings"
        const val KEY = "theme"
    }
}

/** The app's [ThemeChoice], loaded once at start and changed from the More options menu. */
object ThemeSettings {
    private val current = MutableStateFlow(ThemeChoice.SYSTEM)
    val choice: StateFlow<ThemeChoice> = current.asStateFlow()

    /** Reads the stored choice (a small file, read once per process). */
    fun load(context: Context) {
        current.value = store(context).load()
    }

    fun set(context: Context, choice: ThemeChoice) {
        store(context).save(choice)
        current.value = choice
    }

    private fun store(context: Context) =
        ThemeStore(context.applicationContext.getSharedPreferences(ThemeStore.FILE, Context.MODE_PRIVATE))
}
