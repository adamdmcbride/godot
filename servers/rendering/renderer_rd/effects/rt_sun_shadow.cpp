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
	filter_shader.initialize(modes);
	filter_version = filter_shader.version_create();
	RID fs = filter_shader.version_get_shader(filter_version, 0);
	ERR_FAIL_COND_MSG(fs.is_null(), "Ray-traced sun shadow: the filter shader did not compile.");
	filter_pipeline = RD::get_singleton()->compute_pipeline_create(fs);
	initialized = pipeline.is_valid() && filter_pipeline.is_valid();

	Vector<String> ao_modes;
	ao_modes.push_back("\n#define MODE_TRACE\n");
	ao_modes.push_back("\n#define MODE_FILTER\n");
	ao_shader.initialize(ao_modes);
	ao_version = ao_shader.version_create();
	RID ao_trace = ao_shader.version_get_shader(ao_version, 0);
	RID ao_filter = ao_shader.version_get_shader(ao_version, 1);
	if (ao_trace.is_valid() && ao_filter.is_valid()) {
		ao_trace_pipeline = RD::get_singleton()->compute_pipeline_create(ao_trace);
		ao_filter_pipeline = RD::get_singleton()->compute_pipeline_create(ao_filter);
	}
	ao_initialized = initialized && ao_trace_pipeline.is_valid() && ao_filter_pipeline.is_valid();

	reflections_shader.initialize(modes);
	reflections_version = reflections_shader.version_create();
	RID refl = reflections_shader.version_get_shader(reflections_version, 0);
	if (initialized && refl.is_valid()) {
		reflections_pipeline = RD::get_singleton()->compute_pipeline_create(refl);
		reflections_ubo = RD::get_singleton()->uniform_buffer_create(sizeof(float) * (16 * 3 + 4 * 3));
	}

	// A TLAS exists from the start (the scene shader binds it for transparent surfaces): one
	// triangle far below everything until the first frame with casters rebuilds it.
	if (initialized) {
		RenderingDevice *rd = RD::get_singleton();
		const float tri[9] = { 0, -1e7, 0, 1, -1e7, 0, 0, -1e7, 1 };
		Vector<uint8_t> bytes;
		bytes.resize(sizeof(tri));
		memcpy(bytes.ptrw(), tri, sizeof(tri));
		empty_vertices = rd->vertex_buffer_create(bytes.size(), bytes, RD::BUFFER_CREATION_ACCELERATION_STRUCTURE_BUILD_INPUT_READ_ONLY_BIT);
		RD::AccelerationStructureGeometry geom;
		geom.flags = RD::ACCELERATION_STRUCTURE_GEOMETRY_OPAQUE_BIT;
		geom.geometry.triangles = {};
		geom.geometry.triangles.vertex_buffer = empty_vertices;
		geom.geometry.triangles.vertex_stride = 12;
		geom.geometry.triangles.vertex_count = 3;
		geom.geometry.triangles.vertex_format = RD::DATA_FORMAT_R32G32B32_SFLOAT;
		empty_blas = rd->blas_create({ &geom, 1 }, RD::ACCELERATION_STRUCTURE_PREFER_FAST_TRACE_BIT);
		rd->blas_build(empty_blas);
		tlas_capacity = 1024;
		tlas = rd->tlas_create(tlas_capacity, RD::ACCELERATION_STRUCTURE_PREFER_FAST_BUILD_BIT);
		RD::AccelerationStructureInstance inst;
		inst.blas = empty_blas;
		rd->tlas_build(tlas, Span<RD::AccelerationStructureInstance>(&inst, 1));
	}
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
	if (empty_vertices.is_valid()) {
		rd->free_rid(empty_vertices); // Frees empty_blas with it.
	}
	if (shader_version.is_valid()) {
		shader.version_free(shader_version);
	}
	if (filter_version.is_valid()) {
		filter_shader.version_free(filter_version);
	}
	if (ao_version.is_valid()) {
		ao_shader.version_free(ao_version);
	}
	if (reflections_ubo.is_valid()) {
		rd->free_rid(reflections_ubo);
	}
	if (reflections_version.is_valid()) {
		reflections_shader.version_free(reflections_version);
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
		geom.geometry.triangles = {};
		geom.geometry.triangles.vertex_buffer = g.vertex_buffer;
		geom.geometry.triangles.vertex_stride = g.vertex_stride;
		geom.geometry.triangles.vertex_count = g.vertex_count;
		geom.geometry.triangles.vertex_format = g.vertex_format;
		if (g.index_buffer.is_valid() && g.index_count >= 3) {
			geom.geometry.triangles.index_buffer = g.index_buffer;
			geom.geometry.triangles.index_count = g.index_count - g.index_count % 3;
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
	if (!initialized) {
		return false;
	}
	if (instances.is_empty()) {
		RD::AccelerationStructureInstance inst;
		inst.blas = empty_blas;
		instances.push_back(inst); // Keep the TLAS valid for the scene shader.
		RD::get_singleton()->tlas_build(tlas, Span<RD::AccelerationStructureInstance>(instances.ptr(), 1));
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

void RTSunShadow::trace(RID p_depth_texture, RID p_traced, RID p_output, const Projection &p_projection, const Transform3D &p_camera, const Vector3 &p_to_light_world, float p_normal_offset, float p_sun_angle, uint32_t p_frame) {
	ERR_FAIL_COND(!initialized || tlas.is_null());
	RenderingDevice *rd = RD::get_singleton();
	UniformSetCacheRD *uniform_set_cache = UniformSetCacheRD::get_singleton();
	MaterialStorage *material_storage = MaterialStorage::get_singleton();

	Projection correction;
	correction.set_depth_correction(true);
	Projection proj = correction * p_projection;
	Projection inv = proj.inverse();
	const float tan_half = Math::tan(p_sun_angle * 0.5f);
	// z_lin = A / (depth + B) for a perspective projection (reverse-Z, corrected).
	const float c2w = inv.columns[2][3];
	const float depth_a = Math::abs(c2w) > 1e-12f ? Math::abs(inv.columns[3][2] / c2w) : 1.0f;
	const float depth_b = Math::abs(c2w) > 1e-12f ? inv.columns[3][3] / c2w : 0.0f;

	PushConstant pc = {};
	pc.proj[0] = 1.0f / proj.columns[0][0];
	pc.proj[1] = 1.0f / proj.columns[1][1];
	pc.proj[2] = proj.columns[2][0];
	pc.proj[3] = proj.columns[2][1];
	pc.depth_sun[0] = depth_a;
	pc.depth_sun[1] = depth_b;
	pc.depth_sun[2] = tan_half;
	pc.depth_sun[3] = float(p_frame % 64);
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

	RID nearest = material_storage->sampler_rd_get_default(RSE::CANVAS_ITEM_TEXTURE_FILTER_NEAREST, RSE::CANVAS_ITEM_TEXTURE_REPEAT_DISABLED);
	RD::Uniform u_tlas(RD::UNIFORM_TYPE_ACCELERATION_STRUCTURE, 0, tlas);
	RD::Uniform u_depth(RD::UNIFORM_TYPE_SAMPLER_WITH_TEXTURE, 1, Vector<RID>({ nearest, p_depth_texture }));
	RD::Uniform u_traced_out(RD::UNIFORM_TYPE_IMAGE, 2, p_traced);
	RID shader_rd = shader.version_get_shader(shader_version, 0);

	RD::TextureFormat tf = rd->texture_get_format(p_output);
	Size2i size = Size2i(tf.width, tf.height);

	RD::ComputeListID cl = rd->compute_list_begin();
	rd->compute_list_bind_compute_pipeline(cl, pipeline);
	rd->compute_list_bind_uniform_set(cl, uniform_set_cache->get_cache(shader_rd, 0, u_tlas, u_depth, u_traced_out), 0);
	rd->compute_list_set_push_constant(cl, &pc, sizeof(PushConstant));
	rd->compute_list_dispatch_threads(cl, size.x, size.y, 1);
	rd->compute_list_end();

	// Filter: z_view = A / (depth + B) for a perspective projection (reverse-Z, corrected).
	FilterPushConstant fpc = {};
	fpc.projection_info[0] = depth_a;
	fpc.projection_info[1] = depth_b;
	fpc.projection_info[2] = Math::abs(pc.proj[1]);
	fpc.projection_info[3] = tan_half;
	fpc.screen_size[0] = size.x;
	fpc.screen_size[1] = size.y;
	fpc.frame = float(p_frame % 64);
	fpc.max_radius_px = tan_half > 0.0f ? 12.0f : 0.0f;

	RD::Uniform u_traced(RD::UNIFORM_TYPE_SAMPLER_WITH_TEXTURE, 0, Vector<RID>({ nearest, p_traced }));
	RD::Uniform u_depth2(RD::UNIFORM_TYPE_SAMPLER_WITH_TEXTURE, 1, Vector<RID>({ nearest, p_depth_texture }));
	RD::Uniform u_out(RD::UNIFORM_TYPE_IMAGE, 2, p_output);
	RID filter_rd = filter_shader.version_get_shader(filter_version, 0);
	cl = rd->compute_list_begin();
	rd->compute_list_bind_compute_pipeline(cl, filter_pipeline);
	rd->compute_list_bind_uniform_set(cl, uniform_set_cache->get_cache(filter_rd, 0, u_traced, u_depth2, u_out), 0);
	rd->compute_list_set_push_constant(cl, &fpc, sizeof(FilterPushConstant));
	rd->compute_list_dispatch_threads(cl, size.x, size.y, 1);
	rd->compute_list_end();
}

void RTSunShadow::trace_ao(RID p_depth_texture, RID p_traced, RID p_output, const Projection &p_projection, const Transform3D &p_camera, float p_radius, float p_intensity, float p_power, uint32_t p_frame) {
	ERR_FAIL_COND(!ao_initialized || tlas.is_null());
	RenderingDevice *rd = RD::get_singleton();
	UniformSetCacheRD *uniform_set_cache = UniformSetCacheRD::get_singleton();
	MaterialStorage *material_storage = MaterialStorage::get_singleton();

	Projection correction;
	correction.set_depth_correction(true);
	Projection proj = correction * p_projection;
	Projection inv = proj.inverse();
	const float c2w = inv.columns[2][3];

	PushConstant pc = {};
	pc.proj[0] = 1.0f / proj.columns[0][0];
	pc.proj[1] = 1.0f / proj.columns[1][1];
	pc.proj[2] = proj.columns[2][0];
	pc.proj[3] = proj.columns[2][1];
	pc.depth_sun[0] = Math::abs(c2w) > 1e-12f ? Math::abs(inv.columns[3][2] / c2w) : 1.0f;
	pc.depth_sun[1] = Math::abs(c2w) > 1e-12f ? inv.columns[3][3] / c2w : 0.0f;
	pc.depth_sun[2] = MAX(p_radius, 0.01f);
	// The same rays every frame: without a history to average them in, turning them would flicker.
	pc.depth_sun[3] = 0.0f;
	const Basis &b = p_camera.basis;
	const Vector3 &o = p_camera.origin;
	float *rows[3] = { pc.cam_row0, pc.cam_row1, pc.cam_row2 };
	for (int r = 0; r < 3; r++) {
		rows[r][0] = b.rows[r][0];
		rows[r][1] = b.rows[r][1];
		rows[r][2] = b.rows[r][2];
		rows[r][3] = o[r];
	}
	RD::TextureFormat tf = rd->texture_get_format(p_output);
	pc.light_dir_bias[0] = p_intensity;
	pc.light_dir_bias[1] = p_power;
	pc.light_dir_bias[2] = tf.width;
	pc.light_dir_bias[3] = tf.height;
	RD::TextureFormat htf = rd->texture_get_format(p_traced);

	RID nearest = material_storage->sampler_rd_get_default(RSE::CANVAS_ITEM_TEXTURE_FILTER_NEAREST, RSE::CANVAS_ITEM_TEXTURE_REPEAT_DISABLED);
	RID trace_rd = ao_shader.version_get_shader(ao_version, 0);
	RID filter_rd = ao_shader.version_get_shader(ao_version, 1);

	RD::Uniform u_tlas(RD::UNIFORM_TYPE_ACCELERATION_STRUCTURE, 0, tlas);
	RD::Uniform u_depth(RD::UNIFORM_TYPE_SAMPLER_WITH_TEXTURE, 1, Vector<RID>({ nearest, p_depth_texture }));
	RD::Uniform u_traced_out(RD::UNIFORM_TYPE_IMAGE, 2, p_traced);
	RD::ComputeListID cl = rd->compute_list_begin();
	rd->compute_list_bind_compute_pipeline(cl, ao_trace_pipeline);
	rd->compute_list_bind_uniform_set(cl, uniform_set_cache->get_cache(trace_rd, 0, u_tlas, u_depth, u_traced_out), 0);
	rd->compute_list_set_push_constant(cl, &pc, sizeof(PushConstant));
	rd->compute_list_dispatch_threads(cl, htf.width, htf.height, 1);
	rd->compute_list_end();

	RD::Uniform u_traced(RD::UNIFORM_TYPE_SAMPLER_WITH_TEXTURE, 0, Vector<RID>({ nearest, p_traced }));
	RD::Uniform u_out(RD::UNIFORM_TYPE_IMAGE, 2, p_output);
	cl = rd->compute_list_begin();
	rd->compute_list_bind_compute_pipeline(cl, ao_filter_pipeline);
	rd->compute_list_bind_uniform_set(cl, uniform_set_cache->get_cache(filter_rd, 0, u_traced, u_depth, u_out), 0);
	rd->compute_list_set_push_constant(cl, &pc, sizeof(PushConstant));
	rd->compute_list_dispatch_threads(cl, tf.width, tf.height, 1);
	rd->compute_list_end();
}

static void _rt_store_matrix(const Projection &p_m, float *r_out) {
	for (int c = 0; c < 4; c++) {
		for (int r = 0; r < 4; r++) {
			r_out[c * 4 + r] = p_m.columns[c][r];
		}
	}
}

void RTSunShadow::trace_reflections(RID p_depth_texture, RID p_normal_roughness, RID p_last_frame, RID p_output, const Projection &p_projection, const Transform3D &p_camera, const Projection &p_world_to_last_clip, float p_max_distance) {
	ERR_FAIL_COND(!initialized || reflections_pipeline.is_null() || tlas.is_null());
	RenderingDevice *rd = RD::get_singleton();
	UniformSetCacheRD *uniform_set_cache = UniformSetCacheRD::get_singleton();
	MaterialStorage *material_storage = MaterialStorage::get_singleton();

	Projection correction;
	correction.set_depth_correction(true);
	Projection proj = correction * p_projection;
	Projection inv = proj.inverse();
	const float c2w = inv.columns[2][3];
	RD::TextureFormat tf = rd->texture_get_format(p_output);
	RD::TextureFormat lf = rd->texture_get_format(p_last_frame);

	float data[16 * 3 + 4 * 3] = {};
	_rt_store_matrix(Projection(p_camera), data);
	_rt_store_matrix(Projection(p_camera.affine_inverse()), data + 16);
	_rt_store_matrix(p_world_to_last_clip, data + 32);
	float *v = data + 48;
	v[0] = 1.0f / proj.columns[0][0];
	v[1] = 1.0f / proj.columns[1][1];
	v[2] = proj.columns[2][0];
	v[3] = proj.columns[2][1];
	v[4] = Math::abs(c2w) > 1e-12f ? Math::abs(inv.columns[3][2] / c2w) : 1.0f;
	v[5] = Math::abs(c2w) > 1e-12f ? inv.columns[3][3] / c2w : 0.0f;
	v[6] = p_max_distance;
	v[7] = float(MAX(lf.mipmaps, 1u));
	v[8] = tf.width;
	v[9] = tf.height;
	rd->buffer_update(reflections_ubo, 0, sizeof(data), data);

	RID nearest = material_storage->sampler_rd_get_default(RSE::CANVAS_ITEM_TEXTURE_FILTER_NEAREST, RSE::CANVAS_ITEM_TEXTURE_REPEAT_DISABLED);
	RID mipmapped = material_storage->sampler_rd_get_default(RSE::CANVAS_ITEM_TEXTURE_FILTER_LINEAR_WITH_MIPMAPS, RSE::CANVAS_ITEM_TEXTURE_REPEAT_DISABLED);
	RID shader_rd = reflections_shader.version_get_shader(reflections_version, 0);
	RD::Uniform u_tlas(RD::UNIFORM_TYPE_ACCELERATION_STRUCTURE, 0, tlas);
	RD::Uniform u_depth(RD::UNIFORM_TYPE_SAMPLER_WITH_TEXTURE, 1, Vector<RID>({ nearest, p_depth_texture }));
	RD::Uniform u_normal(RD::UNIFORM_TYPE_SAMPLER_WITH_TEXTURE, 2, Vector<RID>({ nearest, p_normal_roughness }));
	RD::Uniform u_last(RD::UNIFORM_TYPE_SAMPLER_WITH_TEXTURE, 3, Vector<RID>({ mipmapped, p_last_frame }));
	RD::Uniform u_out(RD::UNIFORM_TYPE_IMAGE, 4, p_output);
	RD::Uniform u_data(RD::UNIFORM_TYPE_UNIFORM_BUFFER, 5, reflections_ubo);

	RD::ComputeListID cl = rd->compute_list_begin();
	rd->compute_list_bind_compute_pipeline(cl, reflections_pipeline);
	rd->compute_list_bind_uniform_set(cl, uniform_set_cache->get_cache(shader_rd, 0, u_tlas, u_depth, u_normal, u_last, u_out, u_data), 0);
	rd->compute_list_dispatch_threads(cl, tf.width, tf.height, 1);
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
