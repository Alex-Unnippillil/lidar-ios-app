# Project state

**Tested application revision** • [2662fd7](https://github.com/Alex-Unnippillil/lidar-ios-app/commit/2662fd79a9e6e8b5fececf6141fa3bf430a33826) on `main`. Documentation updates may follow a code revision. Check `git status -sb` and `git log -3 --oneline` on resumption. [Passed CI run](https://github.com/Alex-Unnippillil/lidar-ios-app/actions/runs/52851139873) · [validation record](VALIDATION.md).

**Current scope** • Local iPhone and iPad application, minimum 17. No distribution submission. All 33 portable tests and both iPhone UI tests passed. The unsigned iOS Debug build succeeded. Independent tools read the synthetic STL and USDZ. The camera workflows need hands-on validation.

| Area and entry points | Specified | Implemented | Automated verification | Physical verification and remaining gate |
|---|---|---|---|---|
| Foundation, App/StudioController and StudioCore/ProjectStore | Yes | Local gallery, settings, file recovery, duplicate, previous save and deletion | 7 storage tests and a simulator relaunch | Open. Test capacity and termination on device |
| Hardware, LiDARStudio/Capture | Yes | LiDAR ROI, RoomPlan capture, guided images, local reduced reconstruction | 8 capture tests on synthetic data, Apple SDK compilation | Blocked by hardware. Test permissions, tracking, coverage and reopening |
| Object editor, StudioCore/Objects | Yes | Preview, diagnostics, crop, conservative repair, scale, STL | 8 geometry tests, independent reader and slicer | Open. Compare actual scans and printed sample. No automatic fusion or feature-preserving full-mesh decimation |
| Plan and design, StudioCore/Rooms and LiDARStudio/Rooms | Yes | Editable wall geometry, plan and 3D, vector and USDZ export, catalog, measurements | 10 room tests, simulator furniture placement and reopening, OpenUSD and SVG checks | Open. Verify printed plan, missing openings, asset loading and measured room |
| Alignment, Capture/LiveDesignView | Yes | Saved-map marker, retry, manual two-point alignment, selection and floor raycasts | Registration math only | Blocked by hardware. Confirm map recovery, occlusion, lighting and real clearances |
| Performance and usability | Yes | Partial. Capped storage, preview budgets, thermal response, error and cancellation paths, guidance and controls | Input and work-limit fixtures | Open. Instruments, VoiceOver, contrast, large text, iPad and long sessions |
| Release | Yes | Shared scheme, privacy manifest, CI, setup and handoff | Unsigned build | Blocked by signing, device validation and distribution review |

**Next physical step** • Open `LiDARStudio.xcodeproj` on a Mac, select a development team and run on a LiDAR device. Check permission denial and recovery, capture a measured matte object, open the STL in a slicer and record the observations in a private copy of [field-trials.csv](field-trials.csv). Then scan a known room, close and reopen, and exercise both map and manual alignment using [the protocol](VALIDATION.md). No actual room or object data belongs in git.

**Scope decisions** • Single-room only. No cloud service or Mac reconstruction companion. Raw AR camera frames are not retained. A paused photo set can be resumed after a completed image pass. Other interruptions require restarting capture. All precision, energy, thermal and manufacturing claims remain open.
