"""Read a Swift-produced test cube independently, using only the standard library."""
import math
import struct
import sys
from pathlib import Path

data = Path(sys.argv[1]).read_bytes()
count, = struct.unpack_from("<I", data, 80)
assert count == 12 and len(data) == 84 + count * 50
points, volume = set(), 0

def cross(a, b):
    return [a[i-2]*b[i-1] - a[i-1]*b[i-2] for i in range(3)]

def dot(a, b):
    return sum(x*y for x, y in zip(a, b))

for face in struct.iter_unpack("<12fH", data[84:]):
    n, a, b, c = [face[i:i+3] for i in range(0, 12, 3)]
    points.update((a, b, c))
    assert math.isclose(dot(n, n), 1.0, abs_tol=1e-6)
    assert dot(n, cross([x-y for x,y in zip(b,a)], [x-y for x,y in zip(c,a)])) > 0
    volume += dot(a, cross(b, c)) / 6

assert len(points) == 8
for axis in zip(*points):
    assert min(axis) == 0 and math.isclose(max(axis), 100, abs_tol=1e-4)
assert math.isclose(volume, 1_000_000, abs_tol=0.01)
print("100 × 100 × 100 mm, 12 outward faces, 1,000,000 mm³")
