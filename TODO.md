# AIcad To-Do List

## Completed
- [x] **Interruptible Multi-Step AI Agent Loop, Geometry Inspector Tools & Coordinate with Grok Bot** — red Stop button + type-to-interrupt Send (`aiRunToken` cancellation safety, `POST /ai/stop`); 6-step Measure -> Build -> Inspect -> Fix agent loop with automatic compile-error self-fix and 4-view visual verification; native 256-slab `measure_part` (6-face open-bore/shaft/flange detector + cross-section slices) and sandboxed read-only Python 3 `run_geometry_script` (8s timeout, `read_stl()` preloaded); **Coordinate with Grok Bot** button (`GrokBotBridge.swift` HMAC-SHA256 signed webhook + `POST /chat/assistant` IPC) so internal AI and Grok Bot work as a team (`AIAgentLoopAndToolsTests`).
- [x] **Right-Click Modal: Set Pin / Laser Dot or Drill a Hole** — right-clicking a part opens the modal with a chooser at the top; Drill a Hole offers diameter (M6/M8/M10/M12 clearance presets), Through/Blind, Normal/X/Y/Z axis (normals within 3° snap to cardinal), and X/Y/Z center fine-tuning, with a live translucent drill-cylinder preview; through cutters extend 4 mm past both ends, blind cutters start 2 mm outside the entry face; multiple holes share one `// aicad-drilled-holes` difference() (inside part-transform wrappers in local frame); ⌘Z undo; POST /hole/drill
- [x] Laser-dot Label Picker (cross-tab Existing dropdown + custom typing), same-name multi-part pairing with 1-click Kabsch/Umeyama \`Align Parts\` (+ Match Scale & undo), right-click surface/dot Fine-Tune & Naming floating modal, grab-to-drag laser dots, and grab-to-rotate/slide/resize selected parts on the GPU without hijacking background camera orbit (\`PairedDotAlignment.swift\`, \`LaserDotModalView.swift\`, \`POST /pin/align\`, \`PairedDotAndGrabTests\`).
- [x] **Selected-Part Keyboard Move / Rotate / Resize + Side Parts Hide/Show** — clicking a part (or its pill) opens the compact **Selected Part** HUD with Slide (M) / Rotate (R) / Resize (S) mode pills, Free/X/Y/Z axis pills (X/Y/Z in Rotate, with -90°/+90°), live delta readout, Apply to Code and Reset Transform. Arrow keys (PgUp/PgDn = Z) slide (1 mm, shift 5, option 0.2, cmd 0.1), rotate (5°, shift 15°, option 1°, cmd 90°, [ / ] for ∓90°), or resize around the part's own bounding-box center (5%, shift 10%, option 1%, cmd 0.5%); Esc clears/deselects. Pending transforms are applied directly to the part's SceneKit node (instant, no OpenSCAD render); Apply to Code writes an idempotent aicad-part-transform multmatrix wrapper (updated, not nested, on repeated applies), records undo, and re-renders to the identical position. Keyboard priority: laser dot > overlay > selected part. New side **Parts** strip lists assembly parts with eye Hide/Show toggles (click a name to select, Show All), stays usable during laser-dot placement, and hidden parts are skipped by laser-dot hit-testing so clicks reach the part behind. IPC: POST/GET /part/transform (part, mode, axis, step, direction, dx/dy/dz/rx/ry/rz/scale, apply, reset, hidden, showAll); GET /status includes partTransform and hiddenParts.
- [x] **Permanent AI rule: Coaxial Mating & Imported-Part Orientation** — AI never assumes an imported .obj/.stl is upright, scaled, or axis-aligned; before mating a bored part onto a shaft/spline it finds the shaft axis (find_spline) and the bore axis, rotates the bore coaxial with the shaft (small opening to the transmission face, large opening outward), scales to the mating flange/pilot diameter, and verifies from side + end views.
- [x] **Laser Dot Arrow-Key Nudging & X/Y/Z Axis Locks** — any staged laser dot (AI-placed or manual, surface or floating) supports arrow-key nudging (default 1 mm, ⇧ 5 mm, ⌥ 0.2 mm, PgUp/PgDn Z) with `[Free] [X] [Y] [Z]` axis-lock pills and live 0.1 mm `(X, Y, Z)` readout in the bottom Laser Dot bar; nudged coordinates stay exact on `Done ✓` (IPC: `POST /pin/nudge`).
- [x] **CT-Scan Cross-Section Slicer & Spline/Shaft-Tip Finder (`find_spline`)** — wired `CTSectionSlicer`, `SplineMapper`, and `SplineFinder` off-main-thread into AIcad (`find_spline` AI action + `POST /analyze/spline` IPC) with mandatory AI prompt rule so AI measures real male/female splines, tooth counts, diameters, engagement depth, and exact protruding tip centers instead of guessing from bounding boxes.
- [x] **Assembly Per-Part Alpha/Opacity Slider + Color Picker** — click any part in a multi-part Assembly tab or Overlay view to select it and open a compact **Part Appearance** HUD (kept fully inside the viewport): part name + picker pills, opacity slider (5–100%), `100%` / `35%` / `15%` presets, CAD color swatches + macOS ColorPicker, and `Reset All` (opacity + colors). Each part is its own named `SCNNode` built from its OWN closed mesh, so making one part see-through never opens a hole in the touching part. Newly created Mockup tabs are auto-selected; chat Send button bottom clipping fixed. IPC: GET /parts/opacity, POST /parts/opacity (`part`, `alpha`, `color`), POST /parts/appearance, POST /parts/select, POST /parts/opacity/reset
- [x] Native macOS SwiftUI + SceneKit GUI wrapping OpenSCAD (`--enable=manifold`) with live SSE streaming, spinner/timer, Cancel, and Visual Self-Review
- [x] Permanent OpenSCAD best-practices prompt (Bézier + `rotate_extrude`, smooth shading, manifold solids)
- [x] External model import (`File → Import Model… ⌘I`, drag-and-drop): `.stl`, `.obj`, `.3mf`, `.off`, `.amf`, `.svg`, `.dxf`, `.ply`, `.usdz`, `.glb`/`.gltf`
- [x] Color-coded glowing laser dots with movable placement + **Done ✓** confirmation, plus **open-space 3D crosshair dots** (`snap_to_surface: false`) for hollow bores/splines
- [x] AI-placed laser dots (`place_pin`) with nearest-triangle surface snapping and human-readable chat explanations
- [x] Multi-tab object workspaces (`parts/<slug>.scad` reusable modules) + AI `create_tab` (multi-action) + permanent mechanical-CAD rules
- [x] Multi-color tab overlay + **Move Overlay** hand drag, X/Y/Z axis locks, arrow-key nudging, and full tab min/max bounds
- [x] **File → Open Recent** submenu + **Enter** to submit in chat (`⇧↩` newline)
- [x] Standalone pure-Swift `AIcad2D` AutoCAD R2000 (`.dxf`) wire-EDM engine & matched NEMA-23 motor + planetary transmission STLs
- [x] Local git repository initialized on `main` with API-key/secret `.gitignore` & pre-commit scanning
- [x] **Temporary Mockup Tabs with Interactive Confirmation (`[Yes] [No] [Other comments]`)**
  - Let the AI create a temporary `Mockup` tab to visually confirm mating orientation, face selection, or rough layout, ring the bell, and show an inline **`Is this right? [Yes ✓] [No ✗] [Other comments…]`** bar (auto-cleaning or promoting the temp tab on approval)
- [x] **Clickable Multiple-Choice AI Question Buttons in Chat** — AI ask_question with options / allowOther renders buttons inside the AI bubble; clicking records selectedOption and sends the choice to AI (POST /question/answer, POST /question/other)
- [x] **Hide OpenSCAD Code Behind the Menu** — code panel removed from the main window; View → Show OpenSCAD Code (⌥⌘C) opens an editable sheet with Apply & Re-render (GET/POST /code/panel)
- [x] **Single Main Window** — main scene uses Window("AIcad", id: "main") so macOS never opens a duplicate mirror window
- [x] **AI 2D AutoCAD Drawing + Wire-EDM DXF Export, Tab Switching While AI Thinks, Clickable Fit-Test Details, Main-Thread Beachball Fix**

## In Progress Now
- [ ] **3D Mesh Touch/Contact Analysis & Automatic Mating-Face Hole Extraction** — pairwise gap/touch/overlap detection (live overlay badge + AI context) and plane-sliced circle fitting for exact bolt-hole, bore, and boss coordinates on both mating faces

## Up Next
- [ ] **Industry-Standard CAD Fit-Test Suite ("Mechanical Unit Testing") + "AI" UI Rename**
  - Strict GD&T datum order: Datum A (mating faces) → Datum B (coaxial centering gate `< 0.05 mm` before trusting bolt touch pattern) → Datum C (clocking & bolt fit-test)
  - ISO 273 bolt clearances & ISO 4762 full socket-head / hex-nut wrench envelopes (plus counterbore/tapped-hole flags when opposing flanges overlap)
  - Edge distance (`>= 1.5D`) and solid steel web ligament (`>= max(1.0D, 3.0 mm)`) checks for wire-EDM
  - Automatic clocking/rotation optimizer (`0°..360°`) + flush contact & solid interference checks
  - Built-in `run_fit_test` tool + closed-loop AI self-fix + end-to-end verified 3/8" steel Motor-to-Transmission Adapter Plate & Assembly
  - Rename all user-facing "Grok" labels in `AIcad` UI to **AI**
- [ ] **Organic Angled/Curved Adapter Toolkit (`aicad_std.scad` + 3D Frames + Curved Fit-Tests)**
  - Built-in manifold-guaranteed OpenSCAD library (`lib/aicad_std.scad`): `loft_between_frames` (morphing square-to-round along 3D Bézier/arc spine), `hollow_loft` (uniform wall thickness), `flange_on_frame`, and smooth `blend_fillet` / structural gussets
  - Automatic 3D Mating-Frame extraction (`origin + normal + up`, span distance, bend angle, local 2D hole frames) + optional interactive bend-radius handle
  - Curved-adapter fit-tests: bolt-insertion & socket-wrench approach clearance along each flange normal, minimum wall thickness / inside-bend pinch check, internal clearance ball-sweep (for hollow ducts/tubes), and manufacturing-mode check (3D print/cast/5-axis vs. 2D wire-EDM/sheet metal)
- [ ] **Integrate 2D Green-on-Black AutoCAD `.dxf` Tab Mode into `AIcad.app`**
  - Wire `AIcad2D` (`DXFEngine`, `LaserDotRefiner`, `AdapterPlateSolver`) into `Sources/AIcad/` with native green-on-black 2D viewport & AI laser-dot centering commands
- [ ] **Full `File → Export…` Menu**
  - 2D: `.dxf` (AutoCAD R2000 wire-EDM), `.svg`, 1:1 scale printable `.pdf` shop check sheet
  - 3D: `.stl`, `.3mf`, `.obj` (and optional `.step` later for CNC milling)
- [ ] **Update `README.md`** with all features, keyboard shortcuts, CAD rules, and IPC endpoints
- [x] **CT-Scan Cross-Section Slicer & Spline/Depth Mapper**
  - Interactive live cross-section slider (along X, Y, Z, or any mating-frame normal) + AI `ct_scan` slice-stack tool to slice through motors, recessed couplings, and transmissions at fine depth steps
  - Automatic polar profile & FFT tooth-count analysis on spline slices: major diameter (OD), minor/root diameter (ID), pitch diameter, tooth count, and axial start/end engagement depth
  - Stepped-bore / shoulder-depth detector (bearing registers, pilot depths, blind floors) feeding directly into coupler shafts, mounting plates, and wire-EDM `.dxf` profiles
