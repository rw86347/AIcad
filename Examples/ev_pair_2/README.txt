AIcad example: EV pair 2
========================

1) motor_netgain_hyper12.stl
Model: NetGain Motors HyPer 12 (SRIPM300-H12)
Type: Official manufacturer STEP CAD, converted to STL.
Source: https://www.go-ev.com/CAD/CAD_HyPer.html
Download: https://www.go-ev.com/CAD/DWG/HyPer_12_Model.zip
Dimensions (X x Y x Z): 350.00 x 416.00 x 440.01 mm
Triangles: 59,502
Mating face: The +Z end is shown in the preview. Axis at approximately X = 0, Y = -39.5 mm.
Both ends carry similar outer mounting patterns.
Bolt pattern:
  - 4 open mounting holes, about 12 mm diameter, in a square on a 300 mm bolt circle.
  - 8 fastener positions, about 13.8 mm diameter, on a 310 mm bolt circle;
    many contain modeled screws.
  - +Z end also has 4 inner holes, about 12 mm diameter, on a 146 mm bolt circle.
  - Central coupling is recessed inside the housing in this CAD file; no shaft protrudes.

2) transmission_zf_8hp70x.stl
Model: 8HP70X Transmission 3d scan (ZF 8HP70X 8-speed automatic, BMW N57), by majorleehung
Type: 3D scan of a real transmission.
Source: https://www.thingiverse.com/thing:7056644
Download: https://www.thingiverse.com/download:15477694
Dimensions (X x Y x Z): 439.95 x 366.80 x 695.07 mm
Triangles: 54,991 (original: 599,999)
Mating face: Bellhousing input end faces -Z.
Bolt pattern:
  - Asymmetric bellhousing flange with roughly 6 to 8 visible bolt-hole positions around the rim,
    approximately 8-15 mm across.
  - The scan captured some holes only as shallow recesses; one upper hole is clearly open through.
  - Several additional torque-converter bolt holes are visible inside the bellhousing around the
    central input opening. These are not the outer flange mounting holes.
  - Torque converter itself is absent, leaving the bellhousing and input opening visible.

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
