// Body of the any-hit stage of scene_raytracing_raygen.glsl, as a function. The ray-tracing pipeline
// calls it from that stage's main(); scene_raytracing_compute.glsl calls it from rt_cs_trace() (ray queries).
// The alpha comes from raytracing_any_hit_material_inc.glsl.

#ifndef RT_ANY_HIT_MATERIAL
#define RT_ANY_HIT_MATERIAL rt_any_hit_material
#endif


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

	RT_ANY_HIT_MATERIAL(geometry_idx, geom, mat, i0, i1, i2, bary, hit_alpha, hit_tint, scissor_threshold);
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
