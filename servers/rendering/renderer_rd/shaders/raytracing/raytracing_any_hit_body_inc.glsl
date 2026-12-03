// Body of the any-hit stage of scene_raytracing_raygen.glsl, as a function. The ray-tracing pipeline
// calls it from that stage's main(); scene_raytracing_compute.glsl calls it from rt_cs_trace() (ray queries).


void rt_any_hit_main() {
	uint geometry_idx = RT_HIT_GEOMETRY_IDX;
	GeometryData geom = geometries[geometry_idx];
	MaterialData mat = rt_entry_material(geometry_idx);
	bool transparent = (mat.flags & RT_MAT_FLAG_TRANSPARENT) != 0u;
	bool alpha_scissor = (mat.flags & RT_MAT_FLAG_ALPHA_SCISSOR) != 0u;
	if (!transparent && !alpha_scissor) {
		return; // Ordinary opaque shadow candidate: accept immediately.
	}

	uint i0, i1, i2;
	get_triangle_indices(geom, i0, i1, i2);
	vec3 bary = vec3(1.0 - attribs.x - attribs.y, attribs.x, attribs.y);

	float hit_alpha = 1.0;
	vec3 hit_tint = vec3(1.0);
	float scissor_threshold = -1.0;

#ifdef RT_CUSTOM_HIT_GROUP
	// Compute hit data inline (cannot include closest_hit_common_inc here).
	uint rt_geometry_idx = geometry_idx;
	vec2 rt_uv = fetch_uv(geom, i0, i1, i2, bary);
	vec2 rt_uv2 = fetch_uv2(geom, i0, i1, i2, bary);
	TBNResult ah_tbn = fetch_tbn(geom, i0, i1, i2, bary);

	mat3 model_rotation = mat3(RT_OBJECT_TO_WORLD);
	mat3 normal_matrix = mat3(
			normalize(model_rotation[0]),
			normalize(model_rotation[1]),
			normalize(model_rotation[2]));

	vec3 rt_normal = normalize(normal_matrix * ah_tbn.normal);
	vec3 rt_tangent = normalize(normal_matrix * ah_tbn.tangent);
	vec3 rt_bitangent = cross(rt_normal, rt_tangent) * ah_tbn.bitangent_sign;

	bool rt_front_face = rt_triangle_front_facing(geom);
	rt_normal = rt_side_checked_normal(geom, rt_normal, rt_front_face);

	vec3 rt_hit_pos = RT_WORLD_RAY_ORIGIN + RT_WORLD_RAY_DIRECTION * RT_HIT_T;
	vec4 rt_color = fetch_color(geom, i0, i1, i2, bary);

#include "raytracing_custom_fragment_inc.glsl"

	hit_alpha = alpha;
	hit_tint = clamp(albedo, vec3(0.0), vec3(1.0));
	scissor_threshold = alpha_scissor_threshold;
#else
	// HG0: StandardMaterial3D alpha evaluation.
	{
		vec3 world_pos = RT_WORLD_RAY_ORIGIN + RT_WORLD_RAY_DIRECTION * RT_HIT_T;
		vec3 world_normal = vec3(0.0, 1.0, 0.0);
		if ((mat.flags & RT_MAT_FLAG_TRIPLANAR) != 0u) {
			// Only triplanar needs a normal, and fetching the frame is not free.
			TBNResult ah_tbn = fetch_tbn(geom, i0, i1, i2, bary);
			world_normal = normalize(mat3(RT_OBJECT_TO_WORLD) * ah_tbn.normal);
		}

		MaterialUV muv = material_uv_from_world(mat, geom, fetch_uv(geom, i0, i1, i2, bary), world_pos, world_normal);
		vec4 albedo_tex = material_uv_sample(mat.albedo_texture, muv, mat.flags);
		hit_alpha = albedo_tex.a * mat.albedo_color.a;
		hit_tint = clamp(albedo_tex.rgb * mat.albedo_color.rgb, vec3(0.0), vec3(1.0));
	}
#endif
	hit_alpha = rt_entry_alpha(mat, hit_alpha, scissor_threshold >= 0.0 ? scissor_threshold : 0.5);

	uint blend_class = (mat.flags & RT_MAT_BLEND_CLASS_MASK) >> RT_MAT_BLEND_CLASS_SHIFT;
	if (blend_class == RT_BLEND_CLASS_PREMULT && hit_alpha > 1e-6) {
		hit_tint = clamp(hit_tint / hit_alpha, vec3(0.0), vec3(1.0));
	}

	if ((mat.flags & RT_MAT_FLAG_INSTANCE_FADE) != 0u) {
		// rt_entry_alpha() zeroes scissored texels; the fade alone never reaches 0 (fully faded entries are culled).
		if (hit_alpha <= 0.0) {
			RT_IGNORE_INTERSECTION;
		}
	} else if (scissor_threshold >= 0.0) {
		if (hit_alpha < scissor_threshold) {
			RT_IGNORE_INTERSECTION;
		}
	} else if (!transparent && hit_alpha < 0.5) {
		RT_IGNORE_INTERSECTION;
	}
	// Alpha-0 texels of Mix/OIT/Add/Sub layers contribute nothing; skip them so
	// they don't spend a peel layer or take the first-layer depth/guide slot
	// from what's behind (glyph hull in front of its outline). Premult and Mul
	// carry light at alpha 0; depth_draw_always keeps raster's occlude-at-zero.
	if (transparent && hit_alpha < (1.0 / 255.0) &&
			blend_class != RT_BLEND_CLASS_PREMULT && blend_class != RT_BLEND_CLASS_MUL &&
			(mat.flags & RT_MAT_FLAG_DEPTH_DRAW_ALWAYS) == 0u) {
		RT_IGNORE_INTERSECTION;
	}
	// Transparent shadow candidates use stochastic coverage. Surviving rays
	// accumulate a colored filter in the existing throughput payload.
	if (transparent && is_shadow_ray(payload.packed_bounces_flags)) {
		PathState shadow_ps = path_unpack(payload);
		float shadow_alpha = clamp(hit_alpha, 0.0, 1.0);
		bool blocks_light = rand(shadow_ps.rng_state) < shadow_alpha;
		if (!blocks_light) {
			shadow_ps.throughput *= mix(vec3(1.0), hit_tint, shadow_alpha);
		}
		path_pack(payload, shadow_ps);
		if (!blocks_light) {
			RT_IGNORE_INTERSECTION;
		}
	}
}
