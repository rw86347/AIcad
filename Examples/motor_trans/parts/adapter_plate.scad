// AIcad reusable part for tab "Adapter Plate". Generated automatically; edit the tab instead.
// From the project root, another tab calls:  use the parts/adapter_plate.scad module;  then  adapter_plate();

module adapter_plate() {
    $fn = 64;
    // 3/8 inch (9.525 mm) steel adapter plate
    // Motor (4x M5 tapped @ 4.2 mm) to Transmission (5x M3 tapped @ 2.5 mm)
    // Center bore provides 0.41 mm diametral clearance for 38.09 mm pilot
    // Clocked at 0° (optimal; min center dist ~5.22 mm yields ~1.9 mm web > 1.2 mm min)
    thickness = 9.525;
    center_bore = 38.5;
    plate_d = 85;
    motor_bolt_d = 4.2;
    trans_bolt_d = 2.5;
    motor_holes = [[-23.57, -23.57], [23.57, -23.57], [23.57, 23.57], [-23.57, 23.57]];
    trans_holes = [[0, 33.00], [31.38, 10.20], [-31.38, 10.20], [19.40, -26.70], [-19.40, -26.70]];
    clocking = 0;
    difference() {
        cylinder(d = plate_d, h = thickness);
        translate([0, 0, -1]) cylinder(d = center_bore, h = thickness + 2);
        for (p = motor_holes) {
            translate([p[0], p[1], -1]) cylinder(d = motor_bolt_d, h = thickness + 2);
        }
        rotate([0, 0, clocking]) {
            for (p = trans_holes) {
                translate([p[0], p[1], -1]) cylinder(d = trans_bolt_d, h = thickness + 2);
            }
        }
    }
}
