# LiDAR Studio • product and engineering specification

## Release boundary

A local iPhone and iPad workspace for (1) examining an object in a slicer, (2) correcting a single room and printing a measured plan, and (3) trying furniture in that plan and in the physical room. No account, backend, subscription or analytics. Viewing, the included synthetic examples and binary STL import remain useful without camera access. Each camera mode must explain unavailable capabilities and get permission only on entry. Any unresolved gate in [validation](VALIDATION.md) limits claims for this release.

## Platform decision

Use a native SwiftUI app, iOS/iPadOS 17 minimum for the guided object workflow, Swift 5 language mode, Xcode 16+ project, Foundation-only SwiftPM core. No remote packages. UIKit bridges host Apple session views and the share sheet. SwiftUI and RealityKit views are disposable projections, never the source of record. Build for phone and tablet. Mac Catalyst, native macOS capture, visionOS and multi-room merging are outside this target. macOS runs the portable package and Xcode. Catalyst can process RoomPlan results separately. A Mac photogrammetry companion is deferred until comparative trials show that geometry warrants it.

| Path | Required gate | When unavailable |
|---|---|---|
| Gallery, STL, synthetic examples, editing | iOS/iPadOS 17 | macOS/Linux exercise only the model and tests |
| Object LiDAR | world tracking and ARKit scene mesh, camera consent | import STL or open example. Check depth independently before use |
| Room | RoomCaptureSession.isSupported, camera | edit a saved room or sample |
| Guided images | ObjectCaptureSession.isSupported, camera | LiDAR or import |
| Local reconstruction | PhotogrammetrySession.isSupported | keep interrupted inputs available. Use only reduced detail on iOS |
| Live furniture | world tracking, camera, aligned frame | retain plan-space editing, show alignment state |

