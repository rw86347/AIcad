// AIcad reusable part for tab "Assembly". Generated automatically; edit the tab instead.
// From the project root, another tab calls:  use the parts/assembly.scad module;  then  assembly();
use <main.scad>;
use <transmission.scad>;
use <adapter_plate.scad>;

module assembly() {
    $fn = 64;
    thickness = 9.525;
    clocking = 0;
    color("SlateBlue") translate([0, -28.60, -17.00]) rotate([-90, 0, 0]) main();
    color("LightGray") adapter_plate();
    color("Orange") translate([0, 0, thickness]) rotate([0, 0, clocking]) transmission();
}
