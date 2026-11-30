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

	Size2i size = rb->get_internal_size();
	RID output;
	if (rb->has_texture(RB_SCOPE_RT_SUN_SHADOW, RB_RT_SUN_SHADOW)) {
		output = rb->get_texture(RB_SCOPE_RT_SUN_SHADOW, RB_RT_SUN_SHADOW);
		RD::TextureFormat tf = RD::get_singleton()->texture_get_format(output);
		if (int(tf.width) != size.x || int(tf.height) != size.y) {
			rb->clear_context(RB_SCOPE_RT_SUN_SHADOW);
			output = RID();
		}
	}
	if (output.is_null()) {
		output = rb->create_texture(RB_SCOPE_RT_SUN_SHADOW, RB_RT_SUN_SHADOW, RD::DATA_FORMAT_R8_UNORM, RD::TEXTURE_USAGE_SAMPLING_BIT | RD::TEXTURE_USAGE_STORAGE_BIT | RD::TEXTURE_USAGE_CAN_COPY_TO_BIT, RD::TEXTURE_SAMPLES_1, size);
	}

	RENDER_TIMESTAMP("RT Sun Shadow: Trace");
	if (traced) {
		Vector3 to_light = light_storage->light_instance_get_base_transform(rt_sun_light).basis.xform(Vector3(0, 0, 1)).normalized();
		float offset = GLOBAL_GET_CACHED(float, "rendering/lights_and_shadows/directional_shadow/ray_traced_normal_offset");
		rt_sun_shadow->trace(rb->get_depth_texture(), output, p_render_data->scene_data->cam_projection, p_render_data->scene_data->cam_transform, to_light, offset);
	} else {
		RD::get_singleton()->texture_clear(output, Color(1, 1, 1, 1), 0, 1, 0, 1);
	}

	RD::get_singleton()->draw_command_end_label();
}
