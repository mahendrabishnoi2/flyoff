package io.github.mahendrabishnoi2.flyoff.map

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow

class DarkStyleTest {

    // Gradle runs unit tests with the module directory (app/) as the working directory.
    private val assets = File("src/main/assets")
    private val worldText = File(assets, STYLE_URI.removePrefix("asset://")).readText()
    private val corridorText = File(assets, CORRIDOR_STYLE_ASSET).readText()
    private val darkText = File(assets, DARK_STYLE_ASSET).readText()
    private val world = JSONObject(worldText)
    private val corridor = JSONObject(corridorText)
    private val overrides = JSONObject(darkText).getJSONObject("layers")

    private val darkWorld = JSONObject(darkStyle(worldText, darkText))
    private val darkCorridor = JSONObject(darkStyle(corridorText, darkText))

    private val tilesUrl = "https://tiles.openfreemap.org/planet/20261122_124456_pt/{z}/{x}/{y}.pbf"
    private val mask = corridorMaskGeoJson(listOf(MapTile(6, 31, 20)))

    private fun JSONArray.objects() = (0 until length()).map { getJSONObject(it) }

    private fun layers(style: JSONObject) = style.getJSONArray("layers").objects()

    private fun layer(style: JSONObject, id: String) = layers(style).single { it.getString("id") == id }

    private fun paint(style: JSONObject, id: String) = layer(style, id).getJSONObject("paint")

    private fun land(style: JSONObject) =
        layers(style).single { it.getString("type") == "background" }.getJSONObject("paint").getString("background-color")

    // ---- dark.json covers the light styles, and only them ----

    @Test
    fun `every coloured layer has a dark value`() {
        for ((name, style) in listOf("flyoff.json" to world, "corridor.json" to corridor)) {
            for (layer in layers(style)) {
                val id = layer.getString("id")
                // The mask takes the world's land colour when merged (mergeCorridorStyle).
                if (id == CORRIDOR_MASK_LAYER) continue
                val paint = layer.optJSONObject("paint") ?: continue
                for (key in paint.keys()) {
                    if (!key.endsWith("-color")) continue
                    assertTrue("$name: layer $id has no dark $key in dark.json", overrides.optJSONObject(id)?.has(key) == true)
                }
            }
        }
    }

    @Test
    fun `dark json names only layers and paint properties of the light styles`() {
        val light = (layers(world) + layers(corridor)).associateBy { it.getString("id") }
        for (id in overrides.keys()) {
            val layer = light[id]
            assertTrue("dark.json has a layer $id that neither style has", layer != null)
            val paint = layer!!.optJSONObject("paint") ?: JSONObject()
            for (key in overrides.getJSONObject(id).keys()) {
                assertTrue("dark.json sets $key on $id, which the light layer doesn't have", paint.has(key))
            }
        }
        assertTrue("the mask's colour comes from the land at merge", !overrides.has(CORRIDOR_MASK_LAYER))
    }

    @Test
    fun `the dark styles change only paint values`() {
        for ((light, dark) in listOf(world to darkWorld, corridor to darkCorridor)) {
            assertEquals(
                "the dark style differs from the light one in more than paint values",
                plain(withoutPaintValues(light)),
                plain(withoutPaintValues(dark)),
            )
        }
        assertNotEquals("dark.json changed nothing", land(world), land(darkWorld))
    }

    @Test
    fun `the dark styles read only tile layers and fields the light ones read`() {
        // The bundled world map keeps only the tile layers and fields flyoff.json reads
        // (tools/basemap/shrink_tiles.py), so the dark style must need nothing more.
        for ((light, dark) in listOf(world to darkWorld, corridor to darkCorridor)) {
            for (layer in layers(dark)) {
                val id = layer.getString("id")
                val lightLayer = layer(light, id)
                assertEquals(id, lightLayer.optString("source-layer"), layer.optString("source-layer"))
                val read = fields(layer)
                val known = fields(lightLayer)
                assertTrue("$id reads ${read - known} in dark only", known.containsAll(read))
            }
        }
    }

    // ---- darkStyle ----

