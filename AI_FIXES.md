# godot-ai-fixes

Fixes for the Godot Engine, found and made with AI agents (Claude) while building the game
Command on Godot. Each fix is a separate commit on the `ai-fixes` branch, on top of a Godot
release. The branch name says which release: this one is on 4.8-rc1 (`7c97c2977`). Where a fix
is worth it upstream, it is offered there as a pull request of its own.

This project is not affiliated with or endorsed by the Godot Foundation. "Godot" is a
trademark of the Godot Foundation. The code is Godot's, under its MIT licence (`LICENSE.txt`,
`COPYRIGHT.txt`); the fixes are under the same licence.

## The fixes

| Commit | What | Upstream |
| --- | --- | --- |
| Texture streaming: Spread material feedback writes over several frames | material feedback writes no longer all land on one frame | godotengine/godot#125910 (closed) |
| macOS: Fall back to Metal when Vulkan is not compiled in | a build without Vulkan starts on Metal instead of failing | godotengine/godot#125915 (closed) |
| TextureLayeredRD, Texture3DRD: make placeholders of their own type | when the RD texture has not been set or has been cleared, the placeholder is now a 2D array, cubemap or 3D texture, as the texture is. Before, it was always a plain 2D texture, so a material using it as a global `sampler2DArray` failed with "expected: 2DArray, actual: 2D" and was not drawn. Repro: `ai_fixes/texturelayeredrd-placeholder/` | not yet offered |

## Found while doing this, not Godot's

- **GodotOceanWaves on Metal** (eduardonoso/GodotOceanWaves `ca18b76`): the add-on records its
  wave passes (spectrum, modulate, FFT, transpose, FFT, unpack) in one compute list with one
  barrier, so on Metal the passes overlap and read data that has not been written yet. The waves
  come out garbage, with fence timeouts and, in a dev build, "Tracker can't have more than one
  type of usage in the same compute list". A barrier between every dependent pass fixes it. The patch,
  the repro and a before/after picture are in `ai_fixes/godotoceanwaves-metal/`. It belongs to
  the add-on, not to Godot, and is not yet offered there.
