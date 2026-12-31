AIcad example: EV pair 1
========================

1) motor_netgain_hyper9.stl
Model: NetGain Motors HyPer 9 / 9HV (SRIPM225-H9, SRIPM225-H9HV)
Type: Official manufacturer STEP CAD, converted to STL.
Source: https://www.go-ev.com/CAD/CAD_HyPer.html
Download: https://www.go-ev.com/CAD/DWG/HyPer_9_Model.stp.zip
Dimensions (X x Y x Z): 405.60 x 235.00 x 277.50 mm
Triangles: 56,999
Mating face: Drive end faces +X. Axis at approximately Y = 0, Z = 117.5 mm.
Bolt pattern:
  - 6 equally spaced fastener positions, about 11 mm diameter, on a 210 mm bolt circle.
    Several of these contain modeled fasteners.
  - 4 open holes, about 7.8 mm diameter, arranged in a roughly 151 mm square
    (about 213 mm bolt circle).
  - Protruding central shaft of about 30 mm and a raised concentric pilot/boss.

2) transmission_t5_manual.stl
Model: Ford Mustang SN197 T5 Transmission (WorldClass T5, V6 model), by AndySomogyi
Type: Community-made detailed full-size STL mesh.
License: CC BY-SA
Source: https://www.thingiverse.com/thing:6952859
Download: https://www.thingiverse.com/download:15221599
Dimensions (X x Y x Z): 692.84 x 247.99 x 293.04 mm
Triangles: 54,993 (original: 800,000)
Mating face: Input end faces +X. Input shaft axis at approximately Y = -4.5, Z = 156.4 mm.
The input end is the gearbox's short front mounting flange; the separate bellhousing is not included.
Bolt pattern:
  - 4 corner bolt holes, about 12 mm diameter, in an asymmetric trapezoid.
  - One additional circular feature, about 20 mm, in the top-center lug.
  - Protruding splined input shaft, about 26 mm diameter, with a circular retainer behind it.

Processing:
- Full real-world scale, units are millimeters. Original source orientation and size are preserved;
  each mesh was only translated to center X/Y and rest on Z = 0.
- Binary STL. Transmission scans retain the main body; tiny scan fragments were removed.
  Motor assemblies retain the housing, shaft/coupling and other major components.
- Light quadric decimation reduced triangle counts. Meshes have a few minor edge defects;
  the 3D scans are not guaranteed watertight or perfectly open through every hole.
- These two parts come from different hardware and are provided as an adapter-plate test pair.
  They are not a manufacturer-matched combination. Measurements below are approximate values
  taken from the meshes; verify against manufacturer drawings before manufacturing.
