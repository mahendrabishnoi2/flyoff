"""Is the map light or dark, and where is the route? (stdlib only)

For the dark map theme's checks: the mean relative luminance (WCAG, 0 for
black to 1 for white) of a screenshot's rows above max-y (the map above the
panel), and the route's pixels there: how many, and the leftmost and rightmost
x. The route is found as route_span.py finds it (#c2185b, 40 per channel),
which takes in the dark theme's lighter route (#e8306f) too, so the route's
place can be compared across a theme switch to show the camera stayed.

Usage: python3 -I map_stats.py <file.png> [max-y]
Prints "luminance=0.034 route=1234 left=100 right=900" (left and right are -1
when there is no route).
"""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))  # -I leaves it off sys.path
from png_colours import pixels  # noqa: E402
from route_span import ROUTE, TOLERANCE  # noqa: E402


def _linear(v):
    c = v / 255
    return c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4


LINEAR = [_linear(v) for v in range(256)]


def stats(path, max_y=None):
    """(mean luminance, route pixels, leftmost route x or -1, rightmost route x or -1)."""
    total = 0.0
    n = route = 0
    left = right = -1
    r0, g0, b0 = ROUTE
    for y, (row, ch) in enumerate(pixels(path)):
        if max_y is not None and y >= max_y:
            break
        for x in range(len(row) // ch):
            i = x * ch
            r, g, b = row[i], row[i + 1], row[i + 2]
            total += 0.2126 * LINEAR[r] + 0.7152 * LINEAR[g] + 0.0722 * LINEAR[b]
            n += 1
            if abs(r - r0) <= TOLERANCE and abs(g - g0) <= TOLERANCE and abs(b - b0) <= TOLERANCE:
                route += 1
                left = x if left < 0 else min(left, x)
                right = max(right, x)
    return (total / n if n else 0.0), route, left, right


def main(argv):
    if len(argv) not in (2, 3):
        print(__doc__, file=sys.stderr)
        return 2
    luminance, route, left, right = stats(argv[1], int(argv[2]) if len(argv) == 3 else None)
    print(f"luminance={luminance:.3f} route={route} left={left} right={right}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
