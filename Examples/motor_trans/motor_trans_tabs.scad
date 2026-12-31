use <parts/main.scad>;
use <parts/adapter_plate.scad>;
use <parts/transmission.scad>;
thickness = 9.525;
clocking = 18;
color("SteelBlue") adapter_plate();
color("Silver") translate([0, -28.6, -17]) rotate([-90, 0, 0]) main();
color("Orange") translate([0, 0, thickness]) rotate([0, 0, clocking]) transmission();
