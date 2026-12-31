# AIcad

A native Apple Silicon macOS CAD workspace that pairs an interruptible multi-step AI engineering assistant with a live multi-part 3D OpenSCAD / SceneKit viewport.

![NetGain HyPer 9 motor, translucent organic bellhousing, keyed-to-10-spline coupler, and Ford T5 transmission assembled in AIcad](docs/images/ev_bellhousing_assembly_aicad.png)

*Live multi-part assembly inside AIcad: NetGain HyPer 9 EV motor (gray), custom organic-lofted bellhousing (translucent blue), keyed-to-10-spline coupler (red), and Ford T5 5-speed transmission (orange), with per-part visibility and opacity controls.*

---

## Case Study: Designing the Organic EV Bellhousing & Spline Coupler

One of the flagship workflows in AIcad is taking real-world 3D scans / STLs of an electric motor and manual transmission and designing precision-mated, manufacturable adapter hardware between them. Here is how the **NetGain HyPer 9 → Ford T5** organic bellhousing and spline coupler were engineered:

![Four-panel engineering view of the organic bellhousing (HyPer 9 B-face end and Ford T5 end), 10-spline coupler, and full cutaway assembly section](docs/images/organic_bellhousing_coupler_preview.png)

### 1. Measuring the STLs & Cross-Checking OEM Specs
Instead of eyeballing dimensions or tracing lumpy meshes, every critical interface was measured directly from the motor and transmission STLs using cross-section slicing and ray-probing, then verified against NetGain's official HyPer 9 STEP model and published Ford T5 / SAE J499 specifications:

- **Exact coaxial stack-up:** Measuring the HyPer 9 drive-end face (`50.51 mm` shaft stickout) and the Ford T5 front mounting face (`194.92 mm` input shaft stickout) gave an exact **248.43 mm** bellhousing length with a **3.0 mm** clearance gap between shaft tips.
- **Catching a critical shaft detail:** Researching the OEM spec confirmed that the NetGain HyPer 9 uses a **1-1/8" (28.575 mm) keyed shaft with a 1/4" (6.35 mm) keyway** (not a spline), while the Ford T5 uses a **10-tooth input spline** and a **4.910" (124.71 mm)** front bearing retainer register bore.
- **Comparing OEM specs vs. project STLs:**

