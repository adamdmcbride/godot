extends Node3D
## Draws volumetric fog lit by a light, then saves frame 90 to the path after "--shot".
## Prints BAKED_FOG_FRAME <path> once saved.

var frames := 0


func _ready() -> void:
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color(0.05, 0.06, 0.08)
	env.volumetric_fog_enabled = true
	env.volumetric_fog_density = 0.06
	env.volumetric_fog_albedo = Color(0.9, 0.9, 1.0)
	var world := WorldEnvironment.new()
	world.environment = env
	add_child(world)
	var light := OmniLight3D.new()
	light.omni_range = 12.0
	light.light_energy = 6.0
	light.light_volumetric_fog_energy = 4.0
	light.position = Vector3(0, 2, 0)
	add_child(light)
	var box := MeshInstance3D.new()
	box.mesh = BoxMesh.new()
	add_child(box)
	var volume := FogVolume.new()
	volume.size = Vector3(4, 2, 4)
	volume.position = Vector3(2, 0, 0)
	add_child(volume)
	var camera := Camera3D.new()
	camera.position = Vector3(0, 1.5, 6)
	add_child(camera)
	camera.look_at(Vector3.ZERO)


func _process(_delta: float) -> void:
	frames += 1
	if frames != 90:
		return
	var args := OS.get_cmdline_user_args()
	var at := args.find("--shot")
	if at >= 0 and at + 1 < args.size():
		get_viewport().get_texture().get_image().save_png(args[at + 1])
		print("BAKED_FOG_FRAME ", args[at + 1])
	get_tree().quit()
