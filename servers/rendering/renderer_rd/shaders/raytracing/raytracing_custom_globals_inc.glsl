// A custom material's own globals for RT hit groups (closest-hit and any-hit): its uniform block, textures,
// functions, and the hit setup. The compute form (scene_raytracing_compute.glsl) holds one copy per material.
// Include under #ifdef RT_CUSTOM_HIT_GROUP, outside main().
// Requires: bindless_textures[] and rt_entry_material() already declared.

#include "raytracing_custom_builtins_inc.glsl"

layout(buffer_reference, std140) readonly buffer CustomMaterialUniforms{
	/* RT_CUSTOM_UNIFORM_MEMBERS */
};

CustomMaterialUniforms material = CustomMaterialUniforms(uint64_t(0));

/* RT_CUSTOM_TEXTURE_DEFINES */
/* RT_CUSTOM_FRAGMENT_GLOBALS */

/* RT_CUSTOM_VERTEX_FUNCTION */
/* RT_CUSTOM_FRAGMENT_FUNCTION */

// Sets the built-ins of a hit for the material's vertex() and fragment() code, then runs them.
void rt_custom_fragment_setup(uint rt_geometry_idx, vec3 rt_hit_pos, vec2 rt_uv, vec2 rt_uv2, vec4 rt_color, vec3 rt_normal,
		vec3 rt_tangent, vec3 rt_bitangent, bool rt_front_face) {
	rt_custom_builtins_reset();
#include "raytracing_custom_fragment_inc.glsl"
}