    @Test
    fun `an override replaces the paint value and leaves the rest`() {
        val style = """{"version":8,"sources":{},"layers":[
            {"id":"a","type":"background","paint":{"background-color":"#ffffff"}},
            {"id":"b","type":"fill","source":"s","paint":{"fill-color":"#eeeeee","fill-opacity":0.5}}]}"""
        val dark = """{"layers":{"a":{"background-color":"#111111"},"b":{"fill-color":"#222222"},"elsewhere":{"line-color":"#333333"}}}"""
        val out = JSONObject(darkStyle(style, dark))
        assertEquals("#111111", paint(out, "a").getString("background-color"))
        assertEquals("#222222", paint(out, "b").getString("fill-color"))
        assertEquals(0.5, paint(out, "b").getDouble("fill-opacity"), 0.0)
    }

    @Test
    fun `an override of a paint property the layer lacks is rejected`() {
        val style = """{"version":8,"sources":{},"layers":[{"id":"a","type":"fill","source":"s","paint":{"fill-color":"#eeeeee"}}]}"""
        assertThrows(IllegalArgumentException::class.java) {
            darkStyle(style, """{"layers":{"a":{"fill-outline-color":"#000000"}}}""")
        }
    }

    @Test
    fun `an expression override replaces the whole expression`() {
        val place = paint(darkCorridor, "corridor-label-place").get("text-color")
        assertTrue("$place", place is JSONArray && place.getString(0) == "match")
        assertTrue(colours(place).none { it in colours(paint(corridor, "corridor-label-place").get("text-color")) })
    }

    // ---- The merged corridor ----

    @Test
    fun `the merged dark corridor mask is the dark land colour`() {
        val merged = JSONObject(mergeCorridorStyle(darkWorld.toString(), darkCorridor.toString(), tilesUrl, 8, mask))
        assertEquals(overrides.getJSONObject("land").getString("background-color"), paint(merged, CORRIDOR_MASK_LAYER).getString("fill-color"))
        assertEquals(land(darkWorld), paint(merged, CORRIDOR_MASK_LAYER).getString("fill-color"))
    }

    @Test
    fun `the merged light corridor mask is the light land colour`() {
        val merged = JSONObject(mergeCorridorStyle(worldText, corridorText, tilesUrl, 8, mask))
        assertEquals(land(world), paint(merged, CORRIDOR_MASK_LAYER).getString("fill-color"))
    }

    @Test
    fun `the mask follows any world's land colour`() {
        val other = JSONObject(worldText)
        layers(other).single { it.getString("type") == "background" }.getJSONObject("paint").put("background-color", "#123456")
        val merged = JSONObject(mergeCorridorStyle(other.toString(), corridorText, tilesUrl, 8, mask))
        assertEquals("#123456", paint(merged, CORRIDOR_MASK_LAYER).getString("fill-color"))
    }

    // ---- Readable in a dark cabin ----

    @Test
    fun `the land is dark blue-grey, not black, and the water differs from it`() {
        val land = rgb(land(darkWorld))
        assertTrue("land luminance ${luminance(land)}", luminance(land) in 0.012..0.05)
        assertTrue("land should lean blue: $land", land.third > land.first)
        val water = rgb(paint(darkWorld, "water").getString("fill-color"))
        assertTrue("water $water must read apart from land $land", contrast(land, water) >= 1.2)
        assertEquals(paint(darkWorld, "water").getString("fill-color"), paint(darkCorridor, "corridor-water").getString("fill-color"))
    }

    @Test
    fun `no large bright areas`() {
        // Every area the dark map fills (land, water, ice, woods, towns, the corridor's mask) stays dim.
        val merged = JSONObject(mergeCorridorStyle(darkWorld.toString(), darkCorridor.toString(), tilesUrl, 8, mask))
        for (layer in layers(merged)) {
            val type = layer.getString("type")
            if (type != "fill" && type != "background") continue
            val paint = layer.optJSONObject("paint") ?: continue
            val colour = paint.opt("$type-color") ?: continue
            for (c in colours(colour)) {
                assertTrue("${layer.getString("id")}: $c is bright (luminance ${luminance(rgb(c))})", luminance(rgb(c)) < 0.07)
            }
        }
    }

