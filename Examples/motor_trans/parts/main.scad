// AIcad reusable part for tab "Main". Generated automatically; edit the tab instead.
// From the project root, another tab calls:  use the parts/main.scad module;  then  main();

module main() {
    // Imported base object: motor_nema23.stl (57.20 x 75.20 x 57.20 mm)
    // Normalized: centered on X/Y, resting flat on Z = 0.
    // Normalized bounds: X: [-28.60, 28.60], Y: [-37.60, 37.60], Z: [0, 57.20]
    module imported_part() {
        translate([-1172.1705, 83, -29.2238])
            import("../assets/motor_nema23.stl", convexity = 10);
    }

    difference() {
        union() {
            imported_part();
            // Additions go here
        }
        // Subtractions go here
    }
}
