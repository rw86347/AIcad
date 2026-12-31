# AI CAD Engineering Best Practices

Concrete, reusable engineering rules for AI-assisted CAD tools and autonomous 3D assembly workflows. Every rule below was derived from real mechanical CAD failures caught during EV powertrain, spline coupler, and organic bellhousing builds in AIcad.

---

## 1. Verify World-Space Transforms After Rotations

**Never eyeball translation signs after `rotate([0, 0, 180])`, `rotate([0, 90, 0])`, or chained transforms.**

In OpenSCAD, transformations apply right-to-left (`translate(T) rotate(R) part();`). A part whose local shaft centerline is at `(x0, y0, z0)` moves under `rotate([0, 0, 180])` to `(-x0, -y0, z0)` — flipping the sign of **both** `X` and `Y`. Forgetting that sign flip places a mated shaft off-center by `2 * y0` (e.g., a `9.29 mm` radial crash straight through a coupler wall even when the individual CAD parts are accurate).

**Mandatory practice:**
- Compute the post-rotation world centerline analytically: `p_world = R * p_local + T`.
- Always confirm world-space alignment with the automated **ASME Y14.5 Coaxiality Check** (`assembly_fit_test` / `POST /analyze/assembly-fit`), checking `deltaXYZ` and `asmeCoaxialityDiameterMm <= 0.30 mm` (`radialOffsetMm <= 0.15 mm`).

---

## 2. Mandatory Automated Assembly Fit-Test Gate

**Never claim an assembly "fits" or is "verified" from visual renders alone.** Translucent shaded views and isometric screenshots routinely hide 1–3 mm spline flank overlaps, negative clearances, or off-center shafts buried inside a bellhousing.

Every multi-part assembly must pass all four automated checks in `assembly_fit_test` (`POST /analyze/assembly-fit`) before presentation:

1. **Pairwise 3D Interference Volume (`mm³`):** Slice-integrated boolean intersection across every part pair must be `0.000 mm³` (within numerical tolerance `≤ 0.05 mm³`). When non-zero, highlight the exact colliding regions in red in the 3D viewport.
2. **ASME Y14.5 Coaxiality / Concentricity:** World-space shaft and bore axis centerlines must align within `≤ 0.15 mm` radial (`Ø0.30 mm` coaxiality tolerance zone).
3. **ISO 286 / ANSI B4.1 360° Shaft–Bore Clearance Class:** Sample full 360° radial clearance around mated cylindrical interfaces to verify the intended engineering fit class (e.g., Precision Slip `H7/g6`, Close Running `H7/f7`, or Free Running `H8/e8`) with zero negative interference.
4. **SAE J499 Spline & Keyway Engagement / Clocking:** Detect tooth count `N`, major/minor diameters, and engagement length; sweep angular clocking `0° .. 360°/N` to distinguish a pure clocking error (fixable by rotating one part) from an undersized female profile (requiring wider major/minor bore or tooth space).

---

## 3. Measure Real STLs & Reconcile Against OEM Specs

**Never guess mating faces, bolt patterns, or spline dimensions from bounding boxes or assumptions.**

- Run native CT-section slicing (`measure_part`, `find_spline`) or read-only Python STL scripts (`run_geometry_script`) to extract exact flange planes, pilot bores, shaft stickouts, and bolt-hole cylinder centers directly from the meshes.
- Cross-check measured scan dimensions against published OEM STEP models and mechanical standards (SAE J499, NEMA / ANSI B17.1, ISO 273, ISO 286).
- Whenever a scanned STL deviates from the published OEM spec (for example, a scan whose 10-spline major diameter measures `28.70 mm` vs. the published SAE `1-1/16"` = `26.99 mm`), **parameterize the delta at the top of the `.scad` file** and clearly flag it before machining.

---

## 4. Hybrid Scan-to-CAD Feature Reconstruction

**Do not try to mate precision couplers or bearings directly onto noisy, decimated, or lumpy 3D scans.** Low-resolution scans distort spline teeth, keyways, and pilot bores, producing artificial flank collisions and unusable clearances.

Use AIcad's **Parametric Feature Reconstruction** tool (`reconstruct_feature` / `POST /repair/reconstruct-feature`):
1. **Fit the true feature geometry:** Measure the scanned mesh along its primary axis to extract the true world centerline, axial span, retainer/flange trim plane, tooth count `N`, and major/minor diameters.
2. **Match the closest OEM standard:** Automatically compare against SAE J499 spline standards (e.g., Ford T5 `1-1/16"-10`, GM `1-1/8"-10`, `1-1/8"-26`) and NEMA / DIN keyed shaft standards (e.g., HyPer 9 `1-1/8"` with `1/4"` key).
3. **Trim & union cleanly:** Clip **only** the noisy scanned feature zone off the imported mesh at the retainer/flange plane with a clean half-space `difference()`, then union (or subtract for a pilot bore) a high-resolution (`$fn = 96`), symmetric parametric CAD feature coaxially onto the fitted centerline — leaving the rest of the scanned housing mesh 100% untouched.

---

## 5. Through-Hole Overshoot Rule

**Always extend drilled bores past both the top and bottom faces before `difference()`** (e.g., `+2 mm` to `+4 mm` past both ends).

Ending a subtracted cylinder flush with a face creates coplanar zero-thickness faces in CSG/Manifold booleans that can close over holes, leave paper-thin skins, or cause non-manifold STL export errors.

---

## 6. Mate Before Measuring Adapters

**Always coaxially align and mate the two main components in world space before computing adapter lengths, bellhousing stack-ups, or spline engagement zones.**

Measuring individual parts in isolation and adding numbers by hand invites sign errors, missed pilot-shoulder clearances, and wrong shaft tip gaps. Place both parts in their mated coordinate frame first, verify their stack-up gap, and derive the adapter geometry directly from those mated world planes.

---

## 7. Watertight & Smooth Organic Lofting

**Prefer smooth parametric multi-station lofting (`aicad_std.scad`) or continuous Bézier `rotate_extrude` over blocky primitives or noisy photo-reconstructed shells.**

- Keep uniform wall thickness (`≥ 3 mm` structural / printable), consistent outward face winding, and closed manifold ends.
- Never stack thin `hull()` slices, which create horizontal banding and flat facets.
- Expose all critical mating parameters (diameters, bolt circles, lengths, clearances) at the top of the `.scad` file in millimeters.

