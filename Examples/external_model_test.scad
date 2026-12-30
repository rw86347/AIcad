// Imported base object: online_cow.obj (originally 10.44 x 6.40 x 3.40 mm)
// After rotate([90,0,0]), scale(5), centering on X/Y and feet on Z=0, plus 4mm pedestal underneath and side pocket:
// New approximate bounds: X: [-34.1, 34.1], Y: [-16.5, 16.5], Z: [0, 36.0]

$fn = 64;

// Parameters (easy to tweak)
scale_factor = 5;
pedestal_thickness = 4;
pedestal_overhang = 8;
original_x_half = 5.22;
original_y_half = 3.20;
original_z_half = 1.70;
cow_x_half = original_x_half * scale_factor;
cow_y_half = original_z_half * scale_factor;  // Y half after rotation
cow_z_half = original_y_half * scale_factor;
y_offset = cow_y_half;
z_offset = cow_z_half;

module imported_part() {
    translate([-0.7761, 0.4387, 1.7014])
        import("assets/online_cow.stl", convexity = 10);
}

difference() {
    union() {
        // Pedestal under the cow
        translate([0, 0, pedestal_thickness / 2])
            cube([(cow_x_half + pedestal_overhang) * 2, (cow_y_half + pedestal_overhang) * 2, pedestal_thickness], center = true);
        // Cow lifted onto top of pedestal
        translate([0, y_offset, z_offset + pedestal_thickness])
            scale(scale_factor)
                rotate([90, 0, 0])
                    imported_part();
        // Additions go here
    }
    // Shallow circular pocket (4 mm dia, 2 mm deep) at red laser dot (Cow body side)
    translate([4.44, -6.34 - 0.1, 17.25 + pedestal_thickness])
        rotate([-90, 0, 0])
            cylinder(r = 2, h = 2.2, center = false, $fn = 32);
    // Subtractions go here
}
