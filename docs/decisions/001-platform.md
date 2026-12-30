# 001 • Native deployment and session ownership

Use iOS and iPadOS 17 as the floor for the RealityKit guided Object Capture path. Choose Swift 5 language mode and an Xcode 16 synchronized project with one local package. SwiftUI owns navigation. ARView provides direct world-tracking control and room furniture interaction. RoomCaptureView owns the RoomPlan lifecycle. A SceneKit viewer provides orbit and wireframe for standalone meshes and should be revisited as the minimum OS evolves.

The app presents one camera owner at a time. Camera completions are scoped to a request ID. A return from the background requires fresh camera ownership. A room's map is a hypothesis until the user checks alignment. Use two-point rigid registration if tracking cannot recover. No cloud identity, database or rendering dependency is required.

Consider a shared ARSession or StructureBuilder only after single-room device trials demonstrate the need. Do not join independently captured coordinate frames without verified registration.
