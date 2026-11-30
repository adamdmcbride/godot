# GodotOceanWaves on Metal: root causes and fixes

Not yet offered upstream. Two separate bugs. Both are fixed, both have a repro, and both were
tested on
Godot 4.8 rc1 (official and a dev build), Forward+, Metal, Apple M3 Max.

## 1. The add-on: missing compute barriers (the garbage ocean)

**Where to offer it:** eduardonoso/GodotOceanWaves, the fork at `ca18b76`. Its parent,
2Retr0/GodotOceanWaves, if the fork's author wants it there too.

**What goes wrong.** `WaveGenerator._update()` records a cascade's passes in one compute list:
spectrum, modulate, FFT (rows), transpose, FFT, unpack. Each pass reads the storage
buffer or image the one before wrote. There is only one `compute_list_add_barrier`, after the
transpose, and the comment there says "FIXME: Why is a barrier only needed here?!". `update()`
also records several cascades in one list.

Within a compute list the GPU may run dispatches at the same time unless a barrier separates
them. Some Vulkan drivers happen to finish them in order. Metal overlaps them. The later passes
then read data that is not written yet. You see:
- the displacement and normal maps hold garbage: the water is one huge smear, or spikes and
  stripes;
- "timeout waiting for fence", repeatedly;
- in a dev build: "Tracker can't have more than one type of usage in the same compute list.
  Compute list usage is Storage Image Read Write and the requested usage is Storage Image Read."

**Fix.** Add a barrier after every pass whose output the next pass reads: after spectrum, after
modulate, after each FFT and the transpose, and after unpack (the next cascade in the same list
reuses the buffers). It is 6 lines, in `oceanwaves-metal-barriers.patch`.

With it, on Metal: a correct ocean (`before-after.png`), no fence timeouts, and no tracker
error. The patch was also checked with the threadgroup sizes unchanged (1024 per group), which
rules those out.

**Repro.** `repro/`: the add-on's `water/`, `shaders/` and `render_context.gd` under
`addons/ocean_waves` (MIT, its `LICENSE` included; paths rewritten), plus `main.gd`. Run it with
`godot --path repro`. `user://ocean.png` is the picture. To fix it, apply the patch to
`repro/addons/ocean_waves/water/wave_generator.gd`; the patch's paths are the add-on's own
(`assets/water/...`).

## 2. Godot: `TextureLayeredRD.get_rid()` makes a 2D placeholder

**Where to offer it:** godotengine/godot. It is committed on this branch: "TextureLayeredRD,
Texture3DRD: make placeholders of their own type" (scene/resources/texture_rd.cpp).

**What goes wrong.** When no RD texture is set, or one has been cleared,
`TextureLayeredRD::get_rid()` and `Texture3DRD::get_rid()` create
`texture_2d_placeholder_create()`, a plain 2D texture. A material that uses the texture as a
global `sampler2DArray` (or a cubemap or 3D sampler) then cannot make its uniform set:

```
ERROR: Texture (binding: 1, index 0) needs to have the same type as the uniform (expected: 2DArray, actual: 2D).
ERROR: Parameter "us" is null.
ERROR: Uniforms were never supplied for set (3) at the time of drawing, which are required by the pipeline.   (every frame)
```

The mesh is no longer drawn. With GodotOceanWaves this happens when its node is freed: its
predelete clears `texture_rd_rid` while the water material still reads the global.

**Fix.** Make the placeholder of the texture's own type:
- `texture_2d_layered_placeholder_create()` with the layered type (2D array, cubemap, cubemap
  array);
- `texture_3d_placeholder_create()` for `Texture3DRD`.

**Minimal repro (no add-on):** `../texturelayeredrd-placeholder/repro`, run with
`godot --path . -- --free`. A box uses a
global `sampler2DArray` fed by a `Texture2DArrayRD`, which is then cleared.
- Official 4.8 rc1: the errors above, and the box disappears.
- With the fix: no errors, and the box stays, drawn with the placeholder's colour.

**Note on upstream.** The fork's two earlier pull requests to godotengine/godot were closed.
Check Godot's contribution rules on AI-assisted changes before offering this one, and say how it
was made.
