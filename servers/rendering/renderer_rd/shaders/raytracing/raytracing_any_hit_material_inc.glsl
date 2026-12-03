// The alpha and tint of an any-hit candidate: a custom material's fragment() code (RT_CUSTOM_HIT_GROUP), or
// StandardMaterial3D. The compute form holds one per custom material with its own any-hit and picks with
// rt_cs_any_hit_material().

void rt_any_hit_material(uint geometry_idx, GeometryData geom, MaterialData mat, uint i0, uint i1, uint i2, vec3 bary,
		inout float hit_alpha, inout vec3 hit_tint, inout float scissor_threshold) {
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

	rt_custom_fragment_setup(rt_geometry_idx, rt_hit_pos, rt_uv, rt_uv2, rt_color, rt_normal, rt_tangent, rt_bitangent, rt_front_face);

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
}
