# Implementation and release gates

Work flows from shared contracts into independent geometry, capture and editing paths. Integration and hardware gates are separate. See [project state](PROJECT_STATE.md) and [validation](VALIDATION.md) for current evidence.

At `2662fd7` the native app compiles for iOS. The portable foundation, synthetic checks and simulator journeys have passed. Milestones 2–6 have device implementations awaiting physical validation. Resource and usability work in 7–8 is partial. Signing and distribution in 9 remain open.

| Milestone | Depends on | Implementation | Exit evidence and risk |
|---|---|---|---|
| 0 • Feasibility | repository | inspect tools, API limits, choose single room, write specification | confirm SDK build and actual capability probes. No local Xcode |
| 1 • Foundation | 0 | StudioCore models, ProjectStore, gallery, permission routing | atomic write, old schema, damaged input, interruption tests. Inspect native navigation |
| 2 • Hardware | 1 | Capture adapters, mesh snapshots, RoomPlan, image reconstruction | test loss, interruption, missing data and thermal load on device early |
| 3 • Object | 1, 2 for real scans | Objects, calibration CLI, editor and STL sharing | parser, topology fixtures, known object and slicer. Test sparse/reflective surfaces and overlap before fusion |
| 4 • Room | 1, 2 for real scans | Rooms, floor projection, correction, PDF/SVG and 3D | irregular topology, unresolved openings, revision equality, measured room |
| 5 • Design | 4 | asset catalog, import, placement, distance and reference tools | rotated footprints, hierarchy, save/reopen, physical object check |
| 6 • Alignment | 2, 5 | world map, tracking and fallback | move device, reopen, retry, verify frame residual. Multi-room deferred |
| 7 • Resource limits | 3–6 | bounded input, cancellation, disk guard, checkpoints, preview sampling | Instruments under memory pressure, interrupted jobs on two device tiers |
| 8 • Usability | 3–7 | guidance, settings, gallery, errors, accessibility | walkthroughs in light/dark, large type, VoiceOver, landscape, phone/tablet |
| 9 • Release | 8 | CI, privacy manifest, signing and release notes | successful signed archive, privacy review, validation record. No store upload requested |

Before extending the scope, compare reduced photogrammetry and the cropped LiDAR mesh on the same measured parts. Assess a Mac companion only if the detail gap is demonstrated. Evaluate StructureBuilder only with verified common coordinate frames and separate story elevations. Effort estimates await these feasibility results.
