/**************************************************************************/
/*  rt_sun_shadow.cpp                                                     */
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

#include "rt_sun_shadow.h"

#include "servers/rendering/renderer_rd/storage_rd/material_storage.h"
#include "servers/rendering/renderer_rd/uniform_set_cache_rd.h"

using namespace RendererRD;

bool RTSunShadow::is_supported() {
	RenderingDevice *rd = RD::get_singleton();
	return rd != nullptr && rd->has_feature(RD::SUPPORTS_RAY_QUERY);
}

RTSunShadow::RTSunShadow() {
	if (!is_supported()) {
		return;
	}
	Vector<String> modes;
	modes.push_back("");
	shader.initialize(modes);
	shader_version = shader.version_create();
	RID s = shader.version_get_shader(shader_version, 0);
	ERR_FAIL_COND_MSG(s.is_null(), "Ray-traced sun shadow: the shader did not compile.");
	pipeline = RD::get_singleton()->compute_pipeline_create(s);
	initialized = pipeline.is_valid();
}

RTSunShadow::~RTSunShadow() {
	RenderingDevice *rd = RD::get_singleton();
	for (KeyValue<void *, BLASEntry> &e : blas_cache) {
		if (rd->acceleration_structure_is_valid(e.value.blas)) {
			rd->free_rid(e.value.blas);
		}
	}
	if (tlas.is_valid()) {
		rd->free_rid(tlas);
	}
	if (shader_version.is_valid()) {
		shader.version_free(shader_version);
	}
}

void RTSunShadow::begin_scene(uint64_t p_frame) {
	frame = p_frame;
	instances.clear();
	stats = Stats();
	if ((frame % 120) == 0) {
		_prune();
	}
}

RID RTSunShadow::get_surface_blas(void *p_surface, Transform3D &r_decompress) {
	if (!initialized) {
		return RID();
	}
	RenderingDevice *rd = RD::get_singleton();
	MeshStorage::RTSurfaceGeometry g;
	if (!MeshStorage::get_singleton()->mesh_surface_get_rt_geometry(p_surface, g)) {
		stats.skipped_surfaces++;
		return RID();
	}

	BLASEntry *e = blas_cache.getptr(p_surface);
	// A freed mesh frees its BLAS with its vertex buffer; a reused surface pointer has another buffer.
	if (e && (e->vertex_buffer != g.vertex_buffer || !rd->acceleration_structure_is_valid(e->blas))) {
		if (rd->acceleration_structure_is_valid(e->blas)) {
			rd->free_rid(e->blas);
		}
		blas_cache.erase(p_surface);
		e = nullptr;
	}
	if (!e) {
		RD::AccelerationStructureGeometry geom;
		geom.flags = RD::ACCELERATION_STRUCTURE_GEOMETRY_OPAQUE_BIT;
		geom.vertex_buffer = g.vertex_buffer;
		geom.vertex_stride = g.vertex_stride;
		geom.vertex_count = g.vertex_count;
		geom.vertex_format = g.vertex_format;
		if (g.index_buffer.is_valid() && g.index_count >= 3) {
			geom.index_buffer = g.index_buffer;
			geom.index_count = g.index_count - g.index_count % 3;
		} else if (g.vertex_count % 3 != 0) {
			stats.skipped_surfaces++;
			return RID();
		}
		RID blas = rd->blas_create({ &geom, 1 }, RD::ACCELERATION_STRUCTURE_PREFER_FAST_TRACE_BIT);
		if (blas.is_null() || rd->blas_build(blas) != OK) {
			stats.skipped_surfaces++;
			return RID();
		}
		stats.blas_built++;
		BLASEntry entry;
		entry.blas = blas;
		entry.vertex_buffer = g.vertex_buffer;
		entry.decompress = g.decompress;
		e = &blas_cache.insert(p_surface, entry)->value;
	}
	e->last_used = frame;
	r_decompress = e->decompress;
	return e->blas;
}

void RTSunShadow::add_instance(RID p_blas, const Transform3D &p_transform) {
	RD::AccelerationStructureInstance inst;
	inst.transform = p_transform;
	inst.blas = p_blas;
	inst.mask = 0xFF;
	inst.flags = RD::ACCELERATION_STRUCTURE_INSTANCE_FORCE_OPAQUE_BIT | RD::ACCELERATION_STRUCTURE_INSTANCE_TRIANGLE_FACING_CULL_DISABLE_BIT;
	instances.push_back(inst);
}

