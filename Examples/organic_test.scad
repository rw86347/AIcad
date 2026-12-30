$fn = 100;

// Organic biomorphic vase/planter: twisted, lobed, and ribbed form
// with smooth lofted slices, hollow interior, thick base, and flared rim.
// All parameters exposed at top for easy tweaking.

height = 150;
wall_thickness = 3;
bottom_thickness = 4;
rib_count = 8;
lobe_count = 5;
lobe_amp = 4.2;
rib_max_height = 2.8;
twist_total = 95;  // total twist in degrees
num_slices = 110;
circ_points = 200;
eps = 0.1;

// Vase profile: nominal radius vs normalized height (0..1).
// Swells in lower third, narrows at waist (~0.6), then flares toward rim.
profile_points = [
  [0.00, 30],
  [0.22, 46.5],
  [0.58, 29.5],
  [0.79, 32.5],
  [1.00, 39.5]
];

function nominal_radius(h) = lookup(h, profile_points);

function rib_amplitude(h) = rib_max_height * pow(sin(180 * h), 1.3);

function outer_radius(z, theta) =
  let(h = z / height,
      tw = twist_total * h,
      nr = nominal_radius(h),
      lob = lobe_amp * sin(lobe_count * (theta + tw)),
      rb = rib_amplitude(h) * pow((1 + cos(rib_count * (theta + tw))) / 2, 3.6))
  nr + lob + rb;

function inner_radius(z, theta) =
  let(h = z / height,
      tw = twist_total * h,
      nr = nominal_radius(h),
      lob = lobe_amp * sin(lobe_count * (theta + tw)))
  max(nr + lob - wall_thickness, 8);

function get_points(z, is_outer = true, n = circ_points) = 
  [for (i = [0:n-1])
    let(theta = i * 360 / n,
        r = is_outer ? outer_radius(z, theta) : inner_radius(z, theta))
    [r * cos(theta), r * sin(theta)]
  ];

module lofted_body(is_outer = true, z_start = 0, z_end = height, slices = num_slices) {
  n = slices;
  dz = (z_end - z_start) / n;
  for (i = [0:n-1]) {
    z1 = z_start + i * dz;
    z2 = z1 + dz;
    hull() {
      translate([0, 0, z1]) linear_extrude(eps) polygon(get_points(z1, is_outer, circ_points));
      translate([0, 0, z2]) linear_extrude(eps) polygon(get_points(z2, is_outer, circ_points));
    }
  }
}

difference() {
  // Outer solid body (includes closed bottom)
  lofted_body(is_outer = true, z_start = 0, z_end = height, slices = num_slices);
  
  // Inner void (starts above bottom thickness, cuts through top)
  lofted_body(is_outer = false, z_start = bottom_thickness, z_end = height + 2, slices = num_slices);
}