    @Test
    fun `labels have at least 4,5 to 1 contrast with what they sit on`() {
        val land = rgb(land(darkWorld))
        val water = rgb(paint(darkWorld, "water").getString("fill-color"))
        for (style in listOf(darkWorld, darkCorridor)) {
            for (layer in layers(style)) {
                if (layer.getString("type") != "symbol") continue
                val id = layer.getString("id")
                val ground = if (layer.optString("source-layer") == "water_name") water else land
                for (c in colours(layer.getJSONObject("paint").get("text-color"))) {
                    assertTrue("$id: $c is ${"%.2f".format(contrast(rgb(c), ground))}:1", contrast(rgb(c), ground) >= 4.5)
                }
            }
        }
    }

    @Test
    fun `the route, track and airport labels stand out on the dark map`() {
        val land = rgb(land(darkWorld))
        val water = rgb(paint(darkWorld, "water").getString("fill-color"))
        val colours = RouteColors.DARK
        for (ground in listOf(land, water)) {
            assertTrue("route", contrast(rgb(colours.route), ground) >= 3.0)
            assertTrue("track", contrast(rgb(colours.track), ground) >= 3.0)
            assertTrue("airport label", contrast(rgb(colours.label), ground) >= 4.5)
        }
        assertTrue("the label halo is dark", luminance(rgb(colours.halo)) < 0.05)
    }

    // ---- Helpers ----

    /** [style] with each paint value replaced by null, so only the paint keys are compared. */
    private fun withoutPaintValues(style: JSONObject): JSONObject {
        val copy = JSONObject(style.toString())
        for (layer in copy.getJSONArray("layers").objects()) {
            val paint = layer.optJSONObject("paint") ?: continue
            for (key in paint.keys().asSequence().toList()) paint.put(key, "")
        }
        return copy
    }

    /** [value] as plain Kotlin maps, lists and doubles, to compare JSON by content. */
    private fun plain(value: Any?): Any? = when (value) {
        is JSONObject -> value.keys().asSequence().associateWith { plain(value.get(it)) }
        is JSONArray -> (0 until value.length()).map { plain(value.get(it)) }
        is Number -> value.toDouble()
        else -> value
    }

    /** The feature fields [layer] reads with "get", in its filter, layout and paint. */
    private fun fields(layer: JSONObject): Set<String> {
        val out = mutableSetOf<String>()
        fun walk(x: Any?) {
            when (x) {
                is JSONArray -> {
                    if (x.length() >= 2 && x.opt(0) == "get" && x.opt(1) is String) out += x.getString(1)
                    for (i in 0 until x.length()) walk(x.get(i))
                }
                is JSONObject -> for (k in x.keys()) walk(x.get(k))
            }
        }
        for (part in listOf("filter", "layout", "paint")) walk(layer.opt(part))
        return out
    }

    /** Every "#rrggbb" colour in a paint value (a colour, or an expression that picks one). */
    private fun colours(value: Any?): List<String> = when (value) {
        is String -> if (value.matches(Regex("#[0-9a-fA-F]{6}"))) listOf(value.lowercase()) else emptyList()
        is JSONArray -> (0 until value.length()).flatMap { colours(value.get(it)) }
        else -> emptyList()
    }

    private fun rgb(hex: String): Triple<Int, Int, Int> {
        require(hex.matches(Regex("#[0-9a-fA-F]{6}"))) { "not #rrggbb: $hex" }
        return Triple(hex.substring(1, 3).toInt(16), hex.substring(3, 5).toInt(16), hex.substring(5, 7).toInt(16))
    }

    /** WCAG 2 relative luminance. */
    private fun luminance(c: Triple<Int, Int, Int>): Double {
        fun channel(v: Int): Double {
            val s = v / 255.0
            return if (s <= 0.04045) s / 12.92 else ((s + 0.055) / 1.055).pow(2.4)
        }
        return 0.2126 * channel(c.first) + 0.7152 * channel(c.second) + 0.0722 * channel(c.third)
    }

    /** WCAG 2 contrast ratio. */
    private fun contrast(a: Triple<Int, Int, Int>, b: Triple<Int, Int, Int>): Double {
        val la = luminance(a)
        val lb = luminance(b)
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }
}
