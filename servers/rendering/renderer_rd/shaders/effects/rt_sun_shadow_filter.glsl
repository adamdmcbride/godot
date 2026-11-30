#[compute]

#version 450

#VERSION_DEFINES

// Ray-traced sun shadow, second pass: a penumbra-sized, depth-aware blur of the one-ray-per-pixel
// visibility. The penumbra's width comes from the blockers' hit distances and the sun's angle
// (as in percentage-closer soft shadows), so contact shadows stay sharp and far ones soften.

layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

layout(set = 0, binding = 0) uniform sampler2D traced; // Visibility, hit distance.
layout(set = 0, binding = 1) uniform sampler2D depth_buffer;
layout(r8, set = 0, binding = 2) uniform restrict writeonly image2D output_shadow;

layout(push_constant, std430) uniform Params {
	vec4 projection_info; // Linear depth from reverse-Z: z_view = projection_info.x / (depth + projection_info.y); .z = tan(half fov y), .w = tan(sun half angle).
	vec2 screen_size;
	float frame;
	float max_radius_px;
}
params;

float linear_depth(ivec2 p) {
	float d = texelFetch(depth_buffer, p, 0).r;
	return params.projection_info.x / (d + params.projection_info.y);
}

void main() {
	ivec2 pixel = ivec2(gl_GlobalInvocationID.xy);
	ivec2 size = ivec2(params.screen_size);
	if (any(greaterThanEqual(pixel, size))) {
		return;
	}
	float zc = linear_depth(pixel);
	vec2 center = texelFetch(traced, pixel, 0).rg;
	if (texelFetch(depth_buffer, pixel, 0).r <= 0.0) {
		imageStore(output_shadow, pixel, vec4(1.0));
		return;
	}

	// Size of one pixel at this depth, in world units.
	float footprint = zc * params.projection_info.z * 2.0 / params.screen_size.y;

	// Blocker search: average hit distance of shadowed neighbours.
	float hit_sum = 0.0;
	float hit_count = 0.0;
	for (int y = -3; y <= 3; y += 2) {
		for (int x = -3; x <= 3; x += 2) {
			ivec2 q = clamp(pixel + ivec2(x, y) * 2, ivec2(0), size - 1);
			vec2 t = texelFetch(traced, q, 0).rg;
			if (t.x < 0.5) {
				hit_sum += t.y;
				hit_count += 1.0;
			}
		}
	}
	if (hit_count == 0.0) {
		imageStore(output_shadow, pixel, vec4(center.x)); // Nothing near casts: lit (or self-shadowed).
		return;
	}
	float penumbra = (hit_sum / hit_count) * params.projection_info.w * 2.0; // World width of the penumbra.
	float radius = clamp(penumbra / max(footprint, 1e-6), 1.0, params.max_radius_px);

	// Depth-aware disc blur, 16 taps on a golden-angle spiral, turned per pixel and frame.
	float noise = fract(52.9829189 * fract(dot(vec2(pixel) + params.frame * 5.588238, vec2(0.06711056, 0.00583715))));
	float sum = center.x;
	float weight = 1.0;
	for (int i = 0; i < 16; i++) {
		float r = sqrt((float(i) + 0.5) / 16.0) * radius;
		float a = float(i) * 2.39996323 + noise * 6.28318530718;
		ivec2 q = pixel + ivec2(round(vec2(cos(a), sin(a)) * r));
		if (any(lessThan(q, ivec2(0))) || any(greaterThanEqual(q, size))) {
			continue;
		}
		float zq = linear_depth(q);
		float w = max(0.0, 1.0 - abs(zq - zc) / (zc * 0.02 + footprint * 2.0));
		sum += texelFetch(traced, q, 0).r * w;
		weight += w;
	}
	imageStore(output_shadow, pixel, vec4(sum / weight));
}
