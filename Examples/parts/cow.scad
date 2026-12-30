// AIcad reusable part for tab "Cow". Generated automatically; edit the tab instead.
// From the project root, another tab calls:  use the parts/cow.scad module;  then  cow();

module cow() {
    // Imported base object: online_cow.obj (10.44 x 6.40 x 3.40 mm)
    // Oriented upright with rotate([90, 0, 0]) and scaled.
    module imported_part() {
        translate([-0.7761, 0.4387, 1.7014])
            import("../assets/online_cow.stl", convexity = 10);
    }

    scale(8)
        rotate([90, 0, 0])
            imported_part();
}