API review on 2026-12-30 used Apple documentation for [RoomPlan](https://developer.apple.com/documentation/roomplan), [room capability](https://developer.apple.com/documentation/roomplan/roomcapturesession/issupported), [mesh geometry](https://developer.apple.com/documentation/arkit/armeshgeometry), [depth projection](https://developer.apple.com/documentation/arkit/displaying-a-point-cloud-using-scene-depth), [guided capture](https://developer.apple.com/documentation/realitykit/objectcapturesession), [reconstruction capability](https://developer.apple.com/documentation/realitykit/photogrammetrysession/issupported), [iOS detail levels](https://developer.apple.com/documentation/realitykit/photogrammetrysession/request/detail), [privacy reasons](https://developer.apple.com/documentation/bundleresources/app-privacy-configuration/nsprivacyaccessedapitypes/nsprivacyaccessedapitypereasons). Validate against the SDK using the device build in CI. No local Apple SDK on the initial host.

## Dependencies and data flow

```text
SwiftUI gallery + exclusive capture presentation
  ├── Apple capture adapters → StudioCore value types
  ├── object / room editors → pure geometry + writers
  └── ProjectStore actor → per-project packages
StudioCore ← XCTest fixtures + Calibration CLI → independent STL reader
```

```text
AR mesh snapshots → region selection ─┐
guided images → reduced USDZ → mesh ─┼→ source + working mesh → crop / repair → report → STL mm
binary STL → inverse unit transform ─┘
RoomPlan → captured JSON + optional map → projected room → versioned edits → plan → PDF / SVG
                                               ↕                           ↘ 3D / USDZ
                                  catalog / USDZ placements → clearance + aligned AR
```

### Frames and ownership

ARKit camera looks down local −Z, Y up, right handed. An unrotated depth image uses pixel y down. Scale intrinsics to depth resolution before unprojection, then map (x,−y,−depth) through the frame pose. Keep depth guidance distinct from surface triangles. Multiply local column vectors by anchor-to-world once. Project frame equals that capture's initial world, gravity up, metres. Never merge independent worlds based on apparent orientation. Room-local surface transforms precede plan projection (x,z), increasing screen y with +z. Floor elevation is independent of story. Rotate a floor-contact furniture model about +Y in radians after normalization and explicit scale, then translate. A physical re-entry needs a valid world map alignment or a manual transform, never reinterpret saved coordinates as current camera coordinates. Meshes from files use their own project origin. The STL boundary alone converts metres to millimetres and may rotate to Z up using (x,−z,y), a proper rotation. A reflection requires reversing winding. Display units never change persisted coordinates.

### Records and recovery

- `Sources/StudioCore/Models.swift` defines indexed Float32 positions with UInt32 triangles and Double plan coordinates. Frame, provenance and derived information belong to the containing project. Compute normals, bounds and validation from the selected revision to avoid stale reports.
- Each project has a UUID, schema, name, creation/update instants, environment, source type, revision pointer, frame, pipeline and output conventions. Manifest is the commit point. Install immutable source files before publishing the first manifest. Replace edits atomically and preserve a previous revision. Bound file sizes, reject malformed counts, paths and nonfinite coordinates. Never silently overwrite a newer schema. Isolate damaged projects from the gallery.
- A room holds wall endpoints, heights and IDs, openings with optional parent IDs, centers, heights and sills, floor polygon and elevation, a story, revision, history, placements and measurement references. Preserve classification confidence separately. Furniture records include asset ID, local file, canonical dimensions, licence and verification, center, yaw and scale. A measurement uses plan endpoints, date, room revision and optional user reference. Unknown empirical uncertainty stays unknown.
- One exclusive full-screen camera owner per scene. Idle → permission → scanning or live placement → processing → editor. Cancel tears down ownership. Background interruption ends live use, and the user restarts or relocalizes. Preserve completed image sets across interrupted reconstruction and allow explicit discard. Never log room imagery or geometry. Retain projects in local Application Support until deletion. Provide a deliberate cleanup path for replaceable data.

## Acceptance journeys

1. **Object.** Guide the operator around a stationary, textured object. Keep the latest owned geometry per anchor, deleting removed anchors. Reject unsupported buffer layouts and cap retained bytes. Choose and crop a region, inspect the underside, isolate background and support, compare conservative repairs with the source and undo. Never fill intentional gaps automatically. Inspect topology, components, intersections, winding, envelope and scale. Share a streamed binary STL. A 0.1 m cube must reopen as 100 mm along each axis under an independent parser. Inspect real captures in a slicer before manufacturing. A topology check cannot assess minimum thickness, support, overhangs or material.
2. **Room.** Finish or cancel a guided RoomPlan pass. Preserve raw framework output alongside the model. Resolve opening parentage via IDs or unambiguous spatial evidence. Preserve angles, concavities and unresolved boundaries. Report area only for defensible footprints. Edit a wall, inspect propagated opening and endpoint geometry, undo, redo and reopen. 2D, 3D and vector exports must use the same revision. Include units and scale, check PDF at actual size and compare a reference line. Flag inferred wall thickness and missing data.
3. **Interior.** Select catalog furniture or a bounded, scoped USDZ import. Inspect normalized dimensions and origin. Place, rotate, snap, duplicate, resize explicitly, undo and delete. Persist the layout. Recompute plan clearances from oriented footprints, including overlap, after edits. Distinguish conservative footprint clearance from exact surface distance. Report user references separately. Verify placement against a physical baseline after alignment. Detect loss of tracking and support manual retry.
4. **Resilience.** Deny camera, background during capture, interrupt a save, remove an asset, exceed the storage guard and try corrupt input. Retain existing projects, disclose errors and offer a path back. Respect Dynamic Type, VoiceOver names, contrast, reduced motion and system keyboard/sheet behavior. Check both size classes.

## Budgets and accuracy

Initial targets are 60 Hz preview, 30 Hz under load, cancellation feedback within 250 ms and bounded memory with no retained stream of ARFrames. Limit one working object to 300,000 triangles and 1,000,000 vertices. Separate acquisition cadence, preview LOD, reconstruction throughput, editor measurements and full export. Start with CPU geometry on owned buffers. Evaluate a 256 MiB sparse fusion prototype only after overlap tests demonstrate a need, with licence, native build, measured deviation and memory gates. Defer aggressive smoothing, hole inference and decimation until surface-deviation limits can be established. Record p50/p95 frame times, peak RSS, storage, temperature state, battery and failure rates on two device tiers. Separate capture, alignment, editing and serialization errors. See [validation](VALIDATION.md) for the evidence plan.
