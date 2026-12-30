# AIcad To-Do & Roadmap

**Project location:** `/Users/rwilson/Dropbox/dev/AIcad/`

## Completed
- [x] Native M1 macOS SwiftUI + SceneKit GUI (`AIcad.app`) powered by OpenSCAD
- [x] Auto-load Grok API key from `~/.ssh/openAI.keys` (`grok key:`), live SSE streaming (thoughts + OpenSCAD code), spinner, ticking timer, and Cancel button
- [x] Automatic visual self-review (sends 3D render back to Grok) + manual **Review Render** button
- [x] Permanent OpenSCAD best practices in Grok's system prompt (cubic Bézier + `rotate_extrude`, continuous `polyhedron()` over stacked `hull()` slices, clean fillets/parametrization)
- [x] Smooth curved-surface shading in the 3D viewport (while keeping sharp edges crisp)
- [x] Local HTTP IPC server on `127.0.0.1:47821` for Grok Bot control & PNG snapshots
- [x] Persistent infinite undo/redo + full chat/project context saved in `.aicad.json` beside `.scad`
- [x] External 3D model import for add/subtract (`File → Import Model… ⌘I` + drag-and-drop: `.stl`, `.obj`, `.3mf`, `.off`, `.amf`, `.svg`, `.dxf`)
- [x] Color-coded glowing 3D laser dots (red, green, blue, yellow, cyan, magenta, orange) + macOS bell chime + **Looks Good / Undo & Adjust** confirmation bar
- [x] Multi-tab object workspaces (`+`, rename, duplicate, close) with automatic `parts/<slug>.scad` cross-tab reuse (`Cat`, `Cow`, `Cow minus Cat` verified)

## In Progress Now
- [ ] **Movable laser dots with explicit Done button:** click/drag to reposition a laser dot across the 3D surface while orbiting freely, and only send to Grok when you click **Done**
- [ ] **Multi-color tab overlay + Mouse Hand drag-to-place:** overlay another tab in a contrasting translucent color, drag/rotate/scale it with the mouse, and send the exact `translate/rotate/scale` straight back to Grok
- [ ] **Full tab min/max bounds** passed to Grok for accurate first-try cross-tab alignment
- [ ] **More 3D scanner formats in File → Import Model… (`⌘I`):** `.ply` (ASCII & binary), `.usdz` (Apple ModelIO), and `.glb`/`.gltf`
- [ ] **2D CAD / AutoCAD `.dxf` & 3D-to-2D Inference Engine (standalone module):**
  - Wire-EDM-ready AutoCAD R2000 `.dxf` writer (true `CIRCLE`, `ARC`, `LINE`, `LWPOLYLINE` entities)
  - Laser-dot auto-centering & snapping (exact hole center, shaft/boss center, mating plane, bolt circle / PCD)
  - Cross-tab 3D-to-2D point-touching constraint solver + bolt-hole collision checker
  - Classic AutoCAD **green-on-black** 2D CAD view + matching-size motor & transmission test pair

## Up Next
- [ ] **Integrate the 2D CAD / DXF & 3D-to-2D Inference Engine into `AIcad.app`:**
  - Native 2D green-on-black CAD viewport tab mode inside `AIcad`
  - AI commands to fix/center user laser dots on holes, bores, mating faces, and bolt circles
  - Cross-tab Motor + Transmission → inferred 2D Adapter Plate workflow with 3D sandwich preview
- [ ] **Full Export Menu (`File → Export…`):**
  - 2D: `.dxf` (wire EDM / AutoCAD), `.svg`, and **1:1 scale printable `.pdf`** shop-floor check sheet
  - 3D: `.stl` (existing), `.3mf`, `.obj`
  - Optional future CNC tier: `.step` / `.stp` via FreeCAD or OpenCASCADE
- [ ] **Polish & Docs:** update `README.md` with all new features, shortcuts, and IPC endpoints
