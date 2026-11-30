extends Node3D
## Minimal repro: a Texture2DArrayRD made from a RenderingDevice 2D-array texture and given to a
## global `sampler2DArray` shader parameter in the same frame. The material's uniform set fails:
##   ERROR: Texture (binding: 1, index 0) needs to have the same type as the uniform
##          (expected: 2DArray, actual: 2D).
##   ERROR: Parameter "us" is null.
## and the mesh is not drawn. Waiting a frame before the global_shader_parameter_set (or setting
## the parameter only after `texture_rd_rid` has taken effect) avoids it.
## Run: godot --path . (a window), or with -- --wait to wait one frame first (no error).

const SHADER := """
shader_type spatial;
render_mode unshaded;
global uniform sampler2DArray layers HINT;
vec4 read(in sampler2DArray s, in vec3 uvw) {
	return texture(s, uvw);
}
void fragment() {
	ALBEDO = USE;
}
"""

func _ready() -> void:
	var wait := OS.get_cmdline_user_args().has("--wait")
	var rd := RenderingServer.get_rendering_device()
	var format := RDTextureFormat.new()
	format.texture_type = RenderingDevice.TEXTURE_TYPE_2D_ARRAY
	format.width = 64
	format.height = 64
	format.array_layers = 2
	var args0 := OS.get_cmdline_user_args()
	# --storage: as GodotOceanWaves makes its wave maps (RGBA16F, storage + sampling + update, no data)
	if args0.has("--storage"):
		format.format = RenderingDevice.DATA_FORMAT_R16G16B16A16_SFLOAT
		format.usage_bits = RenderingDevice.TEXTURE_USAGE_STORAGE_BIT | RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT | RenderingDevice.TEXTURE_USAGE_CAN_UPDATE_BIT
	else:
		format.format = RenderingDevice.DATA_FORMAT_R8G8B8A8_UNORM
		format.usage_bits = RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT | RenderingDevice.TEXTURE_USAGE_CAN_UPDATE_BIT
	var data := PackedByteArray()
	data.resize(64 * 64 * 4)
	data.fill(200)
	var rid := rd.texture_create(format, RDTextureView.new(), [] if args0.has("--storage") else [data, data])
	print("REPRO rd texture type=%s layers=%d" % [rd.texture_get_format(rid).texture_type, rd.texture_get_format(rid).array_layers])
	# --compute: the texture is also bound as a storage image2DArray in a compute uniform set and
	# filled by a compute pass (as GodotOceanWaves' fft_unpack writes its wave maps)
	if args0.has("--compute"):
		var source: RDShaderFile = load("res://fill.glsl")
		var shader_rid := rd.shader_create_from_spirv(source.get_spirv())
		var uniform := RDUniform.new()
		uniform.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE
		uniform.binding = 0
		uniform.add_id(rid)
		var set_rid := rd.uniform_set_create([uniform], shader_rid, 0)
		var pipeline := rd.compute_pipeline_create(shader_rid)
		var list := rd.compute_list_begin()
		rd.compute_list_bind_compute_pipeline(list, pipeline)
		rd.compute_list_bind_uniform_set(list, set_rid, 0)
		rd.compute_list_dispatch(list, 8, 8, 2)
		rd.compute_list_end()
		print("REPRO compute set valid=%s" % rd.uniform_set_is_valid(set_rid))
	var args := OS.get_cmdline_user_args()
	# --blank: the global starts as a plain Texture2DArray and the material is drawn with it first
	# --clear: texture_rd_rid is set to RID() before the real one (as GodotOceanWaves' water.gd does)
	var blank := Texture2DArray.new()
	blank.create_from_images([Image.create(1, 1, false, Image.FORMAT_RGBAH), Image.create(1, 1, false, Image.FORMAT_RGBAH)])
	# (--project: the global is declared in project.godot with an empty value, as GodotOceanWaves'
	# demo declares it; otherwise it is added here)
	if not args.has("--project"):
		RenderingServer.global_shader_parameter_add(&"layers", RenderingServer.GLOBAL_VAR_TYPE_SAMPLER2DARRAY, blank if args.has("--blank") else null)
	var shader := Shader.new()
	shader.code = SHADER.replace("HINT", " : hint_normal" if args.has("--normal") else "").replace("USE", "read(layers, vec3(UV, 0.0)).rgb" if args.has("--function") else "texture(layers, vec3(UV, 0.0)).rgb")
	var material := ShaderMaterial.new()
	material.shader = shader
	var mesh := MeshInstance3D.new()
	mesh.mesh = BoxMesh.new()
	mesh.material_override = material
	add_child(mesh)
	var camera := Camera3D.new()
	camera.position = Vector3(0, 0, 3)
	add_child(camera)
	if args.has("--blank"):
		for i in 5:
			await get_tree().process_frame
	var texture := Texture2DArrayRD.new()
	if args.has("--clear"):
		texture.texture_rd_rid = RID()
	texture.texture_rd_rid = rid
	if wait:
		await get_tree().process_frame
	RenderingServer.global_shader_parameter_set(&"layers", texture)
	# --free: the texture is let go while the material still uses it (as an add-on does when its
	# node is freed): Godot then hands the global a placeholder, which must be a 2D array too
	if args.has("--free"):
		for i in 5:
			await get_tree().process_frame
		texture.texture_rd_rid = RID()
		RenderingServer.global_shader_parameter_set(&"layers", texture)
		material.set_shader_parameter("nudge", 1.0)   # (any change: the material is made again)
	print("REPRO renderer=%s driver=%s adapter=%s godot=%s wait=%s" % [RenderingServer.get_current_rendering_method(), RenderingServer.get_current_rendering_driver_name(), RenderingServer.get_video_adapter_name(), Engine.get_version_info()["string"], wait])
	for i in 30:
		await get_tree().process_frame
	await RenderingServer.frame_post_draw
	var c := get_viewport().get_texture().get_image().get_pixel(get_viewport().size.x / 2, get_viewport().size.y / 2)
	print("REPRO centre pixel=%s (the box is drawn when it is about 0.78 grey; the clear colour otherwise)" % c)
	get_tree().quit()
