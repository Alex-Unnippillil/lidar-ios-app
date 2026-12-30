# 002 • Preserve measured data and bound computation

Use indexed Float32 meshes in metres with Double intermediates for plan math and diagnostics. Keep vertices out of JSON. LSM1 uses little-endian counts, packed xyz and UInt32 indices. Initial payloads may be hard links to the original. Every subsequent save creates a new file, then atomically swaps the manifest. Retain current, previous and source. This supports recovery without copying whole photo sets on every edit.

Use Apple's scene mesh for rapid capture. Raw depth only helps target the scan volume. Photogrammetry is a separate route for guided images, with reduced detail on iOS. A crop removes crossing faces. Welding nearby vertices can collapse details, so the user controls that tolerance. Hole closure, remeshing and full surface simplification require measured error bounds. Never manufacture a bottom face.

Export deterministic binary STL in mm using a proper rotation and recomputed normals. Use numerical topology checks as diagnostics. The independent reader and slicer gate concern file geometry. Sensor accuracy and print success require different experiments.
