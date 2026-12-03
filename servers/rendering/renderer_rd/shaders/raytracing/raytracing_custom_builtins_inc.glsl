// Built-ins and outputs of custom-material shading in ray-tracing hit groups, shared by every custom
// material (raytracing_custom_globals_inc.glsl holds what is each material's own).
// Requires: bindless_textures[], MaterialData.

// Shared vertex/fragment built-ins at global scope so that the vertex function,
// texture #defines, and fragment_globals functions can all access them.
// Assigned to real hit values in main() before use.
MaterialData rt_mat; // Assigned in main() before rt_run_fragment_shader() is called.
vec3 vertex;
vec3 normal;
vec3 tangent;
vec3 binormal;
vec2 uv_interp;
vec2 uv2_interp;
vec4 color_interp;
vec3 view;
mat4 read_model_matrix;
mat3 model_normal_matrix;
// Writable so vertex code can override them (billboard shaders).
mat4 rt_modelview_matrix;
mat3 rt_modelview_normal_matrix;
mat4 read_view_matrix;
mat4 inv_view_matrix;
mat4 projection_matrix;
mat4 inv_projection_matrix;
float global_time;
vec2 read_viewport_size;
bool rt_front_facing;
vec2 rt_screen_uv;
vec4 rt_frag_coord;
float alpha_antialiasing_edge;
vec2 alpha_texture_coordinate;
// Vertex-stage built-ins with no RT equivalent; writes are discarded.
vec4 position;
vec4 instance_custom; // Filled by hit setup only when the material uses INSTANCE_CUSTOM.
float rt_point_size;
int rt_instance_id;
int rt_vertex_id;
float roughness;
uvec4 bone_attrib;
vec4 weight_attrib;
vec4 custom0_attrib;
vec4 custom1_attrib;
vec4 custom2_attrib;
vec4 custom3_attrib;
vec3 eye_offset;
float global_prev_time;

// Global so rt_run_fragment_shader() can `return` on discard and keep its outputs.
vec3 albedo;
float alpha;
float metallic;
float specular;
vec3 emission;
float emission_indirect;
vec3 normal_map;
float normal_map_depth;
float ao;
float ao_light_affect;
vec3 backlight;
float sss_strength;
float rim;
float rim_tint;
float clearcoat;
float clearcoat_roughness;
float anisotropy;
vec2 anisotropy_flow;
float alpha_scissor_threshold; // Negative until the shader writes ALPHA_SCISSOR_THRESHOLD; 0 keeps every texel, as in raster.
float alpha_hash_scale;
vec3 light_vertex;
vec2 rt_point_coord;
float rt_depth;
float premul_alpha;
vec4 custom_radiance;
vec4 custom_irradiance;
vec4 transmittance_color;
float transmittance_depth;
float transmittance_boost;
// Raster-only builtin. FOG writes are discarded.
vec4 fog;

#ifndef ViewIndex
#define ViewIndex 0
#endif
#ifndef SHADER_SPACE_FAR
#define SHADER_SPACE_FAR 0.0
#endif

// Screen/depth textures are unavailable in RT -- alias to bindless slot 0
// so shaders that reference them still compile (reads return dummy values).
// Use SCENE_DEPTH instead of hint_depth_texture for correct RT behavior.
#define depth_buffer bindless_textures[0]
#define color_buffer bindless_textures[0]
#define normal_roughness_buffer bindless_textures[0]

// SCENE_DEPTH; far (0.0) except for primary transparent hits.
float rt_scene_depth;

// No derivatives in hit shaders; non-zero keeps 1.0 / fwidth() finite.
const float RT_FWIDTH_EPSILON = 1e-6;

float rt_fwidth(float value) {
	return RT_FWIDTH_EPSILON;
}

vec2 rt_fwidth(vec2 value) {
	return vec2(RT_FWIDTH_EPSILON);
}

vec3 rt_fwidth(vec3 value) {
	return vec3(RT_FWIDTH_EPSILON);
}

vec4 rt_fwidth(vec4 value) {
	return vec4(RT_FWIDTH_EPSILON);
}

// dFdx() and dFdy() of custom materials: a hit has no neighbouring pixels, so nothing changes across it.
#define RT_ZERO_DERIVATIVE(m_name)                     \
	float m_name(float p_value) { return 0.0; }        \
	vec2 m_name(vec2 p_value) { return vec2(0.0); }    \
	vec3 m_name(vec3 p_value) { return vec3(0.0); }    \
	vec4 m_name(vec4 p_value) { return vec4(0.0); }
RT_ZERO_DERIVATIVE(rt_dFdx)
RT_ZERO_DERIVATIVE(rt_dFdy)
#undef RT_ZERO_DERIVATIVE

// Defaults, set before each custom-material evaluation (the compute form runs many in one invocation).
void rt_custom_builtins_reset() {
	vertex = vec3(0.0);
	normal = vec3(0.0, 0.0, 1.0);
	tangent = vec3(1.0, 0.0, 0.0);
	binormal = vec3(0.0, 1.0, 0.0);
	uv_interp = vec2(0.0);
	uv2_interp = vec2(0.0);
	color_interp = vec4(1.0);
	view = vec3(0.0, 0.0, -1.0);
	read_model_matrix = mat4(1.0);
	model_normal_matrix = mat3(1.0);
	rt_modelview_matrix = mat4(1.0);
	rt_modelview_normal_matrix = mat3(1.0);
	read_view_matrix = mat4(1.0);
	inv_view_matrix = mat4(1.0);
	projection_matrix = mat4(1.0);
	inv_projection_matrix = mat4(1.0);
	global_time = 0.0;
	read_viewport_size = vec2(1.0);
	rt_front_facing = true;
	rt_screen_uv = vec2(0.0);
	rt_frag_coord = vec4(0.0);
	alpha_antialiasing_edge = 0.0;
	alpha_texture_coordinate = vec2(0.0);
	position = vec4(0.0);
	instance_custom = vec4(0.0);
	rt_point_size = 1.0;
	rt_instance_id = 0;
	rt_vertex_id = 0;
	roughness = 0.5;
	bone_attrib = uvec4(0);
	weight_attrib = vec4(0.0);
	custom0_attrib = vec4(0.0);
	custom1_attrib = vec4(0.0);
	custom2_attrib = vec4(0.0);
	custom3_attrib = vec4(0.0);
	eye_offset = vec3(0.0);
	global_prev_time = 0.0;
	albedo = vec3(1.0);
	alpha = 1.0;
	metallic = 0.0;
	specular = 0.5;
	emission = vec3(0.0);
	emission_indirect = 1.0;
	normal_map = vec3(0.5, 0.5, 1.0);
	normal_map_depth = 1.0;
	ao = 1.0;
	ao_light_affect = 0.0;
	backlight = vec3(0.0);
	sss_strength = 0.0;
	rim = 0.0;
	rim_tint = 0.0;
	clearcoat = 0.0;
	clearcoat_roughness = 0.0;
	anisotropy = 0.0;
	anisotropy_flow = vec2(1.0, 0.0);
	alpha_scissor_threshold = -1.0;
	alpha_hash_scale = 1.0;
	light_vertex = vec3(0.0);
	rt_point_coord = vec2(0.0);
	rt_depth = 0.0;
	premul_alpha = 1.0;
	custom_radiance = vec4(0.0);
	custom_irradiance = vec4(0.0);
	transmittance_color = vec4(0.0);
	transmittance_depth = 0.0;
	transmittance_boost = 0.0;
	fog = vec4(0.0);
	rt_scene_depth = 0.0;
}
