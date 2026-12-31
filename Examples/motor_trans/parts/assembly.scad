// AIcad reusable part for tab "Assembly". Generated automatically; edit the tab instead.
// From the project root, another tab calls:  use the parts/assembly.scad module;  then  assembly();
use <main.scad>;
use <adapter_plate.scad>;
use <transmission.scad>;

module assembly() {
    thickness = 9.525;
    clocking = 18;
    color("SteelBlue") adapter_plate();
    color("Silver") translate([0, -28.6, -17]) rotate([-90, 0, 0]) main();
    color("Orange") translate([0, 0, thickness]) rotate([0, 0, clocking]) transmission();
}
