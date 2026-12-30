$fn = 64;

// Elegant organic vase with graceful S-curve body, slender neck, flared rounded lip,
// and solid 4 mm base. Outer and inner profiles defined by tangent-continuous
// cubic Bézier segments, sampled into a single closed 2D polygon and revolved.
height = 143.5;
wall = 3;
base_thick = 4;
outer_bottom_r = 21.5;
outer_bulge_r = 42.5;
outer_neck_r = 19.2;
outer_top_r = 29;
inner_top_r = 25.8;
inner_neck_r = 16;
inner_bulge_r = 39.5;
inner_bottom_r = 18.3;

function bez(t, p0, p1, p2, p3) =
    let(u = 1 - t)
    u*u*u*p0 + 3*u*u*t*p1 + 3*u*t*t*p2 + t*t*t*p3;

function bezier_pts(p0, p1, p2, p3, n = 24) =
    [for (i = [0:n]) bez(i/n, p0, p1, p2, p3)];

// Outer profile segments (bottom to top) with tangent-continuous joints
// (vertical tangents at bulge and neck)
outer1 = bezier_pts([outer_bottom_r, 0], [outer_bottom_r, 24], [outer_bulge_r, 39], [outer_bulge_r, 61], 26);
outer2 = bezier_pts([outer_bulge_r, 61], [outer_bulge_r, 80], [outer_neck_r, 92], [outer_neck_r, 111], 26);
outer3 = bezier_pts([outer_neck_r, 111], [outer_neck_r, 126], [24, 135], [outer_top_r, 140], 20);

// Rounded lip (cubic segment rising slightly over the rim, tangent-continuous with outer3)
lip = bezier_pts([outer_top_r, 140], [31.75, 142.75], [32.5, 144], [inner_top_r, 142.5], 12);

// Inner profile segments (top to bottom) with tangent-continuous joints
inner1 = bezier_pts([inner_top_r, 142.5], [inner_top_r, 134.5], [inner_neck_r, 123], [inner_neck_r, 111], 24);
inner2 = bezier_pts([inner_neck_r, 111], [inner_neck_r, 98], [inner_bulge_r, 81], [inner_bulge_r, 61], 24);
inner3 = bezier_pts([inner_bulge_r, 61], [inner_bulge_r, 53], [26.5, 22], [inner_bottom_r, base_thick], 22);

// Assemble full closed profile polygon (outer, lip, inner, base, axis)
// Skip duplicate join points between segments; no trailing duplicate at bottom
profile = concat(
    outer1,
    [for (i = [1:len(outer2)-1]) outer2[i]],
    [for (i = [1:len(outer3)-1]) outer3[i]],
    [for (i = [1:len(lip)-1]) lip[i]],
    [for (i = [1:len(inner1)-1]) inner1[i]],
    [for (i = [1:len(inner2)-1]) inner2[i]],
    [for (i = [1:len(inner3)-1]) inner3[i]],
    [[0, base_thick], [0, 0]]
);

rotate_extrude($fn = 128)
    polygon(profile);
