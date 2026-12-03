// Body of the raygen stage of scene_raytracing_raygen.glsl, as a function. The ray-tracing pipeline
// calls it from that stage's main(); scene_raytracing_compute.glsl calls it from rt_cs_trace() (ray queries).


struct ContinuationReservoir {
	PathState selected;
	float selected_weight;
	float total_weight;
	bool has_selection;
};

ContinuationReservoir continuation_reservoir_initial() {
	ContinuationReservoir r;
	r.selected_weight = 0.0;
	r.total_weight = 0.0;
	r.has_selection = false;
	return r;
}

void continuation_reservoir_add(inout ContinuationReservoir r, PathState candidate, inout uint rng_state) {
	if (is_path_terminated(candidate.packed_bounces_flags)) {
		return;
	}
	float weight = max(candidate.throughput.x, max(candidate.throughput.y, candidate.throughput.z));
	if (weight <= 1e-6) {
		return;
	}
	r.total_weight += weight;
	if (!r.has_selection || rand(rng_state) < weight / r.total_weight) {
		r.selected = candidate;
		r.selected_weight = weight;
		r.has_selection = true;
	}
}

// Russian roulette thresholds on the strongest throughput channel, per bounce; the last entry covers
// deeper bounces. The first bounce carries most of the visible indirect light, so it is cut least.
const float RT_RUSSIAN_ROULETTE_THRESHOLDS[2] = float[](0.1, 0.25);

// p_next_bounce is the segment about to be traced, 1 for the first bounce. Survivors are scaled back
// up to the threshold, never above it, so they cannot become fireflies.
bool russian_roulette_survives(uint p_next_bounce, inout PathState ps) {
	uint threshold_idx = min(p_next_bounce, uint(RT_RUSSIAN_ROULETTE_THRESHOLDS.length())) - 1u;
	float survival = max(ps.throughput.x, max(ps.throughput.y, ps.throughput.z)) / RT_RUSSIAN_ROULETTE_THRESHOLDS[threshold_idx];
	if (survival >= 1.0) {
		return true;
	}
	if (rand(ps.rng_state) >= survival) {
		return false;
	}
	ps.throughput /= survival;
	return true;
}

#ifdef DLSS_RR_ENABLED
// Maximum number of mirrors followed, including the primary one.
#define DLSS_RR_REPLACEMENT_MAX_MIRRORS 2u

// Fallback primary surface replacement, used when the path's own next hit couldn't provide it.
// Follows the mirror chain and writes the motion and albedo guides of the surface seen through it.
// The primary mirror isn't retraced; its normal is read back from the guides.
void dlss_rr_replace_primary_surface(vec3 p_origin, vec3 p_dir, float p_hit_t) {
	vec3 own_normal = imageLoad(dlss_rr_normal_roughness, ivec2(RT_LAUNCH_ID.xy)).xyz;
	mat3 image_xform = dlss_rr_householder(own_normal); // World to mirror-image space, linear part.
	float scene_length = p_hit_t;
	vec3 mirror_throughput = vec3(1.0); // Specular albedos of the mirrors after the primary one.
	vec3 ray_dir = reflect(p_dir, own_normal);
	vec3 ray_origin = offset_ray_origin(p_origin + p_dir * p_hit_t, ray_dir);

	PathState gs;
	gs.radiance = vec3(0.0);
	gs.throughput = vec3(0.0);
	gs.rng_state = 0u;
	gs.offset_normal = vec3(0.0, 0.0, 1.0);
	gs.next_ray_dir = vec3(0.0, 0.0, 1.0);
	for (uint mirrors = 1u; mirrors <= DLSS_RR_REPLACEMENT_MAX_MIRRORS; mirrors++) {
		// One bounce and no SAMPLE_ZERO keep the primary depth/velocity/guide writes away.
		gs.packed_bounces_flags = inc_total_bounce(0u) | GUIDE_RAY_FLAG |
				(mirrors == DLSS_RR_REPLACEMENT_MAX_MIRRORS ? GUIDE_LAST_FLAG : 0u);
		gs.hit_t = -1.0;
		path_pack(payload, gs);
		RT_TRACE_RAY(RT_TLAS_OPAQUE, RT_RAY_FLAGS, RT_VIS_MASK, ray_origin, 0.001, ray_dir, 10000.0);
		if (payload.hit_t < 0.0 || (payload.packed_bounces_flags & GUIDE_RESULT_FLAG) == 0u) {
			return;
		}
		PathState result = path_unpack(payload);
		scene_length += result.hit_t;
		vec3 hit_diffuse = unpackUnorm4x8(payload.packed_rt[2]).rgb;
		vec3 hit_specular = unpackUnorm4x8(payload.rng_state).rgb;
		if ((result.packed_bounces_flags & GUIDE_MIRROR_FLAG) != 0u) {
			vec3 mirror_axis = ray_dir - result.next_ray_dir;
			if (dot(mirror_axis, mirror_axis) < 1e-10) {
				return;
			}
			mirror_throughput *= hit_specular;
			image_xform = image_xform * dlss_rr_householder(normalize(mirror_axis));
			ray_origin = offset_ray_origin(ray_origin + ray_dir * result.hit_t, result.offset_normal);
			ray_dir = result.next_ray_dir;
			continue;
		}

		vec3 motion = vec3(unpackHalf2x16(payload.packed_rt[0]), unpackHalf2x16(payload.packed_rt[1]).x);
		dlss_rr_write_replaced_guides(p_origin + p_dir * scene_length, image_xform * motion, mirror_throughput, hit_diffuse, hit_specular);
		return;
	}
}
#endif // DLSS_RR_ENABLED

