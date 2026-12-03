# CDML Tricks & Interactive Recipes

Because CDML v1.0 is equation-first, a few small mathematical patterns unlock entire product families without writing imperative mesh code. Every recipe below includes a **live embedded OpenCAD Studio**—drag the sliders in the top-right panel or orbit the 3D view directly.

---

## Trick 1: Fold an Entire Hardware Family into One File (`round_mix`)

Instead of maintaining separate files for hex nuts, jam nuts, flanged nuts, washers, and standoffs, you can blend a 6-sided polygon radius with a circle radius using a single `round_mix` parameter (`0` = hex, `1` = round) inside a `<param-curve>` `<loft>`.

```xml
<var id="round_mix" value="0.0" min="0.0" max="1.0" unit=""/>
<expr id="r_hex"    expr="flat_to_flat / (2.0 * cos(PI / 6.0))"/>
<!-- Blend between 6-lobe hex profile and smooth washer circle -->
```

**Try it live:** Slide `round_mix` from `0` to `1` to morph the hex nut into a round washer, or increase `nut_h` to turn it into a hex standoff.

<iframe
  src="/opencad/studio/?embed=true&cdml=/opencad/examples/fabrication/iso_nut_washer_standoff.cdml&gui=true"
  width="100%"
  height="440"
  style="border: 0; border-radius: 10px; margin: 12px 0;"
  loading="lazy"
  title="ISO Nut / Washer / Standoff Live Demo">
</iframe>

<a href="/opencad/studio/?cdml=/opencad/examples/fabrication/iso_nut_washer_standoff.cdml" target="_self">Open full editor in Studio ↗</a>

---

## Trick 2: Constrained B-Rep + Implicit Cutouts via `<csg>`

You don't need complex 3D sketch planes to cut channels, bolt circles, or periodic slots into a filleted B-Rep part. Build the outer machined body with a constrained `<sketch>` + `<sweep>` + `<fillet>`, describe the cutouts analytically in an `<implicit>` block using `r_union` / `r_intersect`, and subtract them with `<csg>`.

```xml
<implicit id="jig_cutouts">
  <domain xmin="-ref(half_l) - 2" xmax="ref(half_l) + 2"
          ymin="-ref(half_w) - 2" ymax="ref(half_w) + 2"
          zmin="-2" zmax="ref(jig_h) + 2"
          octree-depth="5" qef-reg="1e-4"/>
  <def name="d_chan" expr="r_intersect(abs_smooth(y, 1e-3) - ref(stock_w)*0.5, z - ref(chan_h))"/>
  <def name="d_h1"   expr="sqrt((x - ref(half_sp))^2 + y^2) - ref(bus_r)"/>
  <def name="d_h2"   expr="sqrt((x + ref(half_sp))^2 + y^2) - ref(bus_r)"/>
  <field expr="r_union(d_chan, r_union(d_h1, d_h2))"/>
</implicit>

<csg id="jig_solid">
  <boolean id="cut_jig" op="subtract" left="solid_block" right="jig_cutouts"/>
</csg>
```

**Try it live:** Adjust `stock_w`, `bushing_d`, or `hole_spacing` and watch the B-Rep saddle and implicit bores update together.

<iframe
  src="/opencad/studio/?embed=true&cdml=/opencad/examples/fabrication/drill_alignment_jig.cdml&gui=true"
  width="100%"
  height="440"
  style="border: 0; border-radius: 10px; margin: 12px 0;"
  loading="lazy"
  title="Self-Centering Drill Alignment Jig Live Demo">
</iframe>

<a href="/opencad/studio/?cdml=/opencad/examples/fabrication/drill_alignment_jig.cdml" target="_self">Open full editor in Studio ↗</a>

---

## Trick 3: Periodic Slots Without Loops (`cos(k * x)`)

CDML expressions have no `for` loops—and you don't need them for repeating patterns. A single cosine wave `-(cos(k * x) - cos(PI * duty)) / k` intersected with a bounding band cuts any number of evenly spaced slots, fins, or cooling vents in $O(1)$ expression size.

