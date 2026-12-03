/**************************************************************************/
/*  rt_sun_shadow.h                                                       */
/**************************************************************************/
/*                         This file is part of:                          */
/*                             GODOT ENGINE                               */
/*                        https://godotengine.org                         */
/**************************************************************************/
/* Copyright (c) 2014-present Godot Engine contributors (see AUTHORS.md). */
/* Copyright (c) 2007-2014 Juan Linietsky, Ariel Manzur.                  */
/*                                                                        */
/* Permission is hereby granted, free of charge, to any person obtaining  */
/* a copy of this software and associated documentation files (the        */
/* "Software"), to deal in the Software without restriction, including    */
/* without limitation the rights to use, copy, modify, merge, publish,    */
/* distribute, sublicense, and/or sell copies of the Software, and to     */
/* permit persons to whom the Software is furnished to do so, subject to  */
/* the following conditions:                                              */
/*                                                                        */
/* The above copyright notice and this permission notice shall be         */
/* included in all copies or substantial portions of the Software.        */
/*                                                                        */
/* THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND,        */
/* EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF     */
/* MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. */
/* IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY   */
/* CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT,   */
/* TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE      */
/* SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.                 */
/**************************************************************************/

#pragma once

#include "core/templates/hash_map.h"
#include "core/templates/local_vector.h"
#include "servers/rendering/renderer_rd/shaders/effects/rt_ao.glsl.gen.h"
#include "servers/rendering/renderer_rd/shaders/effects/rt_reflections.glsl.gen.h"
#include "servers/rendering/renderer_rd/shaders/effects/rt_sun_shadow.glsl.gen.h"
#include "servers/rendering/renderer_rd/shaders/effects/rt_sun_shadow_filter.glsl.gen.h"
#include "servers/rendering/renderer_rd/storage_rd/mesh_storage.h"
#include "servers/rendering/rendering_device.h"

namespace RendererRD {

// Ray-traced shadow of the sun (one directional light) for Forward+, on devices with
// hardware ray queries. Keeps one BLAS per mesh surface, rebuilds the TLAS of the light's
// shadow casters every frame, and traces one shadow ray per pixel after the depth pre-pass.
class RTSunShadow {
public:
	struct Stats {
		uint32_t instances = 0;
		uint32_t blas_live = 0;
		uint32_t blas_built = 0;
		uint32_t skipped_surfaces = 0;
	};

	static bool is_supported();

	RTSunShadow();
	~RTSunShadow();

	void begin_scene(uint64_t p_frame);
	// Returns the BLAS of a surface (built on first use) and the transform that decodes its stored positions.
	RID get_surface_blas(void *p_surface, Transform3D &r_decompress);
	void add_instance(RID p_blas, const Transform3D &p_transform);
	// Builds the TLAS. False when there is nothing to trace.
	bool end_scene();

	// Traces into p_traced (RG16F: visibility, hit distance), then filters into p_output (R8).
	// p_sun_angle is the sun's angular diameter in radians (0: hard shadows, no filter).
	void trace(RID p_depth_texture, RID p_traced, RID p_output, const Projection &p_projection, const Transform3D &p_camera, const Vector3 &p_to_light_world, float p_normal_offset, float p_sun_angle, uint32_t p_frame);
	// The TLAS (always valid once supported: an empty scene is one far-away triangle).
	RID get_tlas() const { return tlas; }

	// Ambient occlusion traced against the same TLAS, in place of SSAO: into p_traced (RG16F, half
	// resolution), then blurred into p_output (R8, full resolution; SSAO's texture).
	// p_radius in world units; p_intensity and p_power as SSAO's.
	void trace_ao(RID p_depth_texture, RID p_traced, RID p_output, const Projection &p_projection, const Transform3D &p_camera, float p_radius, float p_intensity, float p_power, uint32_t p_frame);
	bool is_ao_ready() const { return ao_initialized; }

	// Mirror reflections traced against the same TLAS, in place of SSR: colour from p_last_frame (SSR's
	// last-frame buffer, mipmapped) where the reflected point was on screen. Writes p_output (RGBA16F,
	// SSR's output at full resolution). p_world_to_last_clip: the last frame's corrected projection and view.
	void trace_reflections(RID p_depth_texture, RID p_normal_roughness, RID p_last_frame, RID p_output, const Projection &p_projection, const Transform3D &p_camera, const Projection &p_world_to_last_clip, float p_max_distance);
	bool is_reflections_ready() const { return reflections_pipeline.is_valid(); }

	const Stats &get_stats() const { return stats; }

private:
	struct PushConstant {
		float proj[4];
		float depth_sun[4];
		float cam_row0[4];
		float cam_row1[4];
		float cam_row2[4];
		float light_dir_bias[4];
	};
	static_assert(sizeof(PushConstant) == 96);

	struct FilterPushConstant {
		float projection_info[4];
		float screen_size[2];
		float frame;
		float max_radius_px;
	};

	struct BLASEntry {
		RID blas;
		RID vertex_buffer;
		Transform3D decompress;
		uint64_t last_used = 0;
	};

	RtSunShadowShaderRD shader;
	RID shader_version;
	RID pipeline;
	RtSunShadowFilterShaderRD filter_shader;
	RID filter_version;
	RID filter_pipeline;
	RtAoShaderRD ao_shader;
	RID ao_version;
	RID ao_trace_pipeline;
	RID ao_filter_pipeline;
	bool ao_initialized = false;
	RtReflectionsShaderRD reflections_shader;
	RID reflections_version;
	RID reflections_pipeline;
	RID reflections_ubo;
	bool initialized = false;
	RID empty_vertices;
	RID empty_blas;

	HashMap<void *, BLASEntry> blas_cache;
	LocalVector<RD::AccelerationStructureInstance> instances;
	RID tlas;
	uint32_t tlas_capacity = 0;
	uint64_t frame = 0;
	Stats stats;

	void _prune();
};

} // namespace RendererRD
