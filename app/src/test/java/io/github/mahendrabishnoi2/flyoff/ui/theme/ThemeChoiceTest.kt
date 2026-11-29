package io.github.mahendrabishnoi2.flyoff.ui.theme

import android.content.SharedPreferences
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ThemeChoiceTest {

    @Test
    fun `the default is System`() {
        assertEquals(ThemeChoice.SYSTEM, ThemeStore(FakePrefs()).load())
    }

    @Test
    fun `every choice round-trips through the stored setting`() {
        val prefs = FakePrefs()
        for (choice in ThemeChoice.entries) {
            ThemeStore(prefs).save(choice)
            // A new store, as after a restart, reads what the last one wrote.
            assertEquals(choice, ThemeStore(prefs).load())
        }
    }

    @Test
    fun `the stored keys stay as they are`() {
        // Changing a key would reset everyone's choice to System after an update.
        assertEquals(listOf("system", "light", "dark"), ThemeChoice.entries.map { it.key })
    }

    @Test
    fun `an unknown stored value falls back to System`() {
        val prefs = FakePrefs()
        prefs.edit().putString(ThemeStore.KEY, "sepia").apply()
        assertEquals(ThemeChoice.SYSTEM, ThemeStore(prefs).load())
        assertEquals(ThemeChoice.SYSTEM, ThemeChoice.fromKey(null))
    }

    @Test
    fun `System follows the phone's dark mode, Light and Dark don't`() {
        assertTrue(ThemeChoice.SYSTEM.isDark(systemDark = true))
        assertFalse(ThemeChoice.SYSTEM.isDark(systemDark = false))
        assertFalse(ThemeChoice.LIGHT.isDark(systemDark = true))
        assertTrue(ThemeChoice.DARK.isDark(systemDark = false))
    }

    /** SharedPreferences in memory: only what ThemeStore uses works. */
    private class FakePrefs : SharedPreferences {
        val values = HashMap<String, Any?>()

        override fun getAll(): Map<String, *> = values
        override fun getString(key: String, defValue: String?): String? = values[key] as String? ?: defValue
        override fun getStringSet(key: String, defValues: Set<String>?): Set<String>? = throw UnsupportedOperationException()
        override fun getInt(key: String, defValue: Int): Int = throw UnsupportedOperationException()
        override fun getLong(key: String, defValue: Long): Long = throw UnsupportedOperationException()
        override fun getFloat(key: String, defValue: Float): Float = throw UnsupportedOperationException()
        override fun getBoolean(key: String, defValue: Boolean): Boolean = throw UnsupportedOperationException()
        override fun contains(key: String): Boolean = key in values
        override fun registerOnSharedPreferenceChangeListener(listener: SharedPreferences.OnSharedPreferenceChangeListener?) = Unit
        override fun unregisterOnSharedPreferenceChangeListener(listener: SharedPreferences.OnSharedPreferenceChangeListener?) = Unit

        override fun edit(): SharedPreferences.Editor = object : SharedPreferences.Editor {
            private val changes = HashMap<String, Any?>()

            override fun putString(key: String, value: String?): SharedPreferences.Editor = apply { changes[key] = value }
            override fun putStringSet(key: String, values: Set<String>?): SharedPreferences.Editor = throw UnsupportedOperationException()
            override fun putInt(key: String, value: Int): SharedPreferences.Editor = throw UnsupportedOperationException()
            override fun putLong(key: String, value: Long): SharedPreferences.Editor = throw UnsupportedOperationException()
            override fun putFloat(key: String, value: Float): SharedPreferences.Editor = throw UnsupportedOperationException()
            override fun putBoolean(key: String, value: Boolean): SharedPreferences.Editor = throw UnsupportedOperationException()
            override fun remove(key: String): SharedPreferences.Editor = apply { changes[key] = null }
            override fun clear(): SharedPreferences.Editor = throw UnsupportedOperationException()
            override fun commit(): Boolean {
                apply()
                return true
            }

            override fun apply() {
                for ((k, v) in changes) if (v == null) values.remove(k) else values[k] = v
            }
        }
    }
}
