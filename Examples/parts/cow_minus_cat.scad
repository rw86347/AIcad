// AIcad reusable part for tab "Cow minus Cat". Generated automatically; edit the tab instead.
// From the project root, another tab calls:  use the parts/cow_minus_cat.scad module;  then  cow_minus_cat();
use <cow.scad>;
use <cat.scad>;

module cow_minus_cat() {
    $fn = 64;


    cow_x = 83.55;
    cow_y = 27.22;
    cow_z = 51.17;
    cat_x = 55.71;
    cat_y = 20.79;
    cat_z = 62.38;

    // Red laser dot (Cutout center): (21.81, -17.37, 13.48)
    // Cat bounds approx. X[-27.9..27.9], Y[-20.8..0], Z[-31.2..31.2]
    // Cow bounds approx. X[-41.8..41.8], Y[-27.2..0], Z[-25.6..25.6]

    module cow_minus_cat() {
        difference() {
            cow();
            // Placement that produces a clear cat-shaped through-hole on the belly
            translate([-8, 20, 8])
                scale([0.38, 3, 0.38])
                    cat();
        }
    }

    cow_minus_cat();
}
