#!/bin/bash
# Baked shader export test: volumetric fog must load and draw the same with the shader
# baker on as with it off (Metal). Before the fix, the baked fog shader failed with
# "Not enough bytes for uniform in shader container" and fog was not drawn.
#
#   misc/tests/baked_fog_export/run.sh <editor binary> <macos template zip> <work dir>
#   (MIN_MACOS_ARM64=14.0 exports for that arm64 minimum; default: the preset's own)
#
# The editor bakes; the template is the build under test. Runs each export twice: the
# first start compiles what could not be baked, the second loads it from the user cache.
# Prints BAKED_FOG_EXPORT_PASS or BAKED_FOG_EXPORT_FAIL <reason>; exit code 0 on pass.
set -u
EDITOR=$1
TEMPLATE=$2
WORK=$3
HERE=$(cd "$(dirname "$0")" && pwd)
rm -rf "$WORK" && mkdir -p "$WORK"
export HOME="$WORK/home" && mkdir -p "$HOME"  # the editor's settings; never the user's
fail() { echo "BAKED_FOG_EXPORT_FAIL $*"; exit 1; }

for mode in off on; do
	P="$WORK/project-$mode"
	cp -R "$HERE/project" "$P"
	baker=false; [ "$mode" = on ] && baker=true
	cat > "$P/export_presets.cfg" <<CFG
[preset.0]

name="mac"
platform="macOS"
runnable=true
export_filter="all_resources"
export_path="$WORK/out-$mode/Test.zip"

[preset.0.options]

binary_format/architecture="universal"
application/bundle_identifier="org.godotengine.bakedfogtest"
codesign/codesign=0
notarization/notarization=0
shader_baker/enabled=$baker
${MIN_MACOS_ARM64:+application/min_macos_version_arm64="$MIN_MACOS_ARM64"}
custom_template/release="$TEMPLATE"
custom_template/debug="$TEMPLATE"
CFG
	mkdir -p "$WORK/out-$mode"
	"$EDITOR" --headless --path "$P" --import > "$WORK/import-$mode.log" 2>&1
	# Not headless: the baker needs a rendering device.
	"$EDITOR" --path "$P" --export-release mac "$WORK/out-$mode/Test.zip" > "$WORK/export-$mode.log" 2>&1 || fail "export $mode"
	if [ "$mode" = on ]; then
		grep -q "Baking shaders" "$WORK/export-$mode.log" || fail "nothing baked (see $WORK/export-$mode.log)"
		grep -q "limited to SPIR-V" "$WORK/export-$mode.log" && fail "baked to SPIR-V only; install Xcode's Metal Toolchain"
	fi
	(cd "$WORK/out-$mode" && unzip -q Test.zip) || fail "unzip $mode"
	APP=$(ls -d "$WORK/out-$mode"/*.app | head -1)
	BIN=$(ls "$APP/Contents/MacOS/" | head -1)
	# Each export starts with an empty user shader cache, which is read before the baked one.
	RUN_HOME="$WORK/home-run-$mode" && mkdir -p "$RUN_HOME"
	for run in 1 2; do
		HOME="$RUN_HOME" "$APP/Contents/MacOS/$BIN" -- --shot "$WORK/$mode-$run.png" > "$WORK/run-$mode-$run.log" 2>&1
		grep -q "BAKED_FOG_FRAME" "$WORK/run-$mode-$run.log" || fail "no frame ($mode run $run)"
		if grep -E "Not enough bytes|Failed to parse shader container|version_is_valid|ERROR: Parameter \"shader\" is null" "$WORK/run-$mode-$run.log"; then
			fail "errors in $mode run $run (see $WORK/run-$mode-$run.log)"
		fi
	done
done

# Fog drawn alike: baked against unbaked, measured against unbaked run twice.
cat > "$WORK/compare.gd" <<'GD'
extends SceneTree
func _diff(a: String, b: String) -> float:
	var x := Image.load_from_file(a)
	var y := Image.load_from_file(b)
	var total := 0.0
	for j in x.get_height():
		for i in x.get_width():
			var p := x.get_pixel(i, j)
			var q := y.get_pixel(i, j)
			total += absf(p.r - q.r) + absf(p.g - q.g) + absf(p.b - q.b)
	return total * 255.0 / (3.0 * x.get_width() * x.get_height())
func _initialize() -> void:
	var w: String = OS.get_cmdline_user_args()[0]
	print("BAKED_FOG_DIFF yardstick=%.3f baked=%.3f baked_cached=%.3f" % [_diff(w + "/off-1.png", w + "/off-2.png"), _diff(w + "/off-1.png", w + "/on-1.png"), _diff(w + "/off-1.png", w + "/on-2.png")])
	quit()
GD
LINE=$("$EDITOR" --headless --script "$WORK/compare.gd" -- "$WORK" 2>&1 | grep BAKED_FOG_DIFF)
echo "$LINE"
[ -n "$LINE" ] || fail "compare"
python3 - "$LINE" <<'PY' || fail "fog differs: $LINE"
import sys
v = dict(kv.split("=") for kv in sys.argv[1].split()[1:])
limit = max(0.5, 2 * float(v["yardstick"]))
sys.exit(0 if float(v["baked"]) <= limit and float(v["baked_cached"]) <= limit else 1)
PY
echo "BAKED_FOG_EXPORT_PASS"
