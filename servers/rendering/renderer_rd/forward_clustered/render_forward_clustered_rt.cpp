/**************************************************************************/
/*  render_forward_clustered_rt.cpp                                       */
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

// Forward+ ray-traced sun shadow: chooses the light, gathers its shadow casters into
// the ray-tracing structures and traces the visibility the scene shader reads.

#include "render_forward_clustered.h"

#include "core/config/project_settings.h"
#include "core/os/os.h"
#include "servers/rendering/renderer_rd/storage_rd/light_storage.h"
#include "servers/rendering/rendering_server_globals.h"

using namespace RendererSceneRenderImplementation;

bool RenderForwardClustered::_rt_sun_shadow_wanted(const RenderDataRD *p_render_data) const {
	if (rt_sun_shadow == nullptr || !RendererRD::RTSunShadow::is_supported()) {
		return false;
	}
	if (!GLOBAL_GET_CACHED(bool, "rendering/lights_and_shadows/directional_shadow/ray_traced")) {
		return false;
	}
	// Without ray-tracing hardware (M1, M2) only where the game measured it pays off.
	if (!RD::get_singleton()->has_feature(RD::SUPPORTS_RAY_QUERY_HARDWARE) && !GLOBAL_GET_CACHED(bool, "rendering/lights_and_shadows/directional_shadow/ray_traced_without_hardware")) {
		return false;
	}
	return get_debug_draw_mode() != RSE::VIEWPORT_DEBUG_DRAW_UNSHADED && p_render_data->render_shadow_count > 0;
}

RID RenderForwardClustered::_rt_sun_shadow_pick_light(const RenderDataRD *p_render_data) const {
	RendererRD::LightStorage *light_storage = RendererRD::LightStorage::get_singleton();
	// The first directional light that casts shadows this frame.
	for (int i = 0; i < p_render_data->render_shadow_count; i++) {
		RID li = p_render_data->render_shadows[i].light;
		if (light_storage->light_get_type(light_storage->light_instance_get_base_light(li)) == RSE::LIGHT_DIRECTIONAL) {
			return li;
		}
	}
	return RID();
}

