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
layout(r8, set = 0, binding = 2) uniform restrict writeonly image2D output_shadow;

layout(push_constant, std430) uniform Params {
	mat4 inv_projection; // Clip (with depth correction) to view space.
	vec4 cam_row0; // Camera to world, rows; origin in w.
	vec4 cam_row1;
	vec4 cam_row2;
	vec4 light_dir_bias; // World direction toward the light in xyz, normal offset scale in w.
}
params;

vec3 view_position(ivec2 p_pixel, vec2 p_size) {
	float depth = texelFetch(depth_buffer, p_pixel, 0).r;
	vec2 uv = (vec2(p_pixel) + 0.5) / p_size;
	vec4 clip = vec4(uv * 2.0 - 1.0, depth, 1.0);
	vec4 v = params.inv_projection * clip;
	return v.xyz / v.w;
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
		imageStore(output_shadow, pixel, vec4(1.0));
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
	if (dot(wn, l) <= 0.0) {
		visibility = 0.0; // Facing away from the sun: self-shadowed, no ray needed.
	} else {
		// The position comes from the depth buffer, so its error grows with distance (about a
		// pixel's footprint): the offset does too, or far surfaces shadow themselves.
		float footprint = length(vp) * abs(params.inv_projection[1][1]) * 2.0 / fsize.y;
		float offset = params.light_dir_bias.w + footprint * 4.0;
		vec3 origin = wp + wn * offset + l * offset;
		rayQueryEXT rq;
		rayQueryInitializeEXT(rq, tlas, gl_RayFlagsTerminateOnFirstHitEXT | gl_RayFlagsOpaqueEXT, 0xFF, origin, 0.0, l, 100000.0);
		while (rayQueryProceedEXT(rq)) {
		}
		if (rayQueryGetIntersectionTypeEXT(rq, true) != gl_RayQueryCommittedIntersectionNoneEXT) {
			visibility = 0.0;
		}
	}
	imageStore(output_shadow, pixel, vec4(visibility));
}
