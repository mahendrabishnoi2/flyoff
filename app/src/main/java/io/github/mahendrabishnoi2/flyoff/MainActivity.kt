package io.github.mahendrabishnoi2.flyoff

import android.content.res.Configuration
import android.graphics.Color
import android.os.Bundle
import androidx.activity.SystemBarStyle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import io.github.mahendrabishnoi2.flyoff.download.RouteMaps
import io.github.mahendrabishnoi2.flyoff.ui.FlyoffScreen
import io.github.mahendrabishnoi2.flyoff.ui.theme.FlyoffTheme
import io.github.mahendrabishnoi2.flyoff.ui.theme.ThemeSettings

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        ThemeSettings.load(this)
        val systemDark = (resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK) == Configuration.UI_MODE_NIGHT_YES
        setSystemBars(ThemeSettings.choice.value.isDark(systemDark))
        super.onCreate(savedInstanceState)
        // MapLibre stays offline, with Flyoff's HTTP client, except during a route map download.
        RouteMaps.init(this)
        setContent {
            val choice by ThemeSettings.choice.collectAsStateWithLifecycle()
            val dark = choice.isDark(isSystemInDarkTheme())
            LaunchedEffect(dark) { setSystemBars(dark) }
            FlyoffTheme(darkTheme = dark) {
                FlyoffScreen()
            }
        }
    }

    /**
     * The system bars are drawn over the map, so their icons follow the map's theme: dark icons
     * over the light map, light icons over the dark one.
     */
    private fun setSystemBars(dark: Boolean) {
        val style = if (dark) {
            SystemBarStyle.dark(Color.TRANSPARENT)
        } else {
            SystemBarStyle.light(Color.TRANSPARENT, Color.TRANSPARENT)
        }
        enableEdgeToEdge(statusBarStyle = style, navigationBarStyle = style)
    }
}