```xml
<def name="k"      expr="2 * PI / ref(dent_pitch)"/>
<def name="d_wave" expr="-(cos(k * x) - cos(PI * ref(duty))) / k"/>
<def name="d_band" expr="r_intersect(abs_smooth(x, 1e-3) - (ref(hw) - 8.0), abs_smooth(y, 1e-3) - (ref(hh) - 7.0))"/>
<field expr="r_intersect(d_wave, d_band)"/>
```

**Try it live:** Change `dent_pitch` or `slot_w` to dynamically add or widen warp dent slots across the loom comb.

<iframe
  src="/opencad/studio/?embed=true&cdml=/opencad/examples/textile/loom_heddle_comb_jig.cdml&gui=true"
  width="100%"
  height="440"
  style="border: 0; border-radius: 10px; margin: 12px 0;"
  loading="lazy"
  title="Rigid-Heddle Loom Comb Live Demo">
</iframe>

<a href="/opencad/studio/?cdml=/opencad/examples/textile/loom_heddle_comb_jig.cdml" target="_self">Open full editor in Studio ↗</a>

---

## Trick 4: Blended TPMS Metamaterials + B-Rep Mounting Plates

Blend Gyroid, Schwarz-P, and Schwarz-D minimal surfaces in one scalar field, grade the wall thickness along $Z$ with a linear ramp `t_loc = wall_t * (1 + density_grad * zn)`, and union solid B-Rep compression plates onto both ends via `<csg>`.

```xml
<def name="f_gyr" expr="sin(w*x)*cos(w*y) + sin(w*y)*cos(w*z) + sin(w*z)*cos(w*x)"/>
<def name="f_swp" expr="cos(w*x) + cos(w*y) + cos(w*z)"/>
<def name="f_swd" expr="sin(w*x)*sin(w*y)*sin(w*z) + sin(w*x)*cos(w*y)*cos(w*z) + cos(w*x)*sin(w*y)*cos(w*z) + cos(w*x)*cos(w*y)*sin(w*z)"/>
<def name="f_mix" expr="(ref(gyroid_w)*f_gyr + ref(schwarz_p_w)*f_swp + ref(schwarz_d_w)*f_swd) / w_sum"/>
<def name="d_lat" expr="abs_smooth(f_mix, 1e-4) - (0.5 * w * t_loc)"/>
```

**Try it live:** Adjust `gyroid_w`, `schwarz_p_w`, `schwarz_d_w`, and `density_grad` to morph the lattice topology in real time.

<iframe
  src="/opencad/studio/?embed=true&cdml=/opencad/examples/materials/tpms_metamaterial_core.cdml&gui=true"
  width="100%"
  height="440"
  style="border: 0; border-radius: 10px; margin: 12px 0;"
  loading="lazy"
  title="Unified TPMS Metamaterial Core Live Demo">
</iframe>

<a href="/opencad/studio/?cdml=/opencad/examples/materials/tpms_metamaterial_core.cdml" target="_self">Open full editor in Studio ↗</a>

---

## Trick 5: Right/Left Mirroring & Sculpted Surfaces (`foot_side`)

To mirror an asymmetric part (such as a right vs. left orthotic insole) without flipping triangle winding, keep the outer `<param-curve>` CCW and multiply only the asymmetric medial terms by `foot_side` (`+1` Right, `-1` Left, `0` Neutral). Then intersect the swept B-Rep silhouette with a smooth implicit heightfield `z - z_surf(x, y)`.

**Try it live:** Drag `foot_side` from `1` to `-1` to mirror between Right and Left insoles, or tune `arch_h` and `heel_cup_h`.

<iframe
  src="/opencad/studio/?embed=true&cdml=/opencad/examples/biomedical/orthotic_insole.cdml&gui=true"
  width="100%"
  height="440"
  style="border: 0; border-radius: 10px; margin: 12px 0;"
  loading="lazy"
  title="Custom Parametric Orthotic Insole Live Demo">
</iframe>

<a href="/opencad/studio/?cdml=/opencad/examples/biomedical/orthotic_insole.cdml" target="_self">Open full editor in Studio ↗</a>

---

Ready for more? Browse all 22 models in the [CDML Examples Catalog](/guide/examples) or dive into the [CDML v1.0 Specification](/reference/cdml-spec).
