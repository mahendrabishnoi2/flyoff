package io.github.mahendrabishnoi2.flyoff.ui

import android.content.Context
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.ui.platform.LocalContext
import io.github.mahendrabishnoi2.flyoff.download.CorridorPlan
import io.github.mahendrabishnoi2.flyoff.download.CorridorPlanner
import io.github.mahendrabishnoi2.flyoff.download.DownloadKind
import io.github.mahendrabishnoi2.flyoff.download.FlightMaps
import io.github.mahendrabishnoi2.flyoff.download.TileId
import io.github.mahendrabishnoi2.flyoff.download.TileSizes
import io.github.mahendrabishnoi2.flyoff.flight.FlightCodes
import io.github.mahendrabishnoi2.flyoff.flight.FlightPlan
import io.github.mahendrabishnoi2.flyoff.map.CORRIDOR_STYLE_ASSET
import io.github.mahendrabishnoi2.flyoff.map.DARK_STYLE_ASSET
import io.github.mahendrabishnoi2.flyoff.map.MapStyle
import io.github.mahendrabishnoi2.flyoff.map.MapTile
import io.github.mahendrabishnoi2.flyoff.map.STYLE_URI
import io.github.mahendrabishnoi2.flyoff.map.corridorMaskGeoJson
import io.github.mahendrabishnoi2.flyoff.map.darkStyle
import io.github.mahendrabishnoi2.flyoff.map.mergeCorridorStyle
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.IOException

/** The download plans of flights, computed once per flight and kind, off the main thread. */
private object CorridorPlans {
    private const val SIZES_ASSET = "basemap/tile_sizes.bin"
    private var sizes: TileSizes? = null
    private val plans = HashMap<Pair<FlightCodes, DownloadKind>, CorridorPlan>()

    @Synchronized
    fun get(context: Context, flight: FlightPlan, kind: DownloadKind): CorridorPlan = plans.getOrPut(flight.codes to kind) {
        val table = sizes ?: TileSizes.fromBytes(
            try {
                context.assets.open(SIZES_ASSET).use { it.readBytes() }
            } catch (e: IOException) {
                // TileSizes falls back to conservative flat sizes.
                null
            },
        ).also { sizes = it }
        CorridorPlanner.plan(flight.originLatLon, flight.destinationLatLon, kind, table)
    }
}

/** The [kind] download plan of [flight], or null while it is being worked out (or [enabled] is false). */
@Composable
fun rememberCorridorPlan(flight: FlightPlan?, kind: DownloadKind, enabled: Boolean = true): CorridorPlan? {
    val context = LocalContext.current.applicationContext
    val plan by produceState<CorridorPlan?>(null, flight?.codes, kind, enabled) {
        value = null
        if (flight == null || !enabled) return@produceState
        value = withContext(Dispatchers.Default) { CorridorPlans.get(context, flight, kind) }
    }
    return plan
}

/** The map style with a flight's downloaded corridor ([mergeCorridorStyle]), and its highest zoom. */
data class CorridorDisplay(val style: MapStyle, val maxZoom: Int)

private data class CorridorKey(val tilesUrl: String, val mask: Set<TileId>, val maxZoom: Int, val dark: Boolean)

/** The bundled style files, read once, and the dark world made from them. */
private object StyleTexts {
    private val texts = HashMap<String, String>()
    private var darkWorld: String? = null

    @Synchronized
    fun asset(context: Context, path: String): String = texts.getOrPut(path) {
        context.assets.open(path).use { it.readBytes().toString(Charsets.UTF_8) }
    }

    fun world(context: Context, dark: Boolean): String {
        val light = asset(context, STYLE_URI.removePrefix("asset://"))
        return if (dark) darkWorld(context) else light
    }

    @Synchronized
    fun darkWorld(context: Context): String = darkWorld
        ?: darkStyle(asset(context, STYLE_URI.removePrefix("asset://")), asset(context, DARK_STYLE_ASSET)).also { darkWorld = it }

    fun corridor(context: Context, dark: Boolean): String {
        val light = asset(context, CORRIDOR_STYLE_ASSET)
        return if (dark) darkStyle(light, asset(context, DARK_STYLE_ASSET)) else light
    }
}

/**
 * The world map's style in the light or [dark] theme. The light one is the bundled
 * [STYLE_URI]; the dark one is made from it and dark.json (about 10 kB, read once).
 */
@Composable
fun rememberWorldStyle(dark: Boolean): MapStyle {
    val context = LocalContext.current.applicationContext
    return remember(dark) {
        if (dark) MapStyle(StyleTexts.darkWorld(context), dark = true, corridor = false) else MapStyle.LIGHT
    }
}

/**
 * The style that shows [maps]' completed route downloads in the light or [dark] theme, or null
 * for the world map alone: when nothing is complete, and while any download runs
 * ([downloading]), so MapLibre, connected for the download, can't fetch corridor tiles for the
 * map on screen. After a change the previous style stays until the new one is ready, so the map
 * loads one style, not the world map in between.
 */
@Composable
fun rememberCorridorStyle(maps: FlightMaps?, downloading: Boolean, dark: Boolean): CorridorDisplay? {
    val context = LocalContext.current.applicationContext
    val key = remember(maps, downloading, dark) {
        val template = maps?.tileUrlTemplate
        val mask = maps?.maskTiles.orEmpty()
        if (downloading || template == null || mask.isEmpty()) null else CorridorKey(template, mask, maps.maxZoom, dark)
    }
    val display by produceState<CorridorDisplay?>(null, key) {
        if (key == null) {
            value = null
            return@produceState
        }
        value = withContext(Dispatchers.IO) {
            val mask = corridorMaskGeoJson(key.mask.map { MapTile(it.z, it.x, it.y) })
            val json = mergeCorridorStyle(
                StyleTexts.world(context, key.dark),
                StyleTexts.corridor(context, key.dark),
                key.tilesUrl,
                key.maxZoom,
                mask,
            )
            CorridorDisplay(MapStyle(json, dark = key.dark, corridor = true), key.maxZoom)
        }
    }
    return display
}