void RenderForwardClustered::_rt_sun_shadow_process(RenderDataRD *p_render_data, const LocalVector<int> &p_rt_shadows) {
	Ref<RenderSceneBuffersRD> rb = p_render_data->render_buffers;
	ERR_FAIL_COND(rb.is_null());
	RendererRD::MeshStorage *mesh_storage = RendererRD::MeshStorage::get_singleton();
	RendererRD::LightStorage *light_storage = RendererRD::LightStorage::get_singleton();

	RENDER_TIMESTAMP("RT Sun Shadow: Structures");
	RD::get_singleton()->draw_command_begin_label("RT Sun Shadow");

	mesh_storage->rt_keep_multimesh_transforms = true;
	rt_sun_shadow->begin_scene(RSG::rasterizer->get_frame_number());

	// Casters appear once per cascade; take each once.
	thread_local HashSet<RenderGeometryInstance *> seen;
	seen.clear();
	for (int idx : p_rt_shadows) {
		const PagedArray<RenderGeometryInstance *> &list = p_render_data->render_shadows[idx].instances;
		for (uint32_t j = 0; j < list.size(); j++) {
			RenderGeometryInstance *gi = list[j];
			if (seen.has(gi)) {
				continue;
			}
			seen.insert(gi);
			GeometryInstanceForwardClustered *inst = static_cast<GeometryInstanceForwardClustered *>(gi);
			if (inst->data == nullptr || inst->mesh_instance.is_valid()) {
				continue; // Deformed meshes (skeletons, blend shapes) are not traced yet.
			}
			const RSE::InstanceType type = inst->data->base_type;
			if (type != RSE::INSTANCE_MESH && type != RSE::INSTANCE_MULTIMESH) {
				continue;
			}

			const float *mm = nullptr;
			uint32_t mm_count = 0;
			uint32_t mm_stride = 0;
			if (type == RSE::INSTANCE_MULTIMESH) {
				mm = mesh_storage->multimesh_get_rt_transforms(inst->data->base, mm_count, mm_stride);
				if (mm == nullptr || mm_count == 0) {
					continue;
				}
			}

			for (GeometryInstanceSurfaceDataCache *sc = inst->surface_caches; sc != nullptr; sc = sc->next) {
				if (!(sc->flags & GeometryInstanceSurfaceDataCache::FLAG_PASS_SHADOW)) {
					continue;
				}
				void *surface = sc->surface_shadow ? sc->surface_shadow : sc->surface;
				Transform3D decompress;
				RID blas = rt_sun_shadow->get_surface_blas(surface, decompress);
				if (blas.is_null()) {
					continue;
				}
				if (mm) {
					for (uint32_t k = 0; k < mm_count; k++) {
						const float *f = mm + k * mm_stride;
						Transform3D xf(f[0], f[1], f[2], f[4], f[5], f[6], f[8], f[9], f[10], f[3], f[7], f[11]);
						if (xf.basis.determinant() == 0) {
							continue; // Hidden by a zero scale.
						}
						rt_sun_shadow->add_instance(blas, inst->transform * xf * decompress);
					}
				} else {
					rt_sun_shadow->add_instance(blas, inst->transform * decompress);
				}
			}
		}
	}

	bool traced = rt_sun_shadow->end_scene();
	rt_sun_traced = traced;

	static const bool print_stats = OS::get_singleton()->get_environment("GODOT_RT_SUN_STATS") == "1";
	if (print_stats && RSG::rasterizer->get_frame_number() % 300 == 0) {
		const RendererRD::RTSunShadow::Stats &st = rt_sun_shadow->get_stats();
		print_line(vformat("RT_SUN_STATS instances=%d blas=%d built=%d skipped=%d casters=%d", st.instances, st.blas_live, st.blas_built, st.skipped_surfaces, seen.size()));
		// The largest casters and what their shadow shaders do (vertex changes and discards are not traced as drawn).
		struct Row {
			float size;
			String text;
		};
		LocalVector<Row> rows;
		for (RenderGeometryInstance *gi : seen) {
			GeometryInstanceForwardClustered *inst = static_cast<GeometryInstanceForwardClustered *>(gi);
			for (GeometryInstanceSurfaceDataCache *sc = inst->surface_caches; sc != nullptr; sc = sc->next) {
				if (!(sc->flags & GeometryInstanceSurfaceDataCache::FLAG_PASS_SHADOW)) {
					continue;
				}
				SceneShaderForwardClustered::ShaderData *sh = sc->shader_shadow ? sc->shader_shadow : sc->shader;
				AABB a = mesh_storage->mesh_surface_get_aabb(sc->surface_shadow ? sc->surface_shadow : sc->surface);
				float size = inst->transformed_aabb.size.length();
				rows.push_back({ size, vformat("type=%d mesh_aabb=%s world=%s vertex=%d discard=%d clip=%d world_coords=%d mm=%d", int(inst->data->base_type), a.size, inst->transformed_aabb.size, sh ? sh->uses_vertex : -1, sh ? sh->uses_discard : -1, sh ? sh->uses_alpha_clip : -1, sh ? sh->uses_world_coordinates : -1, inst->data->base_type == RSE::INSTANCE_MULTIMESH ? int(mesh_storage->multimesh_get_instances_to_draw(inst->data->base)) : 0) });
			}
		}
		struct RowGreater {
			_FORCE_INLINE_ bool operator()(const Row &p_a, const Row &p_b) const { return p_a.size > p_b.size; }
		};
		rows.sort_custom<RowGreater>();
		for (uint32_t r = 0; r < MIN(rows.size(), 12u); r++) {
			print_line("RT_SUN_CASTER " + rows[r].text);
		}
	}

	Size2i size = rb->get_internal_size();
	RID output;
	RID traced_tex;
	if (rb->has_texture(RB_SCOPE_RT_SUN_SHADOW, RB_RT_SUN_SHADOW)) {
		output = rb->get_texture(RB_SCOPE_RT_SUN_SHADOW, RB_RT_SUN_SHADOW);
		RD::TextureFormat tf = RD::get_singleton()->texture_get_format(output);
		if (int(tf.width) != size.x || int(tf.height) != size.y || !rb->has_texture(RB_SCOPE_RT_SUN_SHADOW, RB_RT_SUN_TRACED)) {
			rb->clear_context(RB_SCOPE_RT_SUN_SHADOW);
			output = RID();
		} else {
			traced_tex = rb->get_texture(RB_SCOPE_RT_SUN_SHADOW, RB_RT_SUN_TRACED);
		}
	}
	if (output.is_null()) {
		output = rb->create_texture(RB_SCOPE_RT_SUN_SHADOW, RB_RT_SUN_SHADOW, RD::DATA_FORMAT_R8_UNORM, RD::TEXTURE_USAGE_SAMPLING_BIT | RD::TEXTURE_USAGE_STORAGE_BIT | RD::TEXTURE_USAGE_CAN_COPY_TO_BIT, RD::TEXTURE_SAMPLES_1, size);
		traced_tex = rb->create_texture(RB_SCOPE_RT_SUN_SHADOW, RB_RT_SUN_TRACED, RD::DATA_FORMAT_R16G16_SFLOAT, RD::TEXTURE_USAGE_SAMPLING_BIT | RD::TEXTURE_USAGE_STORAGE_BIT, RD::TEXTURE_SAMPLES_1, size);
	}

	RENDER_TIMESTAMP("RT Sun Shadow: Trace");
	if (traced) {
		Vector3 to_light = light_storage->light_instance_get_base_transform(rt_sun_light).basis.xform(Vector3(0, 0, 1)).normalized();
		float offset = GLOBAL_GET_CACHED(float, "rendering/lights_and_shadows/directional_shadow/ray_traced_normal_offset");
		// The light's angular size, at least the real sun's (0.53 degrees): soft edges that widen with the
		// distance to the caster. ray_traced_soft = false traces hard shadows (for comparisons).
		const bool hard = !GLOBAL_GET_CACHED(bool, "rendering/lights_and_shadows/directional_shadow/ray_traced_soft");
		float angle_deg = MAX(light_storage->light_get_param(light_storage->light_instance_get_base_light(rt_sun_light), RSE::LIGHT_PARAM_SIZE), 0.53f);
		float angle = hard ? 0.0f : Math::deg_to_rad(angle_deg);
		rt_sun_shadow->trace(rb->get_depth_texture(), traced_tex, output, p_render_data->scene_data->cam_projection, p_render_data->scene_data->cam_transform, to_light, offset, angle, RSG::rasterizer->get_frame_number());
	} else {
		RD::get_singleton()->texture_clear(output, Color(1, 1, 1, 1), 0, 1, 0, 1);
	}

	RD::get_singleton()->draw_command_end_label();
}

