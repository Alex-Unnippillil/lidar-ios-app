# 003 • Catalog geometry and export

The six procedural catalog designs are built from boxes defined in `Sources/StudioCore/Rooms/Architecture.swift`. No third-party model or texture is bundled. The original procedural model geometry is designated [CC0 1.0](https://creativecommons.org/publicdomain/zero/1.0/). This designation concerns only those six models. User imports remain under their own licences.

| Model | Width × height × depth (m) |
|---|---|
| Sofa | 2.10 × 0.82 × 0.90 |
| Coffee table | 1.10 × 0.40 × 0.65 |
| Chair | 0.48 × 0.86 × 0.52 |
| Desk | 1.40 × 0.75 × 0.70 |
| Double bed | 1.52 × 0.98 × 2.10 |
| Sideboard | 1.65 × 0.90 × 0.42 |

Tests compare all parts against canonical extents and floor contact. Verified catalog scale means the digital geometry agrees with these numbers. No connection to a commercial product is implied.

Load a user USDZ through RealityKit. Measure recursive visual bounds including the root transform and translate to the horizontal center and floor. Validate actual dimensions before relying on them. Support trusted, static, correctly oriented assets. The preview retains real geometry. The portable [USDZ](https://openusd.org/release/spec_usdz.html) writer packages an aligned USDA root with geometric envelopes for user imports to avoid embedding private files. Review the emitted scene on Apple hardware before release.
