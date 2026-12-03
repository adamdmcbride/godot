// Body of the closest-hit stage of scene_raytracing_raygen.glsl, as a function. The ray-tracing pipeline
// calls it from that stage's main(); scene_raytracing_compute.glsl calls it from rt_cs_trace() (ray queries).
// The material comes from raytracing_closest_hit_material_inc.glsl.

#ifndef RT_CLOSEST_HIT_MATERIAL
#define RT_CLOSEST_HIT_MATERIAL rt_closest_hit_material
#ifdef RT_CUSTOM_HIT_GROUP
#define RT_CLOSEST_HIT_FETCH_ALL true
#else
#define RT_CLOSEST_HIT_FETCH_ALL false
#endif
#endif

void rt_closest_hit_main() {
	// Custom materials may read vertex color in their fragment code, so they pull all attributes.
	HitData h = compute_hit_data(RT_CLOSEST_HIT_FETCH_ALL);
	write_primary_hit_depth(h.hit_pos);
	write_primary_hit_velocity(h.hit_pos);

	MaterialResult m;
	RTMaterialExtras extras;
	RT_CLOSEST_HIT_MATERIAL(h, m, extras);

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
			debug_visualize(VIS_MODE, debug_material_inputs(h, m, extras.tangent_space_normal, extras.tangent, extras.bitangent, extras.uv, extras.ao), m.alpha);
			return;
		}
	}
#endif // RT_DEBUG_ENABLED
	shade_and_bounce(h, m);
}
