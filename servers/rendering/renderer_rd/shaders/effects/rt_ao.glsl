#[compute]

#version 460

#VERSION_DEFINES

// Ray-traced ambient occlusion for Forward+, in place of SSAO, against the sun shadow's TLAS.
// MODE_TRACE: at half resolution, four cosine-weighted rays per pixel no longer than the AO radius;
// writes the occlusion and the linear depth. MODE_FILTER: a depth-aware blur that upsamples it into
// the full-resolution AO texture the scene shader reads (SSAO's).

#ifdef MODE_TRACE
#extension GL_EXT_ray_query : require
#endif

layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

#ifdef MODE_TRACE
layout(set = 0, binding = 0) uniform accelerationStructureEXT tlas;
layout(set = 0, binding = 1) uniform sampler2D depth_buffer;
layout(rg16f, set = 0, binding = 2) uniform restrict writeonly image2D traced; // Occlusion, linear depth.
#else
layout(set = 0, binding = 0) uniform sampler2D traced;
layout(set = 0, binding = 1) uniform sampler2D depth_buffer;
layout(r8, set = 0, binding = 2) uniform restrict writeonly image2D output_ao;
#endif

layout(push_constant, std430) uniform Params {
	vec4 proj; // 1/P00, 1/P11, P20, P21 (corrected projection).
	vec4 depth_ab; // z_lin = x / (depth + y); z = radius; w = frame index.
	vec4 cam_row0; // Camera to world, rows; origin in w.
	vec4 cam_row1;
	vec4 cam_row2;
	vec4 shape; // x = intensity, y = power, zw = full-resolution size.
}
params;

float linear_depth(ivec2 p_pixel) {
	return params.depth_ab.x / (texelFetch(depth_buffer, p_pixel, 0).r + params.depth_ab.y);
}

#ifdef MODE_TRACE

vec3 view_position(ivec2 p_pixel, vec2 p_size) {
	vec2 ndc = (vec2(p_pixel) + 0.5) / p_size * 2.0 - 1.0;
	float z_lin = linear_depth(p_pixel);
	return vec3((ndc + params.proj.zw) * params.proj.xy * z_lin, -z_lin);
}

vec3 to_world(vec3 p_view, float p_w) {
	vec4 v = vec4(p_view, p_w);
	return vec3(dot(params.cam_row0, v), dot(params.cam_row1, v), dot(params.cam_row2, v));
}

void main() {
	ivec2 half_pixel = ivec2(gl_GlobalInvocationID.xy);
	ivec2 half_size = imageSize(traced);
	if (any(greaterThanEqual(half_pixel, half_size))) {
		return;
	}
	ivec2 size = ivec2(params.shape.zw);
	ivec2 pixel = min(half_pixel * 2, size - 1);
	float depth = texelFetch(depth_buffer, pixel, 0).r;
	if (depth <= 0.0) {
		imageStore(traced, half_pixel, vec4(0.0, 1e6, 0.0, 0.0));
		return;
	}
	vec2 fsize = vec2(size);
	vec3 vp = view_position(pixel, fsize);
	ivec2 hi = size - 1;
	vec3 vx0 = view_position(min(pixel + ivec2(1, 0), hi), fsize) - vp;
	vec3 vx1 = vp - view_position(max(pixel - ivec2(1, 0), ivec2(0)), fsize);
	vec3 vy0 = view_position(min(pixel + ivec2(0, 1), hi), fsize) - vp;
	vec3 vy1 = vp - view_position(max(pixel - ivec2(0, 1), ivec2(0)), fsize);
	vec3 dx = abs(vx0.z) < abs(vx1.z) ? vx0 : vx1;
	vec3 dy = abs(vy0.z) < abs(vy1.z) ? vy0 : vy1;
	vec3 n_view = normalize(cross(dy, dx));
	if (dot(n_view, vp) > 0.0) {
		n_view = -n_view;
	}
	vec3 wp = to_world(vp, 1.0);
	vec3 wn = normalize(to_world(n_view, 0.0));

	float radius = params.depth_ab.z;
	// The position comes from the depth buffer: start a few of its footprints off the surface.
	float footprint = length(vp) * abs(params.proj.y) * 2.0 / fsize.y;
	vec3 origin = wp + wn * (footprint * 3.0 + radius * 0.01);
	vec3 bx = normalize(abs(wn.y) < 0.99 ? cross(wn, vec3(0.0, 1.0, 0.0)) : cross(wn, vec3(1.0, 0.0, 0.0)));
	vec3 by = cross(wn, bx);

	float frame = params.depth_ab.w;
	float n0 = fract(52.9829189 * fract(dot(vec2(half_pixel) + frame * 5.588238, vec2(0.06711056, 0.00583715))));
	float occlusion = 0.0;
	for (int i = 0; i < 4; i++) {
		// Four strata of the hemisphere, turned per pixel and per frame.
		float u0 = fract(n0 + float(i) * 0.25);
		float u1 = fract(n0 * 1.61803398875 + float(i) * 0.38196601125 + frame * 0.7548776662);
		float r = sqrt(u0);
		float a = u1 * 6.28318530718;
		vec3 dir = normalize(bx * (r * cos(a)) + by * (r * sin(a)) + wn * sqrt(max(0.0, 1.0 - u0)));
		rayQueryEXT rq;
		rayQueryInitializeEXT(rq, tlas, gl_RayFlagsTerminateOnFirstHitEXT | gl_RayFlagsOpaqueEXT, 0xFF, origin, 0.0, dir, radius);
		while (rayQueryProceedEXT(rq)) {
		}
		if (rayQueryGetIntersectionTypeEXT(rq, true) != gl_RayQueryCommittedIntersectionNoneEXT) {
			float t = rayQueryGetIntersectionTEXT(rq, true) / radius;
			occlusion += 1.0 - t * t;
		}
	}
	imageStore(traced, half_pixel, vec4(occlusion * 0.25, -vp.z, 0.0, 0.0));
}

#else

void main() {
	ivec2 pixel = ivec2(gl_GlobalInvocationID.xy);
	ivec2 size = ivec2(params.shape.zw);
	if (any(greaterThanEqual(pixel, size))) {
		return;
	}
	if (texelFetch(depth_buffer, pixel, 0).r <= 0.0) {
		imageStore(output_ao, pixel, vec4(1.0));
		return;
	}
	float zc = linear_depth(pixel);
	ivec2 half_size = textureSize(traced, 0);
	ivec2 center = pixel / 2;
	float sum = 0.0;
	float weight = 0.0;
	for (int y = -2; y <= 2; y++) {
		for (int x = -2; x <= 2; x++) {
			ivec2 q = center + ivec2(x, y);
			if (any(lessThan(q, ivec2(0))) || any(greaterThanEqual(q, half_size))) {
				continue;
			}
			vec2 t = texelFetch(traced, q, 0).rg;
			float w = exp(-float(x * x + y * y) * 0.18) * max(0.0, 1.0 - abs(t.y - zc) / (zc * 0.03 + 0.05));
			sum += t.x * w;
			weight += w;
		}
	}
	float occlusion = weight > 0.0 ? sum / weight : 0.0;
	float ao = pow(clamp(1.0 - occlusion * params.shape.x * 0.5, 0.0, 1.0), params.shape.y);
	imageStore(output_ao, pixel, vec4(ao));
}

#endif
