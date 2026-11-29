"""The dark map theme (app/src/main/assets/style/dark.json) needs nothing more from the
bundled world map than the light style does.

The build keeps only the tile layers and fields flyoff.json reads (shrink_tiles.py), and the
app makes the dark style from flyoff.json by replacing paint values (map/DarkStyle.kt). So
dark.json may only replace paint properties a layer already has, and reading flyoff.json with
them applied must use the same tile layers and fields.

Run: python3 -I -m unittest discover -s tools/basemap -p 'test_*.py'
"""
import copy
import json
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from shrink_tiles import style_usage  # noqa: E402

STYLE_DIR = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "app", "src", "main", "assets", "style")


def load(name):
    with open(os.path.join(STYLE_DIR, name), encoding="utf-8") as f:
        return json.load(f)


def apply_dark(style, dark):
    """style with dark's paint values, as DarkStyle.kt's darkStyle() does; raises on a new property."""
    out = copy.deepcopy(style)
    for layer in out["layers"]:
        for key, value in dark["layers"].get(layer["id"], {}).items():
            if key not in layer.get("paint", {}):
                raise ValueError(f"dark.json sets {key} on {layer['id']}, which has no such paint property")
            layer["paint"][key] = value
    return out


class DarkStyle(unittest.TestCase):
    def setUp(self):
        self.world = load("flyoff.json")
        self.corridor = load("corridor.json")
        self.dark = load("dark.json")

    def test_dark_world_reads_the_same_tile_layers_and_fields(self):
        self.assertEqual(style_usage(apply_dark(self.world, self.dark)), style_usage(self.world))

    def test_dark_json_only_replaces_existing_paint_properties(self):
        layers = {layer["id"]: layer for layer in self.world["layers"] + self.corridor["layers"]}
        for layer_id, values in self.dark["layers"].items():
            self.assertIn(layer_id, layers, f"dark.json names a layer no style has: {layer_id}")
            for key in values:
                self.assertIn(key, layers[layer_id].get("paint", {}), f"{layer_id}: {key}")

    def test_a_new_field_would_be_caught(self):
        dark = {"layers": {"label-city": {"text-color": ["match", ["get", "population"], 0, "#000000", "#ffffff"]}}}
        layers, fields = style_usage(apply_dark(self.world, dark))
        self.assertIn("population", fields)
        self.assertNotEqual((layers, fields), style_usage(self.world))

    def test_a_new_paint_property_is_rejected(self):
        with self.assertRaises(ValueError):
            apply_dark(self.world, {"layers": {"water": {"fill-outline-color": "#000000"}}})


if __name__ == "__main__":
    unittest.main()
