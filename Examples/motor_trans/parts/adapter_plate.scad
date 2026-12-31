// AIcad reusable part for tab "Adapter Plate". Generated automatically; edit the tab instead.
// From the project root, another tab calls:  use the parts/adapter_plate.scad module;  then  adapter_plate();

module adapter_plate() {
    $fn = 64;
    eps = 0.1;
    thickness = 9.525;
    plate_d = 92;
    bore_d = 38.5;
    motor_bolt_d = 4.2;
    trans_bolt_d = 2.5;
    clocking = 18;
    motor_hole_positions = [[23.57, 23.57], [23.57, -23.57], [-23.57, 23.57], [-23.57, -23.57]];
    trans_hole_positions = [[0, 33.00], [-31.38, 10.20], [31.38, 10.20], [19.40, -26.70], [-19.40, -26.70]];
    module adapter_plate() {
        difference() {
            cylinder(d = plate_d, h = thickness);
            translate([0, 0, -eps]) cylinder(d = bore_d, h = thickness + 2*eps);
            for (p = motor_hole_positions) {
                translate([p[0], p[1], -eps]) cylinder(d = motor_bolt_d, h = thickness + 2*eps);
            }
            rotate([0, 0, clocking]) for (p = trans_hole_positions) {
                translate([p[0], p[1], -eps]) cylinder(d = trans_bolt_d, h = thickness + 2*eps);
            }
        }
    }
}
