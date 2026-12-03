// Body of the miss stage of scene_raytracing_raygen.glsl, as a function. The ray-tracing pipeline
// calls it from that stage's main(); scene_raytracing_compute.glsl calls it from rt_cs_trace() (ray queries).


void rt_miss_main() {
	// Transparency peel traces own their payload; the scene miss must not touch it.
	if ((payload.packed_bounces_flags & PEEL_RAY_FLAG) != 0u) {
		return;
	}

	PathState ps = path_unpack(payload);

#if !defined(USE_SER)
	// A shadow-ray miss returns its accumulated colored transmittance.
	if (is_shadow_ray(ps.packed_bounces_flags)) {
		ps.radiance = ps.throughput;
		path_pack(payload, ps);
		return;
	}
#endif

	// Miss always ends the path.
	ps.packed_bounces_flags = set_path_terminated(ps.packed_bounces_flags);

	bool composite_passthrough = false;
	if (get_total_bounces(ps.packed_bounces_flags) == 0u) {
		ps.packed_bounces_flags = set_primary_miss(ps.packed_bounces_flags);
		// Matches raygen: a primary miss always yields the pixel to the co-tenant,
		// including where the co-tenant left far depth (its own sky).
		composite_passthrough = (RT_FLAGS & RT_FLAG_DEPTH_COMPOSITE_ENABLED) != 0u;
	}

#ifdef RT_DEBUG_ENABLED
	{
		int VIS_MODE = int(get_rt_param(RT_PARAM_VIS_MODE));
		// Specular hit distance: the first-bounce closest_hit pre-seeds the
		// "no hit" color into radiance, so a missed reflection just keeps it.
		if (VIS_MODE == 13 && get_total_bounces(ps.packed_bounces_flags) > 0u) {
			path_pack(payload, ps);
			return;
		}
	}
#endif // RT_DEBUG_ENABLED

	// Primary ray miss: write depth, velocity, and DLSS RR defaults (sample 0 only).
	{
		uint total_bounces = get_total_bounces(ps.packed_bounces_flags);
		if (total_bounces == 0u && is_sample_zero(ps.packed_bounces_flags) && !composite_passthrough) {
			ivec2 pixel = ivec2(RT_LAUNCH_ID.xy);

			imageStore(rt_depth_image, pixel, vec4(0.0));

			// Sky velocity: reproject a far-plane point using unjittered VPs.
			{
				vec3 far_world = RT_WORLD_RAY_ORIGIN + RT_WORLD_RAY_DIRECTION * 10000.0;
				vec2 curr_uv = project_uv(far_world, curr_vp_unjittered);
				vec2 prev_uv = project_uv(far_world, prev_vp_unjittered);
				imageStore(rt_velocity_image, pixel, vec4(prev_uv - curr_uv, 0.0, 0.0));
#ifdef DLSS_RR_ENABLED
				dlss_rr_write_specular_motion_vector(prev_uv - curr_uv);
#endif
			}
		}
	}

	// A camera ray leaves along the pixel it was launched from, and blend-alpha
	// peels do not refract, so the launch ID still indexes the right texel even
	// behind transparency. The screen-space sky is the same shader the rasterizer
	// runs and comes out of sky.glsl already fogged and in render-buffer
	// luminance, so it takes neither the IBL normalization nor the fog mix below.
	vec3 sky_color;
	if (get_rt_param(RT_PARAM_SKY_SCREEN_ENABLED) > 0.5 && get_total_bounces(ps.packed_bounces_flags) == 0u) {
		sky_color = texelFetch(sampler2D(sky_screen_texture, radiance_sampler), ivec2(RT_LAUNCH_ID.xy), 0).rgb;
	} else {
		vec2 sky_uv = rt_sky_oct_uv(RT_WORLD_RAY_DIRECTION);

		sky_color = radiance_octmap_sample(sky_uv, 0.0);
		sky_color *= scene_data_block.data.IBL_exposure_normalization;

		if ((RT_FLAGS & RT_FLAG_FOG_ENABLED) != 0u) {
			vec3 fog_color = scene_data_block.data.fog_light_color;

			if (scene_data_block.data.fog_aerial_perspective > 0.0) {
				vec3 sky_fog = radiance_octmap_sample(sky_uv, 1.0 / MAX_ROUGHNESS_LOD);
				sky_fog *= scene_data_block.data.IBL_exposure_normalization;
				fog_color = mix(fog_color, sky_fog, scene_data_block.data.fog_aerial_perspective);
			}

			sky_color = mix(sky_color, fog_color, scene_data_block.data.fog_sky_affect);
		}

		if (get_total_bounces(ps.packed_bounces_flags) == 0u && rt_volumetric_fog_enabled()) {
			vec3 far_world = RT_WORLD_RAY_ORIGIN + RT_WORLD_RAY_DIRECTION * 10000.0;
			sky_color = rt_volumetric_fog_apply_sky(sky_color, project_uv(far_world, curr_vp_unjittered));
		}
	}

#ifdef DLSS_RR_ENABLED
	{
		uint total_bounces = get_total_bounces(ps.packed_bounces_flags);
		if (total_bounces == 0u && is_sample_zero(ps.packed_bounces_flags) && !composite_passthrough) {
			ivec2 pixel = ivec2(RT_LAUNCH_ID.xy);
			imageStore(dlss_rr_diffuse_albedo, pixel, vec4(vec3(DLSSRR_SKY_DIFFUSE_ALBEDO), 1.0));
			imageStore(dlss_rr_specular_albedo, pixel, vec4(0.0));
			imageStore(dlss_rr_normal_roughness, pixel, vec4(0.0));
		}
	}
#endif

#ifdef RT_DEBUG_ENABLED
	{
		int VIS_MODE = int(get_rt_param(RT_PARAM_VIS_MODE));
		if (VIS_MODE == 20) {
			ps.radiance = vec3(1.0);
		} else if (VIS_MODE == RT_VIS_VOLUMETRIC_FOG || VIS_MODE == RT_VIS_VOLUMETRIC_FOG_TRANSMITTANCE) {
			vec3 far_world = RT_WORLD_RAY_ORIGIN + RT_WORLD_RAY_DIRECTION * 10000.0;
			ps.radiance = rt_volumetric_fog_debug(VIS_MODE, rt_volumetric_fog_sky_sample(project_uv(far_world, curr_vp_unjittered)));
		} else if (VIS_MODE == 0) {
			ps.radiance += ps.throughput * sky_color;
		} else {
			ps.radiance = sky_color;
		}
	}
#else
	ps.radiance += ps.throughput * sky_color;
#endif // RT_DEBUG_ENABLED

	path_pack(payload, ps);
}
