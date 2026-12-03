#[compute]

#version 460

#VERSION_DEFINES

// Ray-traced reflections for Forward+, in place of SSR, against the sun shadow's TLAS. One mirror ray
// per pixel finds what is reflected; its colour comes from the last frame where that point was on
// screen (as SSR's does), blurred by the roughness. Elsewhere the reflection is left to the sky and
// probes, as with SSR. Writes SSR's output (premultiplied colour, alpha the weight).

#extension GL_EXT_ray_query : require

layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

layout(set = 0, binding = 0) uniform accelerationStructureEXT tlas;
layout(set = 0, binding = 1) uniform sampler2D depth_buffer;
layout(set = 0, binding = 2) uniform sampler2D normal_roughness_buffer;
layout(set = 0, binding = 3) uniform sampler2D last_frame;
layout(rgba16f, set = 0, binding = 4) uniform restrict writeonly image2D output_color;

layout(set = 0, binding = 5, std140) uniform Data {
	mat4 view_to_world;
	mat4 world_to_view;
	mat4 world_to_last_clip; // The last frame's corrected projection and view.
	vec4 proj; // 1/P00, 1/P11, P20, P21 (corrected projection).
	vec4 depth_ab; // z_lin = x / (depth + y); z = longest ray; w = last frame's mip count.
	vec4 size; // Output size in xy.
}
data;

float linear_depth(ivec2 p_pixel) {
	return data.depth_ab.x / (texelFetch(depth_buffer, p_pixel, 0).r + data.depth_ab.y);
}

vec3 view_position(ivec2 p_pixel, vec2 p_size) {
	vec2 ndc = (vec2(p_pixel) + 0.5) / p_size * 2.0 - 1.0;
	float z_lin = linear_depth(p_pixel);
	return vec3((ndc + data.proj.zw) * data.proj.xy * z_lin, -z_lin);
}

void main() {
	ivec2 pixel = ivec2(gl_GlobalInvocationID.xy);
	ivec2 size = ivec2(data.size.xy);
	if (any(greaterThanEqual(pixel, size))) {
		return;
	}
	if (texelFetch(depth_buffer, pixel, 0).r <= 0.0) {
		imageStore(output_color, pixel, vec4(0.0));
		return;
	}
	vec4 nr = texelFetch(normal_roughness_buffer, pixel, 0);
	float roughness = nr.w;
	if (roughness > 0.5) {
		roughness = 1.0 - roughness;
	}
	roughness /= (127.0 / 255.0);
	if (roughness >= 0.7) {
		imageStore(output_color, pixel, vec4(0.0));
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
	vec3 geom_view = normalize(cross(dy, dx));
	if (dot(geom_view, vp) > 0.0) {
		geom_view = -geom_view;
	}
	vec3 n_view = normalize(nr.xyz * 2.0 - 1.0);
	vec3 r_view = reflect(normalize(vp), n_view);
	if (dot(r_view, geom_view) <= 0.0) {
		imageStore(output_color, pixel, vec4(0.0)); // Into the surface itself.
		return;
	}
	vec3 wp = (data.view_to_world * vec4(vp, 1.0)).xyz;
	vec3 wn = normalize((data.view_to_world * vec4(geom_view, 0.0)).xyz);
	vec3 dir = normalize((data.view_to_world * vec4(r_view, 0.0)).xyz);
	float footprint = length(vp) * abs(data.proj.y) * 2.0 / fsize.y;
	vec3 origin = wp + wn * (footprint * 3.0);

	rayQueryEXT rq;
	rayQueryInitializeEXT(rq, tlas, gl_RayFlagsOpaqueEXT, 0xFF, origin, 0.0, dir, data.depth_ab.z);
	while (rayQueryProceedEXT(rq)) {
	}
	vec4 color = vec4(0.0);
	if (rayQueryGetIntersectionTypeEXT(rq, true) != gl_RayQueryCommittedIntersectionNoneEXT) {
		float t = rayQueryGetIntersectionTEXT(rq, true);
		vec3 hit = origin + dir * t;
		vec4 last = data.world_to_last_clip * vec4(hit, 1.0);
		if (last.w > 0.0) {
			vec2 uv = last.xy / last.w * 0.5 + 0.5;
			if (all(greaterThan(uv, vec2(0.0))) && all(lessThan(uv, vec2(1.0)))) {
				// Fade towards the edges of the last frame, as SSR does.
				vec2 edge = min(uv, 1.0 - uv) / 0.05;
				float weight = clamp(min(edge.x, edge.y), 0.0, 1.0);
				// Rougher and farther: a blurrier mip of the last frame.
				float spread = roughness * t / max(length(vp), 1e-3) * 4.0;
				float lod = clamp(log2(1.0 + spread * fsize.y * 0.25), 0.0, data.depth_ab.w - 1.0);
				color = vec4(textureLod(last_frame, uv, lod).rgb, 1.0) * weight;
			}
		}
	}
	imageStore(output_color, pixel, color);
}