| Feature | Published / OEM Spec | Project STL Measurement | Modeled Dimension |
| --- | --- | --- | --- |
| HyPer 9 pilot register | Ø101.60 mm (4.000", NetGain STEP) | Ø101.6 mm | Ø102.0 mm recess |
| HyPer 9 flange OD | Ø235.0 mm (9.25", NetGain STEP) | Ø235.09 mm | Ø246.0 mm flange |
| HyPer 9 6-hole B-face | PCD 210.00 mm at 0°/60°… | PCD 210.00 mm | 6× Ø10.5 mm |
| HyPer 9 4-hole B-face | PCD 213.36 mm (8.40") at 45° | PCD 213.4 mm | 4× Ø8.5 mm |
| HyPer 9 drive shaft | Ø28.575 mm (1.125"), 1/4" key, 50.8 mm long | Ø28.52–28.56 mm, keyway on −Y | Ø28.635 mm bore + 6.35 mm keyway |
| Ford T5 register bore | Ø124.71 mm (4.910") | Retainer OD ~119.7 mm | Ø124.71 mm |
| Ford T5 front bolts | 7/16"-14 (aftermarket T5 adapter kits) | 4 holes ~Ø10–11 mm (top 198.7 mm, bottom 158.5 mm) | 4× Ø13.0 mm (clears 7/16"-14 & M12) |
| Ford T5 10-spline | SAE 1-1/16": Ø26.99 mm major, Ø23.21 mm minor, 4.21 mm tooth | Ø28.70 mm major, Ø20.50 mm minor | Sized to STL; parameterized for physical shaft |

### 2. Building the Organic Bellhousing (`bellhousing_organic.scad`)
Rather than stacking blocky primitives or relying on noisy photo-reconstructed meshes, the bellhousing is generated parametrically using smooth multi-station lofting (`aicad_std.scad`):

- **Smooth organic loft:** Transitions seamlessly along the 248.43 mm axis from the circular Ø246 mm HyPer 9 B-face flange into the rounded-trapezoid 4-bolt Ford T5 transmission flange with uniform wall thickness.
- **Structural & service features:** Integrated external longitudinal stiffening ribs and a rimmed oval top inspection/access window for reaching the coupler set screws or alignment marks.
- **Clean through-holes & pilots:** Both the motor-side pilot recess (Ø102.0 mm), T5 bearing retainer register bore (Ø124.71 mm), dual B-face bolt circles (6× on 210 mm PCD and 4× on 213.36 mm PCD), and all 4 asymmetric T5 front mounting holes are subtracted cleanly with full overshoot past both faces so no zero-thickness skins ever close over a bore.
- **Result:** 55,720-triangle binary STL (`bellhousing_organic.stl`), compiling with zero OpenSCAD warnings.

### 3. Building the Keyed-to-10-Spline Coupler (`spline_coupler.scad`)
The coupler joins the two completely different shaft interfaces on a single coaxial centerline:

- **Motor end:** Ø28.575 mm + 0.06 mm slip-fit bore with a 6.35 mm (1/4") broached keyway oriented to match the HyPer 9's −Y keyway, starting 16.0 mm off the motor face to clear the 12.7 mm pilot shoulder.
- **Transmission end:** Parametric 10-tooth female spline bore (`spline_major`, `spline_minor`, `spline_tooth_w` exposed right at the top of `spline_coupler.scad`). It is currently sized to mate cleanly with the project T5 STL, and can be switched to exact physical caliper measurements (or SAE 1-1/16") in seconds before machining.
- **Result:** 5,454-triangle watertight binary STL (`spline_coupler.stl`, 0 bad edges, 0 warnings).

---

## Key Features

- **Interruptible Multi-Step AI Agent:** Runs a Measure → Build → Inspect → Fix loop (up to 6 steps) with live streaming thoughts, a **Stop** button, and live **Interrupt & Send** steering mid-run.
- **Automated Multi-Part Assembly Fit-Test & Low-Detail Feature Repair:** Single-tab pairwise 3D interference volume (`mm³`) with red 3D collision highlighting, ASME Y14.5 world-space coaxiality, ISO 286 / ANSI B4.1 360° shaft–bore clearance classification, SAE J499 spline & keyway angular clocking sweep, and 1-click parametric hybrid feature reconstruction (`reconstruct_feature`) for noisy scanned splines/shafts/bores. See [AI CAD Engineering Best Practices](docs/AI_CAD_BEST_PRACTICES.md).
- **Built-In Geometry Inspection Tools:** Native 256-slab CT-section analyzer (`measure_part`, `find_spline`) plus sandboxed read-only Python 3 STL scripting (`run_geometry_script`) so the AI measures real geometry instead of guessing.
- **Coordinate with Grok Bot:** Dedicated composer button that works alongside the built-in AI as a team via signed HMAC-SHA256 webhooks and local IPC replies.
- **Multi-Part Interactive 3D Viewport:** Per-part click-to-select opacity slider, color picker, right-side Parts hide/show strip, and keyboard/grab Slide, Rotate, and Resize controls with `Apply to Code`.
- **Laser Dots, Paired Alignment & Right-Click Drill Modal:** Right-click any surface to either place/fine-tune a named laser dot (with cross-tab dropdowns and 1-click Kabsch/Umeyama **Align Parts**) or **Drill a Hole** (M6–M12 presets, Through with both-ends overshoot or Blind, live 3D orange drill-cylinder preview).
- **3D Scanner Import & Wire-EDM Export:** Import `.stl`, `.obj`, `.ply`, `.usdz`, `.glb`/`.gltf`, `.3mf`, `.off`, `.amf`, `.svg`, `.dxf`; export AutoCAD-compatible 2D CAD drawings and wire-EDM `.dxf` profiles.
- **Multi-Tab Projects & Unlimited History:** Saves plain `.scad` alongside a `.aicad.json` project sidecar preserving tabs, chat history, pins, and full undo/redo history.

---

## Requirements

- macOS 14+ on Apple Silicon (M-series)
- Xcode 15+ (Swift 5.9+)
- [OpenSCAD](https://openscad.org/) installed at `/Applications/OpenSCAD.app/Contents/MacOS/OpenSCAD` (or via Homebrew on `PATH`)
- An xAI API key (stored in macOS Keychain via **Settings ⌘,**, or via `XAI_API_KEY`)

---

## Build & Run

```bash
# Build a double-clickable macOS app bundle (AIcad.app)
./build-app.sh
open AIcad.app

# Or run directly via SwiftPM
swift run

# Run the full test suite (140 tests)
swift test
```

---

## Local HTTP IPC

AIcad runs a localhost-only HTTP server on `127.0.0.1:47821` (configurable via `AICAD_IPC_PORT` or Settings) for automation and external assistant coordination:

| Method | Endpoint | Purpose |
| --- | --- | --- |
| `GET` | `/health` or `/status` | Project state, active tab, render stats, parts list, pins, and current `.scad` code |
| `GET` | `/render.png` | Live 3D viewport snapshot (`width`, `height`, `angle=front\|iso\|top\|side\|back\|left`) |
| `POST` | `/open` | Open a `.scad` / `.aicad.json` project |
| `POST` | `/save` | Save the active project and `.aicad.json` context |
| `POST` | `/prompt` | Send a prompt through the AI + OpenSCAD pipeline |
| `POST` | `/ai/stop` | Cancel an in-flight AI run |
| `POST` | `/chat/assistant` | Post a reply directly into AIcad's chat pane |
| `POST` | `/pin`, `/pin/align`, `/hole/drill` | Programmatic laser dots, paired-dot alignment, and hole drilling |
| `POST` | `/analyze/spline`, `/analyze/contact` | Fast 6-side CT-scan spline finder and contact analysis |
| `POST` | `/analyze/assembly-fit`, `/fit-test` | Pairwise 3D interference (`mm³`), ASME Y14.5 coaxiality, ISO 286 clearance & SAE J499 spline clocking |
| `POST` | `/repair/reconstruct-feature` | Fit noisy scanned spline/keyed shaft/pilot bore to OEM standards & generate clean hybrid `.scad` |
| `POST` | `/drawing/2d`, `/export/dxf` | 2D engineering drawing and wire-EDM DXF export |