bool RTSunShadow::end_scene() {
	stats.instances = instances.size();
	stats.blas_live = blas_cache.size();
	if (!initialized || instances.is_empty()) {
		return false;
	}
	RenderingDevice *rd = RD::get_singleton();
	if (instances.size() > tlas_capacity || tlas.is_null()) {
		if (tlas.is_valid()) {
			rd->free_rid(tlas);
		}
		tlas_capacity = MAX(Math::next_power_of_2(instances.size()), 1024u);
		tlas = rd->tlas_create(tlas_capacity, RD::ACCELERATION_STRUCTURE_PREFER_FAST_BUILD_BIT);
		ERR_FAIL_COND_V(tlas.is_null(), false);
	}
	return rd->tlas_build(tlas, Span<RD::AccelerationStructureInstance>(instances.ptr(), instances.size())) == OK;
}

void RTSunShadow::trace(RID p_depth_texture, RID p_output_image, const Projection &p_projection, const Transform3D &p_camera, const Vector3 &p_to_light_world, float p_normal_offset) {
	ERR_FAIL_COND(!initialized || tlas.is_null());
	RenderingDevice *rd = RD::get_singleton();
	UniformSetCacheRD *uniform_set_cache = UniformSetCacheRD::get_singleton();
	MaterialStorage *material_storage = MaterialStorage::get_singleton();

	Projection correction;
	correction.set_depth_correction(true);
	Projection inv = (correction * p_projection).inverse();

	PushConstant pc = {};
	for (int c = 0; c < 4; c++) {
		for (int r = 0; r < 4; r++) {
			pc.inv_projection[c * 4 + r] = inv.columns[c][r];
		}
	}
	const Basis &b = p_camera.basis;
	const Vector3 &o = p_camera.origin;
	float *rows[3] = { pc.cam_row0, pc.cam_row1, pc.cam_row2 };
	for (int r = 0; r < 3; r++) {
		rows[r][0] = b.rows[r][0];
		rows[r][1] = b.rows[r][1];
		rows[r][2] = b.rows[r][2];
		rows[r][3] = o[r];
	}
	pc.light_dir_bias[0] = p_to_light_world.x;
	pc.light_dir_bias[1] = p_to_light_world.y;
	pc.light_dir_bias[2] = p_to_light_world.z;
	pc.light_dir_bias[3] = p_normal_offset;

	RID sampler = material_storage->sampler_rd_get_default(RSE::CANVAS_ITEM_TEXTURE_FILTER_NEAREST, RSE::CANVAS_ITEM_TEXTURE_REPEAT_DISABLED);
	RD::Uniform u_tlas(RD::UNIFORM_TYPE_ACCELERATION_STRUCTURE, 0, tlas);
	RD::Uniform u_depth(RD::UNIFORM_TYPE_SAMPLER_WITH_TEXTURE, 1, Vector<RID>({ sampler, p_depth_texture }));
	RD::Uniform u_out(RD::UNIFORM_TYPE_IMAGE, 2, p_output_image);
	RID shader_rd = shader.version_get_shader(shader_version, 0);

	Size2i size = Size2i(rd->texture_get_format(p_output_image).width, rd->texture_get_format(p_output_image).height);

	RD::ComputeListID cl = rd->compute_list_begin();
	rd->compute_list_bind_compute_pipeline(cl, pipeline);
	rd->compute_list_bind_uniform_set(cl, uniform_set_cache->get_cache(shader_rd, 0, u_tlas, u_depth, u_out), 0);
	rd->compute_list_set_push_constant(cl, &pc, sizeof(PushConstant));
	rd->compute_list_dispatch_threads(cl, size.x, size.y, 1);
	rd->compute_list_end();
}

void RTSunShadow::_prune() {
	RenderingDevice *rd = RD::get_singleton();
	LocalVector<void *> old;
	for (const KeyValue<void *, BLASEntry> &e : blas_cache) {
		if (frame - e.value.last_used > 600) {
			old.push_back(e.key);
		}
	}
	for (void *k : old) {
		RID blas = blas_cache[k].blas;
		if (rd->acceleration_structure_is_valid(blas)) {
			rd->free_rid(blas);
		}
		blas_cache.erase(k);
	}
}
