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

## Being looked into

- **Metal: a material with a global `sampler2DArray` fed by a compute-written
  `Texture2DArrayRD` fails.** The errors are "Texture (binding: 1, index 0) needs to have the
  same type as the uniform (expected: 2DArray, actual: 2D)" and `Parameter "us" is null`, with
  fence timeouts. It is seen with GodotOceanWaves (eduardonoso/GodotOceanWaves `ca18b76`) on an
  Apple M3 Max.