void RenderForwardClustered::_rt_ao_process(RenderDataRD *p_render_data) {
	Ref<RenderSceneBuffersRD> rb = p_render_data->render_buffers;
	ERR_FAIL_COND(rb.is_null());
	RENDER_TIMESTAMP("RT AO");
	RD::get_singleton()->draw_command_begin_label("RT AO");
	Size2i size = rb->get_internal_size();
	Size2i half = Size2i((size.x + 1) / 2, (size.y + 1) / 2);
	// SSAO's output, which the scene shader reads.
	rb->create_texture(RB_SCOPE_SSAO, RB_FINAL, RD::DATA_FORMAT_R8_UNORM, RD::TEXTURE_USAGE_SAMPLING_BIT | RD::TEXTURE_USAGE_STORAGE_BIT, RD::TEXTURE_SAMPLES_1);
	RID output = rb->get_texture_slice(RB_SCOPE_SSAO, RB_FINAL, 0, 0);
	if (rb->has_texture(SNAME("rt_ao"), SNAME("ao_traced"))) {
		RD::TextureFormat tf = RD::get_singleton()->texture_get_format(rb->get_texture(SNAME("rt_ao"), SNAME("ao_traced")));
		if (int(tf.width) != half.x || int(tf.height) != half.y) {
			rb->clear_context(SNAME("rt_ao"));
		}
	}
	RID traced = rb->create_texture(SNAME("rt_ao"), SNAME("ao_traced"), RD::DATA_FORMAT_R16G16_SFLOAT, RD::TEXTURE_USAGE_SAMPLING_BIT | RD::TEXTURE_USAGE_STORAGE_BIT, RD::TEXTURE_SAMPLES_1, half);
	rt_sun_shadow->trace_ao(rb->get_depth_texture(), traced, output, p_render_data->scene_data->cam_projection, p_render_data->scene_data->cam_transform,
			environment_get_ssao_radius(p_render_data->environment), environment_get_ssao_intensity(p_render_data->environment), environment_get_ssao_power(p_render_data->environment), RSG::rasterizer->get_frame_number());
	RD::get_singleton()->draw_command_end_label();
}

bool RenderForwardClustered::_rt_reflections_process(RenderDataRD *p_render_data, RID p_normal_roughness) {
	Ref<RenderSceneBuffersRD> rb = p_render_data->render_buffers;
	ERR_FAIL_COND_V(rb.is_null(), false);
	Ref<RenderBufferDataForwardClustered> rb_data = rb->get_custom_data(RB_SCOPE_FORWARD_CLUSTERED);
	ERR_FAIL_COND_V(rb_data.is_null(), false);
	ss_effects->ssr_allocate_buffers(rb, rb_data->ss_effects_data.ssr, rb->get_base_data_format());
	// At half size the scene shader reads the full-size output without resolving it: write that.
	if (!rb_data->ss_effects_data.ssr.half_size || !rb->has_texture(RB_SCOPE_SSR, RB_FINAL) || !rb->has_texture(RB_SCOPE_SSLF, RB_LAST_FRAME)) {
		return false;
	}
	RENDER_TIMESTAMP("RT Reflections");
	RD::get_singleton()->draw_command_begin_label("RT Reflections");
	Projection correction;
	correction.set_depth_correction(true);
	// The last frame's camera, as SSR keeps it (and keeps it current here, for when SSR returns).
	Projection world_to_last_clip = rb_data->ss_effects_data.ssr_last_frame_projections[0] * Projection(rb_data->ss_effects_data.ssr_last_frame_transform.affine_inverse());
	rb_data->ss_effects_data.ssr_last_frame_projections[0] = correction * p_render_data->scene_data->view_projection[0];
	rb_data->ss_effects_data.ssr_last_frame_transform = p_render_data->scene_data->cam_transform;
	rt_sun_shadow->trace_reflections(rb->get_depth_texture(), p_normal_roughness, rb->get_texture(RB_SCOPE_SSLF, RB_LAST_FRAME), rb->get_texture_slice(RB_SCOPE_SSR, RB_FINAL, 0, 0),
			p_render_data->scene_data->cam_projection, p_render_data->scene_data->cam_transform, world_to_last_clip, p_render_data->scene_data->z_far);
	RD::get_singleton()->draw_command_end_label();
	return true;
}
