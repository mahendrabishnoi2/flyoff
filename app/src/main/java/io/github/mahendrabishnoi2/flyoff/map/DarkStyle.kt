package io.github.mahendrabishnoi2.flyoff.map

import org.json.JSONObject

/**
 * The dark "cockpit" map theme (Milestone 6): paint values by layer id that replace the light
 * ones of [STYLE_URI]'s flyoff.json and [CORRIDOR_STYLE_ASSET]'s corridor.json. One file for
 * both, applied by [darkStyle], so the dark map can't drift from the light one: it has the same
 * layers, filters and tile fields, and a test fails if a coloured layer has no dark value.
 */
const val DARK_STYLE_ASSET = "style/dark.json"

/**
 * [style] (flyoff.json or corridor.json) in the dark theme: each paint value that [dark]
 * (dark.json) gives for one of its layers replaces the light value. Everything else stays as it
 * is. Entries for layers [style] doesn't have are skipped, as dark.json covers both files.
 *
 * Only paint properties the light layer already has may be replaced, so the dark map draws
 * nothing new and the bundled world map needs no other data.
 */
fun darkStyle(style: String, dark: String): String {
    val out = JSONObject(style)
    val overrides = JSONObject(dark).getJSONObject("layers")
    val layers = out.getJSONArray("layers")
    for (i in 0 until layers.length()) {
        val layer = layers.getJSONObject(i)
        val id = layer.getString("id")
        val values = overrides.optJSONObject(id) ?: continue
        val paint = layer.optJSONObject("paint") ?: JSONObject()
        for (key in values.keys()) {
            require(paint.has(key)) { "dark.json sets $key on layer $id, which has no such paint property" }
            paint.put(key, values.get(key))
        }
    }
    return out.toString()
}

/**
 * The style a map shows. [json] is the style to load (the dark world, or the world merged with a
 * downloaded corridor, light or dark), or null for the bundled light [STYLE_URI]; [dark] picks
 * the colours of what Flyoff draws on it ([RouteColors]); [corridor] says it shows a corridor.
 */
data class MapStyle(val json: String?, val dark: Boolean, val corridor: Boolean) {
    // The JSON can be large: a short description, not the whole style, in logs and crash reports.
    override fun toString() = "MapStyle(dark=$dark, corridor=$corridor, json=${json?.length ?: 0} chars)"

    companion object {
        /** The bundled light world map. */
        val LIGHT = MapStyle(json = null, dark = false, corridor = false)
    }
}
