// Imported base object: organic_bezier_vase.stl (85.00 x 85.00 x 143.13 mm)
// Normalized: centered on X/Y, resting flat on Z = 0.
// Normalized bounds: X: [-42.50, 42.50], Y: [-42.50, 42.50], Z: [0, 143.13]
$fn = 64;

module imported_part() {
    translate([0, 0, 0])
        import("assets/organic_bezier_vase.stl", convexity = 10);
}

// Hole parameters
hole_diameter = 12;
distance_from_top = 50.8;  // 2 inches
top_z = 143.13;
hole_z = top_z - distance_from_top;
front_y_start = -60;  // further outside the front surface
hole_length = 50;     // long enough to clear wall into interior, short of back wall

difference() {
    union() {
        imported_part();
        // Additions go here
    }
    // Subtractions go here
    translate([0, front_y_start, hole_z])
        rotate([-90, 0, 0])
            cylinder(r = hole_diameter / 2, h = hole_length);
}
