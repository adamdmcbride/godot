# TextureLayeredRD / Texture3DRD placeholders of the wrong type

The fix is the commit "TextureLayeredRD, Texture3DRD: make placeholders of their own type" on
this branch (scene/resources/texture_rd.cpp). The bug and the fix are described in
`../godotoceanwaves-metal/README.md`, part 2.

`repro/` is a minimal project: a box whose material reads a global `sampler2DArray` fed by a
`Texture2DArrayRD`, which is then cleared.

    godot --path repro -- --free

- Godot 4.8 rc1 (official, Metal): "Texture (binding: 1, index 0) needs to have the same type as
  the uniform (expected: 2DArray, actual: 2D)", then "Uniforms were never supplied..." every
  frame, and the box disappears.
- With the fix: no errors, and the box stays, drawn with the placeholder's colour.

The other switches (`--storage`, `--compute`, `--blank`, `--clear`, `--normal`, `--function`,
`--project`, `--wait`) are the variants tried while looking for the cause; none of them fails
on its own.