void rt_raygen_main() {
#ifdef RT_TIMING_ENABLED
	uvec2 start_clock = clockRealtime2x32EXT();
#endif
	uvec2 pixel = RT_LAUNCH_ID.xy;
	const vec2 pixel_center = vec2(pixel) + vec2(0.5);
	const vec2 in_uv = pixel_center / vec2(RT_LAUNCH_SIZE.xy);
	vec2 d = in_uv * 2.0 - 1.0;

	mat4 inv_view = transpose(mat4(scene_data_block.data.inv_view_matrix[0],
			scene_data_block.data.inv_view_matrix[1],
			scene_data_block.data.inv_view_matrix[2],
			vec4(0.0, 0.0, 0.0, 1.0)));

	// Orthogonal cameras shoot parallel rays from the near plane; perspective ones fan out from the eye.
	const bool orthogonal = scene_data_block.data.projection_matrix[3][3] != 0.0;
	vec4 target = scene_data_block.data.inv_projection_matrix * vec4(d.x, d.y, 1.0, 1.0);
	vec3 view_origin = orthogonal ? vec3(target.xy / target.w, 0.0) : vec3(0.0);
	vec3 view_direction = orthogonal ? vec3(0.0, 0.0, -1.0) : normalize(target.xyz);
	vec4 origin = inv_view * vec4(view_origin, 1.0);
	vec4 direction = inv_view * vec4(view_direction, 0.0);

	// Depth composite against a co-tenant viewport (reverse-Z clear is 0.0): primary rays
	// stop at its depth, and on a primary miss its color/velocity/guides win the pixel.
	float composite_t_max = 10000.0;
	float composite_prepass_depth = 0.0;
	// The co-tenant renders the whole shared target before us, so on a primary miss
	// its color is the correct background whatever its depth. Testing the depth here
	// would exclude its sky, which sits at the reverse-Z far value of 0.0.
	bool composite_enabled = (RT_FLAGS & RT_FLAG_DEPTH_COMPOSITE_ENABLED) != 0u;
	if (composite_enabled) {
		composite_prepass_depth = texelFetch(sampler2D(prepass_depth_texture, SAMPLER_NEAREST_CLAMP), ivec2(pixel), 0).r;
		if (composite_prepass_depth > 0.0) {
			vec4 prepass_pos = scene_data_block.data.inv_projection_matrix * vec4(d.x, d.y, composite_prepass_depth, 1.0);
			composite_t_max = length(prepass_pos.xyz / prepass_pos.w - view_origin);
		}
	}

	// Sample count from specialization constant (or uniform in dynamic mode), frame index from uniform
	const uint samples_per_pixel = RT_GET_SAMPLE_COUNT();
	uint frame_index = uint(get_rt_param(RT_PARAM_FRAME_INDEX));

	// Accumulate multiple samples per pixel
	vec3 total_radiance = vec3(0.0);
	bool composite_passthrough = false;

#ifdef RT_DEBUG_ENABLED
	uint debug_tlayers = 0u; // VIS 23: primary-segment transparency hits
#endif

	const uint max_bounces = RT_GET_MAX_BOUNCES();

	// TODO: when we have a spp > 0 the first raycast is always identical,
	// we should move it out of the loop

	[[dont_unroll]] for (uint sample_idx = 0u; sample_idx < samples_per_pixel; sample_idx++) {
		// Every field must be defined: path_pack branches on the octahedral encodes,
		// and branching on an undefined value lets the driver drop the whole path.
		PathState ps;
		ps.radiance = vec3(0.0);
		ps.throughput = vec3(1.0);
		ps.packed_bounces_flags = (sample_idx == 0u) ? set_sample_zero(0u) : 0u;
		ps.rng_state = init_rng(pixel, frame_index, sample_idx);
		ps.hit_t = -1.0;
		ps.offset_normal = vec3(0.0, 0.0, 1.0);
		ps.next_ray_dir = vec3(0.0, 0.0, 1.0);

		vec3 ray_origin = origin.xyz;
		vec3 ray_dir = direction.xyz;
#ifdef DLSS_RR_ENABLED
		// Primary surface replacement this sample still owes (only sample 0 starts one).
		bool replace_pending = false;
		float replace_hit_t = 0.0;
#endif

		[[dont_unroll]] for (uint bounce = 0u; bounce <= max_bounces; bounce++) {
			vec3 throughput_entry = ps.throughput;
			vec3 radiance_pre = ps.radiance;
			uint flags_entry = ps.packed_bounces_flags;
			ps.hit_t = -1.0; // A miss must not retain the previous segment's hit distance.
			path_pack(payload, ps);
			float t_far = (bounce == 0u) ? composite_t_max : 10000.0;

#ifdef USE_SER
			hitObjectEXT hitObject;
			hitObjectTraceRayEXT(hitObject, tlas, RT_RAY_FLAGS, RT_VIS_MASK, 0, 0, 0, ray_origin, 0.001, ray_dir, t_far, 0);
			reorderThreadEXT(hitObject);
			hitObjectExecuteShaderEXT(hitObject, 0);
#else
			RT_TRACE_RAY(RT_TLAS_OPAQUE, RT_RAY_FLAGS, RT_VIS_MASK, ray_origin, 0.001, ray_dir, t_far);
#endif

			ps = path_unpack(payload);
#ifdef DLSS_RR_ENABLED
			if (bounce == 0u && (ps.packed_bounces_flags & DLSS_RR_REPLACE_PENDING_FLAG) != 0u) {
				replace_pending = true;
				replace_hit_t = ps.hit_t;
			} else if (bounce == 1u && replace_pending) {
				// The hit clears the flag once it wrote the replacement; a singular miss reflects the sky.
				replace_pending = (ps.packed_bounces_flags & DLSS_RR_REPLACE_PENDING_FLAG) != 0u &&
						!(is_singular_path(flags_entry) && ps.hit_t < 0.0);
				ps.packed_bounces_flags &= ~DLSS_RR_REPLACE_PENDING_FLAG;
			}
#endif
			bool opaque_terminated = is_path_terminated(ps.packed_bounces_flags);

			// Transparency over this segment is bounded closest-hit peeling.
			// Non-scissored transparent instances are opaque to traversal, so
			// only the closest hit runs a shader on each layer.
			bool transparency_enabled = get_rt_param(RT_PARAM_TRANSPARENT_COUNT) > 0.0 &&
					get_rt_param(RT_PARAM_MAX_TRANSPARENCY_LAYERS) > 0.0 &&
					bounce <= uint(get_rt_param(RT_PARAM_TRANSPARENCY_MAX_BOUNCE));
#ifdef RT_DEBUG_ENABLED
			transparency_enabled = transparency_enabled && rt_debug_keeps_transparency(int(get_rt_param(RT_PARAM_VIS_MODE)));
#endif
			if (transparency_enabled) {
				// SCENE_DEPTH for peel hits: NDC depth of this segment's opaque
				// hit on the primary segment, far (0.0) on bounces.
				float scene_depth = 0.0;
				if (bounce == 0u) {
					if (!is_primary_miss(ps.packed_bounces_flags) && ps.hit_t > 0.0) {
						scene_depth = rt_ndc_depth(ray_origin + ray_dir * ps.hit_t);
					} else if (composite_prepass_depth > 0.0) {
						scene_depth = composite_prepass_depth;
					}
				}
				// Termination only means there is no next bounce. Unshaded surfaces
				// and hits at the bounce limit still occlude transparency behind them.
				float seg_end = ps.hit_t >= 0.0 ? min(ps.hit_t, t_far) : t_far;
				float indirect_range = get_rt_param(RT_PARAM_TRANSPARENCY_INDIRECT_RANGE);
				float indirect_fade = get_rt_param(RT_PARAM_TRANSPARENCY_INDIRECT_FADE);
				bool range_limited = bounce > 0u && !is_singular_path(flags_entry) && indirect_range > 0.0;
				if (range_limited) {
					seg_end = min(seg_end, indirect_range);
				}
				uint peel_hits = 0u;
				vec3 throughput_after_opaque = ps.throughput;
				vec3 radiance_after_opaque = ps.radiance;
				PathState opaque_continuation = ps;
				ContinuationReservoir continuation = continuation_reservoir_initial();
				uint continuation_rng = ps.rng_state;

				float T_total = 1.0;
				uint layer_param = bounce == 0u			? RT_PARAM_MAX_TRANSPARENCY_LAYERS
						: is_singular_path(flags_entry) ? RT_PARAM_MAX_TRANSPARENCY_LAYERS_REFLECTION
														: RT_PARAM_MAX_TRANSPARENCY_LAYERS_INDIRECT;
				uint layer_cap = min(uint(get_rt_param(layer_param)), 64u);
				float peel_tmin = 0.001;
				for (uint l = 0u; l < layer_cap && T_total > (1.0 / 256.0) && peel_tmin < seg_end; l++) {
					ps.hit_t = -1.0;
					ps.packed_bounces_flags = flags_entry | PEEL_RAY_FLAG;
					if (l == 0u) {
						ps.packed_bounces_flags |= PEEL_FIRST_LAYER_FLAG;
					}
					ps.rng_state = continuation_rng;
					ps.throughput = throughput_entry * T_total;
					vec3 radiance_before_layer = ps.radiance;
					path_pack_peel(payload, ps, scene_depth);
					RT_TRACE_RAY(RT_TLAS_TRANSPARENT, RT_RAY_FLAGS, RT_TMASK_TRANSPARENT,
							ray_origin, peel_tmin, ray_dir, seg_end);
					ps = path_unpack(payload);
					if (ps.hit_t < 0.0) {
						break;
					}
					continuation_rng = ps.rng_state;
					float layer_weight = 1.0;
					if (range_limited && indirect_fade > 0.0) {
						layer_weight = 1.0 - smoothstep(indirect_range - indirect_fade, indirect_range, ps.hit_t);
						ps.radiance = radiance_before_layer + (ps.radiance - radiance_before_layer) * layer_weight;
					}
					if ((ps.packed_bounces_flags & PEEL_HAS_CONTINUATION_FLAG) != 0u) {
						PathState layer_continuation = ps;
						layer_continuation.packed_bounces_flags &=
								~(PEEL_RAY_FLAG | PEEL_FIRST_LAYER_FLAG | PEEL_HAS_CONTINUATION_FLAG | PEEL_DEPTH_BARRIER_HIT_FLAG);
						layer_continuation.throughput *= layer_weight;
						continuation_reservoir_add(continuation, layer_continuation, continuation_rng);
					}
					float a = get_peel_alpha(ps.packed_bounces_flags) * layer_weight;
					T_total *= (1.0 - a);
					peel_hits++;
					// Advance by one representable positive float to avoid
					// re-hitting this layer without an identity any-hit shader.
					peel_tmin = uintBitsToFloat(floatBitsToUint(ps.hit_t) + 1u);
					if ((ps.packed_bounces_flags & PEEL_DEPTH_BARRIER_HIT_FLAG) != 0u) {
						break;
					}
				}

				if (peel_hits == 0u) {
					// Preserve primary-miss/composite state when the transparent
					// lane had no geometry. The peel payload starts from flags_entry.
					ps = opaque_continuation;
					opaque_terminated = is_path_terminated(ps.packed_bounces_flags);
				} else {
					vec3 peel_sum = ps.radiance - radiance_after_opaque;
					vec3 segment_radiance = radiance_after_opaque - radiance_pre;
					if (bounce == 0u && composite_enabled &&
							is_primary_miss(opaque_continuation.packed_bounces_flags)) {
						vec3 composite_color = texelFetch(
								sampler2D(prepass_color_texture, SAMPLER_NEAREST_CLAMP), ivec2(pixel), 0)
													   .rgb;
						segment_radiance = throughput_entry * composite_color;
					}
					vec3 resolved_radiance = radiance_pre + segment_radiance * T_total + peel_sum;

					opaque_continuation.throughput = throughput_after_opaque * T_total;
					opaque_continuation.rng_state = continuation_rng;
					continuation_reservoir_add(continuation, opaque_continuation, continuation_rng);
					if (continuation.has_selection) {
						ps = continuation.selected;
						ps.throughput *= continuation.total_weight / continuation.selected_weight;
						ps.radiance = resolved_radiance;
						ps.rng_state = continuation_rng;
						opaque_terminated = false;
					} else {
						ps.radiance = resolved_radiance;
						ps.throughput = vec3(0.0);
						ps.packed_bounces_flags = set_path_terminated(flags_entry);
						ps.rng_state = continuation_rng;
						opaque_terminated = true;
					}
#ifdef DLSS_RR_ENABLED
					// Glass in front already composited onto the mirror's guides; replacing would drop it.
					if (bounce == 0u) {
						replace_pending = false;
						ps.packed_bounces_flags &= ~DLSS_RR_REPLACE_PENDING_FLAG;
					}
#endif
				}
#ifdef RT_DEBUG_ENABLED
				if (bounce == 0u && sample_idx == 0u) {
					debug_tlayers = peel_hits;
				}
#endif
			}

			if (opaque_terminated || !russian_roulette_survives(bounce + 1u, ps)) {
				break;
			}
			// Reconstruct the next ray origin from the current ray + hit distance, apply bias
			vec3 hit_pos = ray_origin + ray_dir * ps.hit_t;
			ray_origin = offset_ray_origin(hit_pos, ps.offset_normal);
			ray_dir = ps.next_ray_dir;
		}
#ifdef DLSS_RR_ENABLED
		if (replace_pending) {
			dlss_rr_replace_primary_surface(origin.xyz, direction.xyz, replace_hit_t);
		}
#endif

		total_radiance += ps.radiance;
		composite_passthrough = composite_passthrough || (composite_enabled && is_primary_miss(ps.packed_bounces_flags));
	}

#ifdef RT_DEBUG_ENABLED
	if (int(get_rt_param(RT_PARAM_VIS_MODE)) == RT_VIS_TRANSPARENCY_LAYERS) {
		// Transparency cost heatmap: green 0 -> yellow 2 -> red 4+.
		float heat_x = clamp(float(debug_tlayers) * 0.25, 0.0, 1.0);
		vec3 heat = (heat_x < 0.5) ? mix(vec3(0.0, 1.0, 0.0), vec3(1.0, 1.0, 0.0), heat_x * 2.0)
								   : mix(vec3(1.0, 1.0, 0.0), vec3(1.0, 0.0, 0.0), heat_x * 2.0 - 1.0);
		imageStore(image, ivec2(pixel), vec4(heat, 1.0));
		return;
	}
#endif

	if (composite_passthrough) {
		// The co-tenant pixel is nearer than anything traced: keep its color and depth,
		// leave its velocity and DLSS-RR guides untouched.
		imageStore(image, ivec2(pixel), texelFetch(sampler2D(prepass_color_texture, SAMPLER_NEAREST_CLAMP), ivec2(pixel), 0));
		imageStore(rt_depth_image, ivec2(pixel), vec4(composite_prepass_depth));
#ifdef RT_TIMING_ENABLED
		store_path_timing(ivec2(pixel), start_clock);
#endif
		return;
	}

	vec3 final_radiance = total_radiance / float(samples_per_pixel);
	imageStore(image, ivec2(pixel), vec4(final_radiance, 1.0));
#ifdef RT_TIMING_ENABLED
	store_path_timing(ivec2(pixel), start_clock);
#endif
}
