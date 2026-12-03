# CDML v1.0 Examples Catalog

OpenCAD ships a curated suite of **22 self-contained parametric `.cdml` models** across six engineering domains plus interactive multi-physics demos. Every example evaluates live inside `cad_kernel.wasm` with slider-responsive parameters, volume `<probe>` telemetry, and zero baked meshes.

## 1. Interactive Studio & Multi-Physics Highlights

| Model | Source | Geometry Formulations | Live Action |
| :--- | :--- | :--- | :--- |
| **Twisted Toroidal Ring (Default Studio)** | Built-in (`DEFAULT_TORUS_CDML`) | `0b10` Implicit SDF + Rvachev $C^1$ `r_intersect` + flat $z \ge 0$ print-bed base | <a href="/opencad/studio/" target="_self">Open in Studio ↗</a> |
| **FEAScript × OpenCAD Cooling Plate & Disk** | [`examples/feascript-loop/`](/announcements/feascript-thermal-loop) | Closed-loop CDML `<sketch>` → 2D unstructured FEM thermal solve → `0x1F0000` field injection | [Launch Thermal Demo ↗](https://hassaanmaqsood.github.io/opencad/feascript-demo.html) |

## 2. Fabrication — Fasteners, Jigs, Fixtures & Mechanical Hardware (11)

| Model | Path | CDML Techniques & Folded Family | Live Action |
| :--- | :--- | :--- | :--- |
| **ISO Metric Hex Bolt (M4–M12+)** | <a href="/opencad/examples/fabrication/iso_metric_bolt.cdml" target="_blank" rel="noopener">fabrication/iso_metric_bolt.cdml</a> | Exposed continuous helical `<sweep>` thread + unthreaded collar + 6-vertex hex head via `<csg>` union + `<step>` | <a href="/opencad/studio/?cdml=/opencad/examples/fabrication/iso_metric_bolt.cdml" target="_self">Open in Studio ↗</a> |
| **Parametric Machine Screw (Socket ↔ Countersunk)** | <a href="/opencad/examples/fabrication/iso_machine_screw.cdml" target="_blank" rel="noopener">fabrication/iso_machine_screw.cdml</a> | `head_taper` `<loft>` morphs ISO 4762 socket cap ↔ ISO 10642 countersunk + helical thread + hex socket `<csg>` subtract | <a href="/opencad/studio/?cdml=/opencad/examples/fabrication/iso_machine_screw.cdml" target="_self">Open in Studio ↗</a> |
| **ISO Nut / Washer / Hex Standoff** | <a href="/opencad/examples/fabrication/iso_nut_washer_standoff.cdml" target="_blank" rel="noopener">fabrication/iso_nut_washer_standoff.cdml</a> | Single `<loft>` folds hex nut, jam nut, flanged nut, round washer (`round_mix`), and standoff | <a href="/opencad/studio/?cdml=/opencad/examples/fabrication/iso_nut_washer_standoff.cdml" target="_self">Open in Studio ↗</a> |
| **Self-Centering Drill Alignment Jig** | <a href="/opencad/examples/fabrication/drill_alignment_jig.cdml" target="_blank" rel="noopener">fabrication/drill_alignment_jig.cdml</a> | Constrained `<sketch>` + `<fillet>` + `<csg>` subtract centering saddle & twin bushing bores | <a href="/opencad/studio/?cdml=/opencad/examples/fabrication/drill_alignment_jig.cdml" target="_self">Open in Studio ↗</a> |
| **90° Welding Corner Clamp Fixture** | <a href="/opencad/examples/fabrication/corner_clamp_fixture.cdml" target="_blank" rel="noopener">fabrication/corner_clamp_fixture.cdml</a> | Parametric L-square `<sketch>` + `<fillet>` + `<csg>` subtract weld-bead relief & clamp slots | <a href="/opencad/studio/?cdml=/opencad/examples/fabrication/corner_clamp_fixture.cdml" target="_self">Open in Studio ↗</a> |
| **Stepped Drive Shaft & Hollow Sleeve** | <a href="/opencad/examples/fabrication/stepped_shaft_coupling.cdml" target="_blank" rel="noopener">fabrication/stepped_shaft_coupling.cdml</a> | Parametric XZ `<solid_revolve>` with live stepped diameters, hollow bore & AP214 `<step>` | <a href="/opencad/studio/?cdml=/opencad/examples/fabrication/stepped_shaft_coupling.cdml" target="_self">Open in Studio ↗</a> |
| **Split Flanged Bushing & Collar** | <a href="/opencad/examples/fabrication/flanged_bushing_collar.cdml" target="_blank" rel="noopener">fabrication/flanged_bushing_collar.cdml</a> | `<solid_revolve>` flanged bronze bushing + `<implicit>` axial split slot subtracted via `<csg>` | <a href="/opencad/studio/?cdml=/opencad/examples/fabrication/flanged_bushing_collar.cdml" target="_self">Open in Studio ↗</a> |
| **NEMA Stepper Motor Mount Plate** | <a href="/opencad/examples/fabrication/nema_motor_mount.cdml" target="_blank" rel="noopener">fabrication/nema_motor_mount.cdml</a> | Morphs NEMA 14/17/23/34 via `plate_w` & `bolt_pcd` + `<fillet>` + `<csg>` 4-bolt pattern | <a href="/opencad/studio/?cdml=/opencad/examples/fabrication/nema_motor_mount.cdml" target="_self">Open in Studio ↗</a> |
| **Raised-Neck Slip-On Pipe Flange** | <a href="/opencad/examples/fabrication/pipe_flange_fitting.cdml" target="_blank" rel="noopener">fabrication/pipe_flange_fitting.cdml</a> | Multi-section `<loft>` flange collar & tapered hub + `<csg>` subtract 4-bolt circle | <a href="/opencad/studio/?cdml=/opencad/examples/fabrication/pipe_flange_fitting.cdml" target="_self">Open in Studio ↗</a> |
| **Ball Valve Plug & Manifold Block** | <a href="/opencad/examples/fabrication/ball_valve_plug.cdml" target="_blank" rel="noopener">fabrication/ball_valve_plug.cdml</a> | `0b10` `<implicit>` sphere-to-cube blend (`flat_mix`) with horizontal flow port & actuator slot | <a href="/opencad/studio/?cdml=/opencad/examples/fabrication/ball_valve_plug.cdml" target="_self">Open in Studio ↗</a> |
| **Finned Extruded Comb Heatsink** | <a href="/opencad/examples/fabrication/finned_heatsink_enclosure.cdml" target="_blank" rel="noopener">fabrication/finned_heatsink_enclosure.cdml</a> | `0b00` B-Rep baseplate + `0b10` periodic cooling fin array unioned via `0b01` `<csg>` | <a href="/opencad/studio/?cdml=/opencad/examples/fabrication/finned_heatsink_enclosure.cdml" target="_self">Open in Studio ↗</a> |

## 3. Biomedical — Orthotics & Surgical Hardware (2)

| Model | Path | CDML Techniques | Live Action |
| :--- | :--- | :--- | :--- |
| **Custom Parametric Orthotic Insole** | <a href="/opencad/examples/biomedical/orthotic_insole.cdml" target="_blank" rel="noopener">biomedical/orthotic_insole.cdml</a> | `0b00` Right/Left (`foot_side`) swept foot contour + `0b10` sculpted solid footbed (arch support, heel cup & toe taper) + `0b01` `<csg>` | <a href="/opencad/studio/?cdml=/opencad/examples/biomedical/orthotic_insole.cdml" target="_self">Open in Studio ↗</a> |
| **Anatomical Bone Fixation Plate** | <a href="/opencad/examples/biomedical/bone_fixation_plate.cdml" target="_blank" rel="noopener">biomedical/bone_fixation_plate.cdml</a> | 3D `<curve>` spine + Bishop-frame `<sweep>` contoured plate + `<csg>` locking screw bores | <a href="/opencad/studio/?cdml=/opencad/examples/biomedical/bone_fixation_plate.cdml" target="_self">Open in Studio ↗</a> |

## 4. Aerospace — Wings, Propulsion & TPMS Brackets (3)

| Model | Path | CDML Techniques | Live Action |
| :--- | :--- | :--- | :--- |
| **Solid NACA 4-Digit Airfoil Wing** | <a href="/opencad/examples/aerospace/naca_airfoil_wing.cdml" target="_blank" rel="noopener">aerospace/naca_airfoil_wing.cdml</a> | Exact 2-half `<param-curve>` NACA 2412/0012 section + `<sweep>` taper, sweep & washout twist + AP214 `<step>` | <a href="/opencad/studio/?cdml=/opencad/examples/aerospace/naca_airfoil_wing.cdml" target="_self">Open in Studio ↗</a> |
| **Stress-Modulated TPMS Rib Bracket** | <a href="/opencad/examples/aerospace/tpms_rib_bracket.cdml" target="_blank" rel="noopener">aerospace/tpms_rib_bracket.cdml</a> | Constrained `<sketch>` + `<fillet>` + `<field-slot>` stress `<probe>` driving `0b10` Gyroid core + `<csg>` | <a href="/opencad/studio/?cdml=/opencad/examples/aerospace/tpms_rib_bracket.cdml" target="_self">Open in Studio ↗</a> |
| **De Laval / Venturi Thruster Nozzle** | <a href="/opencad/examples/aerospace/venturi_thruster_nozzle.cdml" target="_blank" rel="noopener">aerospace/venturi_thruster_nozzle.cdml</a> | 5-station `G1` concentric `<loft>` converging-diverging nozzle wall + AP214 `<step>` | <a href="/opencad/studio/?cdml=/opencad/examples/aerospace/venturi_thruster_nozzle.cdml" target="_self">Open in Studio ↗</a> |

## 5. Automotive — Brakes, Gears & Linkages (3)

| Model | Path | CDML Techniques | Live Action |
| :--- | :--- | :--- | :--- |
| **Vented Brake Rotor & Hub Adapter** | <a href="/opencad/examples/automotive/vented_brake_rotor.cdml" target="_blank" rel="noopener">automotive/vented_brake_rotor.cdml</a> | Turned B-Rep `<solid_revolve>` rotor + `<implicit>` radial cooling vents & lug bores via `<csg>` | <a href="/opencad/studio/?cdml=/opencad/examples/automotive/vented_brake_rotor.cdml" target="_self">Open in Studio ↗</a> |
| **Parametric Spur & Helical Gear** | <a href="/opencad/examples/automotive/helical_spur_gear.cdml" target="_blank" rel="noopener">automotive/helical_spur_gear.cdml</a> | 4-quadrant `<param-curve>` gear tooth profile + helical `<sweep>` (`helix_deg=0` for spur) + `<step>` | <a href="/opencad/studio/?cdml=/opencad/examples/automotive/helical_spur_gear.cdml" target="_self">Open in Studio ↗</a> |
| **Forged Connecting Rod Linkage** | <a href="/opencad/examples/automotive/connecting_rod_linkage.cdml" target="_blank" rel="noopener">automotive/connecting_rod_linkage.cdml</a> | Multi-body B-Rep bosses & H-beam web unified via `<csg>` with open pin bores | <a href="/opencad/studio/?cdml=/opencad/examples/automotive/connecting_rod_linkage.cdml" target="_self">Open in Studio ↗</a> |

## 6. Materials — TPMS Metamaterials (1)

| Model | Path | CDML Techniques | Live Action |
| :--- | :--- | :--- | :--- |
| **Unified TPMS Metamaterial Core** | <a href="/opencad/examples/materials/tpms_metamaterial_core.cdml" target="_blank" rel="noopener">materials/tpms_metamaterial_core.cdml</a> | Blends Gyroid, Schwarz-P & Schwarz-D + Z-graded wall density + B-Rep end plates via `<csg>` | <a href="/opencad/studio/?cdml=/opencad/examples/materials/tpms_metamaterial_core.cdml" target="_self">Open in Studio ↗</a> |

## 7. Textile — Additive Weaves & Weaving Jigs (2)

| Model | Path | CDML Techniques | Live Action |
| :--- | :--- | :--- | :--- |
| **Interlocking Woven Textile Swatch** | <a href="/opencad/examples/textile/auxetic_textile_swatch.cdml" target="_blank" rel="noopener">textile/auxetic_textile_swatch.cdml</a> | Periodic sinusoidal warp/weft implicit weave + B-Rep tensile grip tabs unioned via `<csg>` | <a href="/opencad/studio/?cdml=/opencad/examples/textile/auxetic_textile_swatch.cdml" target="_self">Open in Studio ↗</a> |
| **Rigid-Heddle Loom Comb & Tensioner Jig** | <a href="/opencad/examples/textile/loom_heddle_comb_jig.cdml" target="_blank" rel="noopener">textile/loom_heddle_comb_jig.cdml</a> | Constrained B-Rep `<fillet>` frame subtracting periodic warp dent slots (`dent_pitch`, `slot_w`) | <a href="/opencad/studio/?cdml=/opencad/examples/textile/loom_heddle_comb_jig.cdml" target="_self">Open in Studio ↗</a> |

## 8. Highlighted Parametric Snippet: Solid NACA 4-Digit Airfoil

Every model keeps its `<cdml>` source compact and mathematical. For example, [`naca_airfoil_wing.cdml`](https://github.com/hassaanmaqsood/opencad/blob/main/examples/aerospace/naca_airfoil_wing.cdml) sweeps an exact closed NACA 4-digit airfoil with zero external spline tables:

```xml
<wire id="w_naca" closed="true" role="outer">
  <param-curve id="c_upper" param="t" domain="0 0.5"
    u-expr="ref(chord) * ((1.0 - (2*t))^2) - ref(chord)*0.25"
    v-expr="ref(chord) * (ref(m_cam) * 4.0 * ((1.0 - (2*t))^2) * (1.0 - ((1.0 - (2*t))^2)) + 5.0 * ref(t_rel) * (0.2969*(1.0 - (2*t)) - 0.1260*((1.0 - (2*t))^2) - 0.3516*((1.0 - (2*t))^4) + 0.2843*((1.0 - (2*t))^6) - 0.1036*((1.0 - (2*t))^8)))"/>
  <param-curve id="c_lower" param="t" domain="0.5 1"
    u-expr="ref(chord) * ((2*(t - 0.5))^2) - ref(chord)*0.25"
    v-expr="ref(chord) * (ref(m_cam) * 4.0 * ((2*(t - 0.5))^2) * (1.0 - ((2*(t - 0.5))^2)) - 5.0 * ref(t_rel) * (0.2969*(2*(t - 0.5)) - 0.1260*((2*(t - 0.5))^2) - 0.3516*((2*(t - 0.5))^4) + 0.2843*((2*(t - 0.5))^6) - 0.1036*((2*(t - 0.5))^8)))"/>
</wire>
```

For multi-body walkthroughs and TypeScript SDK builders, see [Complex Examples](/guide/complex-examples).
