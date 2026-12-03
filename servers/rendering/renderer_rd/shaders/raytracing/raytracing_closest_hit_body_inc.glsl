// Body of the closest-hit stage of scene_raytracing_raygen.glsl, as a function. The ray-tracing pipeline
// calls it from that stage's main(); scene_raytracing_compute.glsl calls it from rt_cs_trace() (ray queries).


void rt_closest_hit_main() {
	HitData h = compute_hit_data();
	write_primary_hit_depth(h.hit_pos);
	write_primary_hit_velocity(h.hit_pos);

#ifdef RT_CUSTOM_HIT_GROUP
	uint rt_geometry_idx = h.geometry_idx;
	vec3 rt_hit_pos = h.hit_pos;
	vec2 rt_uv = h.uv;
	vec2 rt_uv2 = h.uv2;
	vec4 rt_color = h.color;
	vec3 rt_normal = h.geometry_normal;
	vec3 rt_tangent = h.tangent;
	vec3 rt_bitangent = h.bitangent;
	bool rt_front_face = h.is_front_face;

#include "raytracing_custom_fragment_inc.glsl"

	// Build MaterialResult from fragment outputs.
	MaterialResult m;
	m.albedo = albedo;
	m.alpha = alpha;
	m.roughness = roughness;
	m.metalness = metallic;
	m.specular = specular;
	m.emissive = emission * scene_data_block.data.emissive_exposure_normalization;
	m.emission_indirect = emission_indirect;
	m.backlight = backlight;
	// view space -> world space
	mat3 view_to_world = mat3(inv_view_matrix);
	m.normal = normalize(view_to_world * normal);

	// The vertex stage may have rewritten TANGENT/BINORMAL (triplanar mapping
	// does), so the shading frame comes from the shader, not the mesh TBN.
	vec3 world_tangent = normalize(view_to_world * tangent);
	vec3 world_bitangent = normalize(view_to_world * binormal);

	// Apply normal map if it was written.
	vec3 ts_normal = vec3(0.0, 0.0, 1.0);
	if (normal_map != vec3(0.5, 0.5, 1.0)) {
		ts_normal.xy = normal_map.xy * 2.0 - 1.0;
		ts_normal.z = sqrt(max(0.0, 1.0 - dot(ts_normal.xy, ts_normal.xy)));
		vec3 mapped = world_tangent * ts_normal.x + world_bitangent * ts_normal.y + m.normal * ts_normal.z;
		m.normal = normalize(mix(m.normal, mapped, normal_map_depth));
	}

#ifdef RT_DECALS_ENABLED
	if (rt_decals_process(h, m)) {
		return;
	}
#endif

#ifdef RT_DEBUG_ENABLED
	{
		int VIS_MODE = int(get_rt_param(RT_PARAM_VIS_MODE));
		// VIS 23 (transparency heatmap) shades normally; raygen overrides the image.
		if (VIS_MODE != 0 && VIS_MODE != 23) {
			debug_visualize(VIS_MODE, debug_material_inputs(h, m, ts_normal, world_tangent, world_bitangent, h.uv, ao), m.alpha);
			return;
		}
	}
#endif // RT_DEBUG_ENABLED
	shade_and_bounce(h, m);
#else
	// HG0: StandardMaterial3D evaluation.
	MaterialData mat = rt_entry_material(h.geometry_idx);
	MaterialUV muv = material_uv_from_world(mat, geometries[h.geometry_idx], h.uv, h.hit_pos, h.geometry_normal);

	// Triplanar mapping derives its own tangent frame from the blend normal.
	if (muv.triplanar) {
		material_uv_triplanar_tangents(muv, h.tangent, h.bitangent);
	}

	// Normal mapping.
	vec3 tangent_space_normal = vec3(0.0, 0.0, 1.0);
	vec3 final_normal = h.geometry_normal;
	if ((mat.flags & RT_MAT_FLAG_HAS_NORMAL_MAP) != 0u) {
		vec3 normal_sample = material_uv_sample(mat.normal_texture, muv, mat.flags).rgb;
		tangent_space_normal.xy = normal_sample.xy * 2.0 - 1.0;
		tangent_space_normal.z = sqrt(max(0.0, 1.0 - dot(tangent_space_normal.xy, tangent_space_normal.xy)));
		final_normal = apply_normal_map(h, tangent_space_normal, mat.normal_map_depth);
	}

	// Texture sampling.
	vec4 albedo_tex = material_uv_sample(mat.albedo_texture, muv, mat.flags);
	vec3 albedo = albedo_tex.rgb * mat.albedo_color.rgb;
	vec2 roughness_metallic = material_roughness_metallic(mat, muv);
	float roughness = roughness_metallic.x;
	float metalness = roughness_metallic.y;

	vec3 emissive = material_emission(mat, muv, h.uv2, h.hit_pos, h.geometry_normal) * scene_data_block.data.emissive_exposure_normalization;

	// Build MaterialResult.
	MaterialResult m;
	m.albedo = albedo;
	m.alpha = albedo_tex.a * mat.albedo_color.a;
	m.roughness = roughness;
	m.metalness = metalness;
	m.specular = rt_material_surface_params(mat).z;
	m.emissive = emissive;
	m.emission_indirect = mat.emission_indirect;
	m.normal = final_normal;
	m.backlight = vec3(0.0); // TODO: wire up BaseMaterial3D's "Back Lighting" for RT (raster-only today).

	// Proximity/distance fade (BaseMaterial3D feature, mirrors raster).
	if ((mat.flags & (RT_MAT_FLAG_PROXIMITY_FADE | RT_MAT_FLAG_DISTANCE_FADE)) != 0u) {
		mat4 fade_view_mat = transpose(mat4(scene_data_block.data.view_matrix[0],
				scene_data_block.data.view_matrix[1],
				scene_data_block.data.view_matrix[2],
				vec4(0.0, 0.0, 0.0, 1.0)));
		vec3 fade_view_pos = (fade_view_mat * vec4(h.hit_pos, 1.0)).xyz;
		if ((mat.flags & RT_MAT_FLAG_DISTANCE_FADE) != 0u) {
			vec2 distance_fade = unpackHalf2x16(mat.distance_fade);
			m.alpha *= clamp(smoothstep(distance_fade.x, distance_fade.y, length(fade_view_pos)), 0.0, 1.0);
		}
		if ((mat.flags & RT_MAT_FLAG_PROXIMITY_FADE) != 0u && (payload.packed_bounces_flags & PEEL_RAY_FLAG) != 0u) {
			// Peel rays carry the segment's opaque NDC depth; 0.0 = far (no fade).
			float fade_scene_z = -1e19;
			float scene_depth = payload_peel_scene_depth(payload);
			if (scene_depth > 0.0) {
				vec4 fade_scene_pos = scene_data_block.data.inv_projection_matrix * vec4(0.0, 0.0, scene_depth, 1.0);
				fade_scene_z = fade_scene_pos.z / fade_scene_pos.w;
			}
			m.alpha *= clamp(1.0 - smoothstep(fade_scene_z + mat.proximity_fade_distance, fade_scene_z, fade_view_pos.z), 0.0, 1.0);
		}
	}

#ifdef RT_DECALS_ENABLED
	if (rt_decals_process(h, m)) {
		return;
	}
#endif

#ifdef RT_DEBUG_ENABLED
	{
		int VIS_MODE = int(get_rt_param(RT_PARAM_VIS_MODE));
		// VIS 23 (transparency heatmap) shades normally; raygen overrides the image.
		if (VIS_MODE != 0 && VIS_MODE != 23) {
			vec2 debug_uv = muv.triplanar ? muv.triplanar_pos.xy : muv.uv;
			debug_visualize(VIS_MODE, debug_material_inputs(h, m, tangent_space_normal, h.tangent, h.bitangent, debug_uv, material_ao(mat, muv)), m.alpha);
			return;
		}
	}
#endif // RT_DEBUG_ENABLED
	shade_and_bounce(h, m);
#endif
}
