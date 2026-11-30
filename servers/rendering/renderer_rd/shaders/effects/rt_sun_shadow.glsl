#[compute]

#version 460

#VERSION_DEFINES

// Ray-traced sun shadow: one shadow ray per pixel from the depth pre-pass toward the
// directional light, against a TLAS of the light's shadow casters. Writes visibility
// (1 lit, 0 shadowed) that the Forward+ scene shader uses instead of the shadow cascades.

#extension GL_EXT_ray_query : require

layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

layout(set = 0, binding = 0) uniform accelerationStructureEXT tlas;
layout(set = 0, binding = 1) uniform sampler2D depth_buffer;
layout(rg16f, set = 0, binding = 2) uniform restrict writeonly image2D output_shadow; // Visibility, hit distance.

layout(push_constant, std430) uniform Params {
	vec4 proj; // Perspective (corrected): 1/P00, 1/P11, P20, P21; view.xy = z_lin * (ndc.xy + proj.zw) * proj.xy.
	vec4 depth_sun; // z_lin = x / (depth + y); z = tan of the sun's half angle; w = frame index.
	vec4 cam_row0; // Camera to world, rows; origin in w.
	vec4 cam_row1;
	vec4 cam_row2;
	vec4 light_dir_bias; // World direction toward the light in xyz, normal offset in w.
}
params;

vec3 view_position(ivec2 p_pixel, vec2 p_size) {
	float depth = texelFetch(depth_buffer, p_pixel, 0).r;
	vec2 ndc = (vec2(p_pixel) + 0.5) / p_size * 2.0 - 1.0;
	float z_lin = params.depth_sun.x / (depth + params.depth_sun.y);
	return vec3((ndc + params.proj.zw) * params.proj.xy * z_lin, -z_lin);
}

vec3 to_world(vec3 p_view, float p_w) {
	vec4 v = vec4(p_view, p_w);
	return vec3(dot(params.cam_row0, v), dot(params.cam_row1, v), dot(params.cam_row2, v));
}

void main() {
	ivec2 pixel = ivec2(gl_GlobalInvocationID.xy);
	ivec2 size = imageSize(output_shadow);
	if (any(greaterThanEqual(pixel, size))) {
		return;
	}

	float depth = texelFetch(depth_buffer, pixel, 0).r;
	if (depth <= 0.0) { // Reverse-Z: nothing drawn here (sky).
		imageStore(output_shadow, pixel, vec4(1.0, 0.0, 0.0, 0.0));
		return;
	}

	vec2 fsize = vec2(size);
	vec3 vp = view_position(pixel, fsize);
	// Geometric normal from the neighbours that differ least in depth.
	vec3 vx0 = view_position(pixel + ivec2(1, 0), fsize) - vp;
	vec3 vx1 = vp - view_position(pixel - ivec2(1, 0), fsize);
	vec3 vy0 = view_position(pixel + ivec2(0, 1), fsize) - vp;
	vec3 vy1 = vp - view_position(pixel - ivec2(0, 1), fsize);
	vec3 dx = abs(vx0.z) < abs(vx1.z) ? vx0 : vx1;
	vec3 dy = abs(vy0.z) < abs(vy1.z) ? vy0 : vy1;
	vec3 n_view = normalize(cross(dy, dx));
	if (dot(n_view, vp) > 0.0) {
		n_view = -n_view;
	}

	vec3 wp = to_world(vp, 1.0);
	vec3 wn = normalize(to_world(n_view, 0.0));
	vec3 l = params.light_dir_bias.xyz;

	float visibility = 1.0;
	float hit_distance = 0.0;
	if (dot(wn, l) <= 0.0) {
		visibility = 0.0; // Facing away from the sun: self-shadowed, no ray needed.
	} else {
		// The position comes from the depth buffer, so its error grows with distance (about a
		// pixel's footprint): the offset does too, or far surfaces shadow themselves.
		float footprint = length(vp) * abs(params.proj.y) * 2.0 / fsize.y;
		float offset = params.light_dir_bias.w + footprint * 4.0;
		vec3 origin = wp + wn * offset + l * offset;

		// One ray toward a point of the sun's disc; the point turns per pixel and per frame
		// (interleaved gradient noise), so the filter pass sees a penumbra, not a hard edge.
		vec3 dir = l;
		float tan_half = params.depth_sun.z;
		if (tan_half > 0.0) {
			float frame = params.depth_sun.w;
			vec3 bx = normalize(abs(l.x) < 0.9 ? cross(l, vec3(1.0, 0.0, 0.0)) : cross(l, vec3(0.0, 1.0, 0.0)));
			vec3 by = cross(l, bx);
			float n0 = fract(52.9829189 * fract(dot(vec2(pixel) + frame * 5.588238, vec2(0.06711056, 0.00583715))));
			float n1 = fract(n0 * 1.61803398875 + 0.5 + frame * 0.7548776662);
			float r = sqrt(n0) * tan_half;
			float a = n1 * 6.28318530718;
			dir = normalize(l + (bx * cos(a) + by * sin(a)) * r);
		}
		rayQueryEXT rq;
		rayQueryInitializeEXT(rq, tlas, gl_RayFlagsTerminateOnFirstHitEXT | gl_RayFlagsOpaqueEXT, 0xFF, origin, 0.0, dir, 100000.0);
		while (rayQueryProceedEXT(rq)) {
		}
		if (rayQueryGetIntersectionTypeEXT(rq, true) != gl_RayQueryCommittedIntersectionNoneEXT) {
			visibility = 0.0;
			hit_distance = rayQueryGetIntersectionTEXT(rq, true);
		}
	}
	imageStore(output_shadow, pixel, vec4(visibility, hit_distance, 0.0, 0.0));
}
