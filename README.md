# LiDAR Studio

A native iPhone and iPad workspace for preparing object meshes, correcting single-room plans and trying furniture at real scale. The app works locally without an account. The camera workflows require supported hardware. **Development build.** Sensor accuracy, physical fit and printability are unverified.

[Project state](docs/PROJECT_STATE.md) · [Specification](docs/SPECIFICATION.md) · [Roadmap](docs/ROADMAP.md) · [Validation](docs/VALIDATION.md) · [Native CI](https://github.com/Alex-Unnippillil/lidar-ios-app/actions/workflows/ios.yml)

## Install from Windows with Sideloadly

1. In [Build IPA for Sideloadly](https://github.com/Alex-Unnippillil/lidar-ios-app/actions/workflows/sideload.yml), choose **Run workflow** on `main`. Only a manual run creates an IPA.
2. When the run succeeds, sign in to [Releases](https://github.com/Alex-Unnippillil/lidar-ios-app/releases) with repository write access. Open the matching **draft** and download `LiDARStudio.ipa`. Leave the release unpublished. The optional checksum file can be compared with `Get-FileHash .\LiDARStudio.ipa -Algorithm SHA256` in PowerShell.
3. Connect the iPhone, trust the computer and open [Sideloadly](https://sideloadly.io/) on Windows. Choose your device, drag in the IPA, enter your Apple Account in Sideloadly and click **Start**. The workflow builds an unsigned device binary. Apple credentials never go into the repository.
4. Follow iOS prompts to trust your developer profile and enable Developer Mode if required. Free provisioning generally needs refreshing every seven days. Keep the same account and app identifier for updates.

## Open the app in Xcode

1. Clone this repository on a Mac. Open **LiDARStudio.xcodeproj** in Xcode 16.4 or newer. Select the **LiDARStudio** scheme. The project links the local StudioCore Swift package. No package downloads or API keys are required.
2. Choose an iOS 17+ iPhone or iPad simulator for offline editing. Press Run. Under **Try an example**, open **Furnished studio** or **100 mm cube**. Each creates an editable synthetic project.
3. For the camera, connect a supported LiDAR iPhone or iPad. In Signing & Capabilities select your Apple team and change the bundle identifier if needed. Enable Developer Mode on the device when prompted. Choose it as the destination, run, and allow camera access when starting a scan.
4. Check **Studio settings** for hardware support, metric or imperial display and photo retention. Each capture type checks its own requirements. Settings and saved projects are local. Simulator tests cannot validate camera behavior.

## Workflows

### Object to STL

Choose **Scan object → LiDAR mesh**, aim at a stationary object, set the scan box and adjust its size. Circle slowly, including high and low angles. The angle counter reports viewpoints only. The crop keeps complete triangles and may leave open edges. Check the base and underside.

For detailed photography choose **Guided photos**, adjust the detection box and capture overlapping passes in even light. Start a new guided pass for another orientation only when the framework permits it. Reconstruct on device at reduced detail. A completed image set can be rebuilt from Projects after interruption. Cancel discards the in-progress set.

Alternatively choose **Import STL** for binary STL in millimetres, Z up by default. In **Inspect** rotate the untextured mesh and review topology. In **Prepare**, trim the support, compare with the source, clean, weld or smooth conservatively and check scale against a ruler. Review gaps and thin features after every change. In **Export**, select axes and origin, check build dimensions and share the STL. Confirm millimetres in the slicer. The format has no standard units or textures. The default maps (x,y,z) to (x,−z,y) and translates the minimum corner to zero.

### Room to plan

Choose **Scan a room**, follow the RoomPlan guidance around every wall and opening, and finish processing. In **Plan**, tap a wall or use **Select** to correct its length. The first endpoint stays fixed. Adjacent corners move and openings retain their fractional positions. Manual corrections get an asterisk. Undo and redo in the toolbar. **3D** uses the edited plan with orbit, top view and wall visibility. Room details show the room label, openings, history and references.

Share a vector PDF, SVG or USDZ. Print at **100%** and check the scale bar. Page fitting changes physical scale. The 3D design uses procedural walls with openings and simplified furniture. The app keeps one story per project. Curved walls use straight approximations, wall thickness is assumed to be 100 mm and unresolved openings are omitted from 3D.

The SVG below was exported from the bundled synthetic room.

![A 20.60 square metre example lounge at 1 to 50 scale, with a window, doorway and furniture footprints](docs/example-plan.svg)

### Layout and measurement

Open a room and tap **Add**. Choose a catalog item or import a trusted static USDZ with self-contained PNG/JPEG textures, up to 32 MiB. Review the detected model dimensions. Tap an item or use **Select** to search by furniture name or wall number. Drag to move, adjust yaw, snap to a wall, duplicate, delete or explicitly change scale. The plan shows distances between rotated rectangular footprints and to continuous walls. A warning includes touching and overlap. Check cavities, door swings and overhead clearance separately.

In **Measure**, tap two plan points and optionally enter a tape reference. Old readings carry the revision in which they were recorded. In **Live AR**, align to a saved map or mark the two floor corners of a known wall in order. Check wall traces before accepting alignment. Select a placed item and use **Move here** or rotate it. **Save** commits the live session. Treat AR distances as estimates.

## Storage and limitations

- Each project stores its original mesh or room, current and previous edits, and referenced assets. The gallery menu supports rename, duplicate, swap with the previous save, and delete. **Clear unused imports** keeps models used by any retained revision. Deleting a project permanently removes its package.
- Completed photo inputs, checkpoints and textured model are discarded by default after the editable mesh is saved. Enable retention before capture to keep them. Temporary incomplete sets can be discarded in Projects. A saved room may contain an AR world map. Device backups may include projects.
- Up to 300,000 triangles and one million vertices per working mesh. The source for LiDAR is the selected, cropped mesh. ARKit scene meshes can be coarse or incomplete. No automatic hole filling, multi-pass LiDAR registration or volumetric fusion. Large intersection searches can stop at a work limit. The editor reports incomplete checks.
- Imported USDZ models render in the app. Exported room USDZ uses their dimension envelopes. Catalog geometry is original procedural content, documented in [asset notes](docs/decisions/003-assets.md). The default pass criteria concern mesh topology only.

## Test and build

```sh
swift test
swift run Calibration /tmp/calibration.stl
python3 scripts/check_stl.py /tmp/calibration.stl
xcodebuild -project LiDARStudio.xcodeproj -scheme LiDARStudio \
  -configuration Debug -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
```

SwiftPM tests and the independent STL reader also run on Linux with Swift 6.1.2 and Python 3. To exercise the UI, select a simulator and use Product → Test. The device build above is unsigned. Distribution requires separate signing, archive and hardware validation.
