// AIcad reusable part for tab "Motor". Generated automatically; edit the tab instead.
// From the project root, another tab calls:  use the parts/motor.scad module;  then  motor();

module motor() {
    // Imported base object: online_cat.obj (3.09 x 3.47 x 1.16 mm)
    // Oriented upright with rotate([90, 0, 0]) and scaled up so the cat is a useful cutting shape.
    // Source: billyd, Thingiverse thing:1565405, CC BY 4.0, via github.com/odedstein/meshes.
    module imported_part() {
        translate([-0.0201, -1.7252, 0.6694])
            import("../assets/online_cat.stl", convexity = 10);
    }

    scale(18)
        rotate([90, 0, 0])
            imported_part();
}
