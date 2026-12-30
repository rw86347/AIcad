// AIcad reusable part for tab "Transmission". Generated automatically; edit the tab instead.
// From the project root, another tab calls:  use the parts/transmission.scad module;  then  transmission();

module transmission() {
    // Imported base object: transmission_planetary_housing.stl (68.77 x 72.00 x 20.75 mm)
    // Normalized: centered on X/Y, resting flat on Z = 0.
    // Normalized bounds: X: [-34.38, 34.38], Y: [-36.00, 36.00], Z: [0, 20.75]
    module imported_part() {
        translate([0, 0, 1.75])
            import("../assets/transmission_planetary_housing.stl", convexity = 10);
    }

    difference() {
        union() {
            imported_part();
            // Additions go here
        }
        // Subtractions go here
    }
}
