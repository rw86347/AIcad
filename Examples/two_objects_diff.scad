// Two imported meshes: the Bézier vase minus the online rocker-arm mesh.
difference() {
    import("assets/organic_bezier_vase.stl", convexity = 10);
    translate([30, -25, 115])
        scale([220, 220, 110])
            import("assets/online_rocker_arm.stl", convexity = 10);
}
