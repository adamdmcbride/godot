extends Node3D
## GodotOceanWaves (eduardonoso/GodotOceanWaves ca18b76, its water as the demo sets it up) over
## nothing, looked at from above; a picture is saved to user://ocean.png.
const WATER := "res://addons/ocean_waves/water/water.gd"
const CASCADE := "res://addons/ocean_waves/water/wave_cascade_parameters.gd"
const CASCADES := [
	[88.0, 1.0, 1.0, 10.0, 20.0, 150.0, 0.2, 0.5, 8.0],
	[57.0, 0.75, 1.0, 5.0, 15.0, 150.0, 0.4, 0.5, 0.0],
	[16.0, 0.0, 0.25, 20.0, 20.0, 550.0, 0.4, 0.25, 3.0],
]

func _ready() -> void:
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-50, 30, 0)
	add_child(sun)
	var camera := Camera3D.new()
	camera.position = Vector3(0, 30, 60)
	add_child(camera)
	camera.look_at(Vector3(0, 0, 0))
	var cascade_script: Script = load(CASCADE)
	var cascades: Array[Resource] = []
	for values in CASCADES:
		var c = cascade_script.new()
		c.tile_length = Vector2(values[0], values[0])
		c.displacement_scale = values[1]
		c.normal_scale = values[2]
		c.wind_speed = values[3]
		c.wind_direction = values[4]
		c.fetch_length = values[5]
		c.spread = values[6]
		c.whitecap = values[7]
		c.foam_amount = values[8]
		cascades.append(c)
	var water := (load(WATER) as Script).new() as MeshInstance3D
	water.set("mesh_quality", 0)            # (the low clipmap: assigns the mesh)
	var mat: ShaderMaterial = load("res://addons/ocean_waves/water/mat_water.tres")
	var code := mat.shader.code
	var args := OS.get_cmdline_user_args()
	# variants, to find what in the water shader makes its uniform set fail
	if args.has("--no-bicubic"):
		code = code.replace("mix(texture_bicubic(normals, coords), texture(normals, coords), min(1.0, ppm*0.1))", "texture(normals, coords)")
	if args.has("--no-vertex"):
		code = code.replace("displacement += texture(displacements, vec3(UV*scales.xy, float(i))).xyz * scales.z;", "")
	if args.has("--no-normals"):
		code = code.replace("mix(texture_bicubic(normals, coords), texture(normals, coords), min(1.0, ppm*0.1))", "vec4(0.0)").replace("float map_size = float(textureSize(normals, 0).x);", "float map_size = 256.0;")
	if args.has("--no-hint"):
		code = code.replace("global uniform sampler2DArray normals : hint_normal;", "global uniform sampler2DArray normals;")
	if args.has("--no-globals"):
		code = code.replace("global uniform sampler2DArray displacements;", "").replace("global uniform sampler2DArray normals : hint_normal;", "").replace("global uniform sampler2DArray normals;", "")
	if args.has("--no-params"):
		pass
	if args.has("--no-texturesize"):
		code = code.replace("float map_size = float(textureSize(normals, 0).x);", "float map_size = 256.0;")
	if code != mat.shader.code:
		var shader := Shader.new()
		shader.code = code
		mat.shader = shader
	print("REPRO variant ", args)
	water.material_override = mat
	if OS.get_cmdline_user_args().has("--compute-only"):
		# (only the wave generator: its compute passes, the water never drawn)
		water.set("parameters", Array(cascades, TYPE_OBJECT, &"Resource", cascade_script))
		print("REPRO set up; updating without drawing")
		for i in 60:
			water.call("_update_water", 1.0 / 30.0)
			if water.get("wave_generator") != null and water.wave_generator.get_parent() == null:
				add_child(water.wave_generator)
			await get_tree().process_frame
		print("REPRO updates done")
	else:
		if not args.has("--no-params"):
			water.set("parameters", Array(cascades, TYPE_OBJECT, &"Resource", cascade_script))
		_inspect(water, "after setup")
		add_child(water)
		for i in 3:
			await get_tree().process_frame
		_inspect(water, "3 frames later")
	print("REPRO renderer=%s driver=%s adapter=%s godot=%s" % [RenderingServer.get_current_rendering_method(), RenderingServer.get_current_rendering_driver_name(), RenderingServer.get_video_adapter_name(), Engine.get_version_info()["string"]])
	for i in 120:
		await get_tree().process_frame
	await RenderingServer.frame_post_draw
	get_viewport().get_texture().get_image().save_png("user://ocean.png")
	print("REPRO saved ", ProjectSettings.globalize_path("user://ocean.png"))
	get_tree().quit()


func _inspect(water, when: String) -> void:
	var rd := RenderingServer.get_rendering_device()
	for name in ["displacement_maps", "normal_maps"]:
		var tex = water.get(name)
		var rs_rid: RID = tex.get_rid()
		var rd_rid: RID = tex.texture_rd_rid
		var rd_of_rs: RID = RenderingServer.texture_get_rd_texture(rs_rid)
		var fmt_own = rd.texture_get_format(rd_rid) if rd_rid.is_valid() else null
		var fmt_rs = rd.texture_get_format(rd_of_rs) if rd_of_rs.is_valid() else null
		print("REPRO %s %s: rd_rid=%s type=%s layers=%s | rs_rid=%s -> rd %s type=%s layers=%s same=%s" % [when, name, rd_rid, fmt_own.texture_type if fmt_own else "-", fmt_own.array_layers if fmt_own else "-", rs_rid, rd_of_rs, fmt_rs.texture_type if fmt_rs else "-", fmt_rs.array_layers if fmt_rs else "-", rd_rid == rd_of_rs])
	var g = RenderingServer.global_shader_parameter_get(&"displacements")
	print("REPRO %s global displacements = %s (same object: %s)" % [when, g, g == water.get("displacement_maps")])
