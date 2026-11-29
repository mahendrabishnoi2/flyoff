"""Tests for map_stats.py and corridor_pixels.py --dark on synthetic PNGs.

Run: python3 -I -m unittest discover -s .github/scripts -p 'test_*.py'
"""
import contextlib
import io
import os
import tempfile
import unittest

import corridor_pixels
import map_stats
from test_route_span import HEIGHT, WIDTH, picture, png

DARK_LAND = (0x25, 0x2D, 0x37)  # dark.json's land
DARK_WATER = (0x12, 0x1D, 0x2A)
DARK_ROUTE = (0xE8, 0x30, 0x6F)  # RouteColors.DARK.route
DARK_BORDER = (0x6B, 0x78, 0x89)


def dark_picture(line_from=None, line_to=None):
    """picture() in the dark theme's colours."""
    rows = picture(line_from, line_to, colour=DARK_ROUTE)
    light_land, light_sea = (242, 239, 233), (166, 203, 227)
    return [[DARK_LAND if px == light_land else DARK_WATER if px == light_sea else px for px in row] for row in rows]


class Pictures(unittest.TestCase):

    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.addCleanup(self.dir.cleanup)

    def write(self, name, rows, alpha=True, filter_type=1):
        path = os.path.join(self.dir.name, name)
        with open(path, "wb") as f:
            f.write(png(rows, alpha=alpha, filter_type=filter_type))
        return path


class MapStatsTest(Pictures):

    def test_light_and_dark_maps_are_told_apart(self):
        light, _, _, _ = map_stats.stats(self.write("light.png", picture(40, 160)))
        dark, _, _, _ = map_stats.stats(self.write("dark.png", dark_picture(40, 160)))
        self.assertGreater(light, 0.6)
        self.assertLess(dark, 0.03)

    def test_white_and_black(self):
        self.assertAlmostEqual(1.0, map_stats.stats(self.write("white.png", [[(255, 255, 255)] * WIDTH] * HEIGHT))[0])
        self.assertAlmostEqual(0.0, map_stats.stats(self.write("black.png", [[(0, 0, 0)] * WIDTH] * HEIGHT))[0])

    def test_the_route_is_found_in_both_themes_at_the_same_place(self):
        light = map_stats.stats(self.write("light.png", picture(40, 160), alpha=False, filter_type=0))
        dark = map_stats.stats(self.write("dark.png", dark_picture(40, 160)))
        self.assertEqual((40, 160), light[2:])
        self.assertEqual(light[1:], dark[1:])

    def test_no_route(self):
        self.assertEqual((0, -1, -1), map_stats.stats(self.write("none.png", dark_picture()))[1:])

    def test_max_y_counts_only_the_rows_above(self):
        rows = dark_picture(40, 160)
        for y in range(HEIGHT // 2, HEIGHT):
            rows[y] = [(255, 255, 255)] * WIDTH
        path = self.write("panel.png", rows)
        self.assertLess(map_stats.stats(path, max_y=HEIGHT // 2)[0], 0.03)
        self.assertGreater(map_stats.stats(path)[0], 0.4)

    def test_prints_the_numbers(self):
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            self.assertEqual(0, map_stats.main(["map_stats.py", self.write("p.png", dark_picture(40, 160))]))
        self.assertRegex(out.getvalue(), r"^luminance=0\.0\d\d route=\d+ left=40 right=160\n$")


class DarkCorridorPixelsTest(Pictures):

    def test_counts_only_the_dark_corridor_palette(self):
        rows = dark_picture(40, 160)
        # Borders and their antialiased edges on the dark land: none count.
        for x in range(WIDTH):
            t = x / WIDTH
            rows[0][x] = DARK_BORDER
            rows[1][x] = tuple(round(a + t * (b - a)) for a, b in zip(DARK_LAND, DARK_BORDER))
        self.assertEqual(0, corridor_pixels.count(self.write("world.png", rows), palette=corridor_pixels.DARK_PALETTE))
        for y in range(10, 20):
            for x in range(WIDTH):
                rows[y][x] = (0x7A, 0x61, 0x45) if x % 2 else (0x24, 0x33, 0x28)  # motorway; wood off by 1
        path = self.write("corridor.png", rows)
        self.assertEqual(10 * WIDTH, corridor_pixels.count(path, palette=corridor_pixels.DARK_PALETTE))
        self.assertEqual(0, corridor_pixels.count(path), "the light palette doesn't count dark corridor colours")
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            corridor_pixels.main(["corridor_pixels.py", "--dark", path, "15"])
        self.assertEqual(f"{5 * WIDTH}\n", out.getvalue())


if __name__ == "__main__":
    unittest.main()
