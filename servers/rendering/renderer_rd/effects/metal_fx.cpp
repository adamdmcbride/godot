/**************************************************************************/
/*  metal_fx.cpp                                                          */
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

#ifdef METAL_ENABLED

#include "metal_fx.h"

#include "drivers/metal/pixel_formats.h"
#include "drivers/metal/rendering_device_driver_metal3.h"
#include "servers/rendering/renderer_rd/storage_rd/render_scene_buffers_rd.h"

#include <MetalFX/MetalFX.hpp>

using namespace RendererRD;

#pragma mark - Spatial Scaler

MFXSpatialContext::~MFXSpatialContext() {
	if (scaler) {
		scaler->release();
	}
}

MFXSpatialEffect::MFXSpatialEffect() {
}

MFXSpatialEffect::~MFXSpatialEffect() {
}

void MFXSpatialEffect::callback(RDD *p_driver, RDD::CommandBufferID p_command_buffer, CallbackArgs *p_userdata) {
	MDCommandBufferBase *obj = (MDCommandBufferBase *)(p_command_buffer.id);
	obj->end();

	MTL::Texture *src_texture = reinterpret_cast<MTL::Texture *>(p_userdata->src.id);
	MTL::Texture *dst_texture = reinterpret_cast<MTL::Texture *>(p_userdata->dst.id);

	MTLFX::SpatialScalerBase *scaler = p_userdata->scaler;
	scaler->setFence(obj->external_pass_fence());
	scaler->setColorTexture(src_texture);
	scaler->setOutputTexture(dst_texture);
	MTLFX::SpatialScaler *s = static_cast<MTLFX::SpatialScaler *>(scaler);
	MTL3::MDCommandBuffer *cmd = (MTL3::MDCommandBuffer *)(p_command_buffer.id);
	s->encodeToCommandBuffer(cmd->get_command_buffer());
	obj->retain_resource(scaler);

	CallbackArgs::free(&p_userdata);
}

void MFXSpatialEffect::ensure_context(Ref<RenderSceneBuffersRD> p_render_buffers) {
	p_render_buffers->ensure_mfx(this);
}

void MFXSpatialEffect::process(Ref<RenderSceneBuffersRD> p_render_buffers, RID p_src, RID p_dst) {
	MFXSpatialContext *ctx = p_render_buffers->get_mfx_spatial_context();
	DEV_ASSERT(ctx); // this should have been done by the caller via ensure_context

	CallbackArgs *userdata = args_allocator.alloc(
			this,
			RDD::TextureID(RD::get_singleton()->get_driver_resource(RDC::DRIVER_RESOURCE_TEXTURE, p_src)),
			RDD::TextureID(RD::get_singleton()->get_driver_resource(RDC::DRIVER_RESOURCE_TEXTURE, p_dst)),
			*ctx);
	RD::CallbackResource res[2] = {
		{ .rid = p_src, .usage = RD::CALLBACK_RESOURCE_USAGE_TEXTURE_SAMPLE },
		{ .rid = p_dst, .usage = RD::CALLBACK_RESOURCE_USAGE_STORAGE_IMAGE_READ_WRITE }
	};
	RD::get_singleton()->driver_callback_add((RDD::DriverCallback)MFXSpatialEffect::callback, userdata, VectorView<RD::CallbackResource>(res, 2));
}

MFXSpatialContext *MFXSpatialEffect::create_context(CreateParams p_params) const {
	DEV_ASSERT(RD::get_singleton()->has_feature(RD::SUPPORTS_METALFX_SPATIAL));

	RenderingDeviceDriverMetal *rdd = (RenderingDeviceDriverMetal *)RD::get_singleton()->get_device_driver();
	PixelFormats &pf = rdd->get_pixel_formats();
	MTL::Device *dev = rdd->get_device();

	NS::SharedPtr<MTLFX::SpatialScalerDescriptor> desc = NS::TransferPtr(MTLFX::SpatialScalerDescriptor::alloc()->init());
	desc->setInputWidth((NS::UInteger)p_params.input_size.width);
	desc->setInputHeight((NS::UInteger)p_params.input_size.height);

	desc->setOutputWidth((NS::UInteger)p_params.output_size.width);
	desc->setOutputHeight((NS::UInteger)p_params.output_size.height);

	desc->setColorTextureFormat((MTL::PixelFormat)pf.getMTLPixelFormat(p_params.input_format));
	desc->setOutputTextureFormat((MTL::PixelFormat)pf.getMTLPixelFormat(p_params.output_format));
	desc->setColorProcessingMode(MTLFX::SpatialScalerColorProcessingModeLinear);

	MFXSpatialContext *context = memnew(MFXSpatialContext);
	context->scaler = desc->newSpatialScaler(dev);

	return context;
}

#ifdef METAL_MFXTEMPORAL_ENABLED

#pragma mark - Temporal Scaler

MFXTemporalContext::~MFXTemporalContext() {
	if (scaler) {
		scaler->release();
	}
}

MFXTemporalEffect::MFXTemporalEffect() {}
MFXTemporalEffect::~MFXTemporalEffect() {}

MFXTemporalContext *MFXTemporalEffect::create_context(CreateParams p_params) const {
	DEV_ASSERT(RD::get_singleton()->has_feature(RD::SUPPORTS_METALFX_TEMPORAL));

	RenderingDeviceDriverMetal *rdd = (RenderingDeviceDriverMetal *)RD::get_singleton()->get_device_driver();
	PixelFormats &pf = rdd->get_pixel_formats();
	MTL::Device *dev = rdd->get_device();

	NS::SharedPtr<MTLFX::TemporalScalerDescriptor> desc = NS::TransferPtr(MTLFX::TemporalScalerDescriptor::alloc()->init());
	desc->setInputWidth((NS::UInteger)p_params.input_size.width);
	desc->setInputHeight((NS::UInteger)p_params.input_size.height);

	desc->setOutputWidth((NS::UInteger)p_params.output_size.width);
	desc->setOutputHeight((NS::UInteger)p_params.output_size.height);

	desc->setColorTextureFormat((MTL::PixelFormat)pf.getMTLPixelFormat(p_params.input_format));
	desc->setDepthTextureFormat((MTL::PixelFormat)pf.getMTLPixelFormat(p_params.depth_format));
	desc->setMotionTextureFormat((MTL::PixelFormat)pf.getMTLPixelFormat(p_params.motion_format));
	desc->setAutoExposureEnabled(false);

	desc->setOutputTextureFormat((MTL::PixelFormat)pf.getMTLPixelFormat(p_params.output_format));

	MFXTemporalContext *context = memnew(MFXTemporalContext);
	context->scaler = desc->newTemporalScaler(dev);
	context->scaler->setMotionVectorScaleX(p_params.motion_vector_scale.x);
	context->scaler->setMotionVectorScaleY(p_params.motion_vector_scale.y);
	context->scaler->setDepthReversed(true); // Godot uses reverse Z per https://github.com/godotengine/godot/pull/88328

	return context;
}

void MFXTemporalEffect::process(RendererRD::MFXTemporalContext *p_ctx, RendererRD::MFXTemporalEffect::Params p_params) {
	CallbackArgs *userdata = args_allocator.alloc(
			this,
			RDD::TextureID(RD::get_singleton()->get_driver_resource(RDC::DRIVER_RESOURCE_TEXTURE, p_params.src)),
			RDD::TextureID(RD::get_singleton()->get_driver_resource(RDC::DRIVER_RESOURCE_TEXTURE, p_params.depth)),
			RDD::TextureID(RD::get_singleton()->get_driver_resource(RDC::DRIVER_RESOURCE_TEXTURE, p_params.motion)),
			p_params.exposure.is_valid() ? RDD::TextureID(RD::get_singleton()->get_driver_resource(RDC::DRIVER_RESOURCE_TEXTURE, p_params.exposure)) : RDD::TextureID(),
			p_params.jitter_offset,
			RDD::TextureID(RD::get_singleton()->get_driver_resource(RDC::DRIVER_RESOURCE_TEXTURE, p_params.dst)),
			*p_ctx,
			p_params.reset);
	RD::CallbackResource res[5] = {
		{ .rid = p_params.src, .usage = RD::CALLBACK_RESOURCE_USAGE_TEXTURE_SAMPLE },
		{ .rid = p_params.depth, .usage = RD::CALLBACK_RESOURCE_USAGE_TEXTURE_SAMPLE },
		{ .rid = p_params.motion, .usage = RD::CALLBACK_RESOURCE_USAGE_TEXTURE_SAMPLE },
		{ .rid = p_params.dst, .usage = RD::CALLBACK_RESOURCE_USAGE_STORAGE_IMAGE_READ_WRITE },
		{ .rid = p_params.exposure, .usage = RD::CALLBACK_RESOURCE_USAGE_TEXTURE_SAMPLE },
	};
	uint32_t res_count = p_params.exposure.is_valid() ? 5 : 4;
	RD::get_singleton()->driver_callback_add((RDD::DriverCallback)MFXTemporalEffect::callback, userdata, VectorView<RD::CallbackResource>(res, res_count));
}

void MFXTemporalEffect::callback(RDD *p_driver, RDD::CommandBufferID p_command_buffer, CallbackArgs *p_userdata) {
	MDCommandBufferBase *obj = (MDCommandBufferBase *)(p_command_buffer.id);
	obj->end();

	MTL::Texture *src_texture = reinterpret_cast<MTL::Texture *>(p_userdata->src.id);
	MTL::Texture *depth = reinterpret_cast<MTL::Texture *>(p_userdata->depth.id);
	MTL::Texture *motion = reinterpret_cast<MTL::Texture *>(p_userdata->motion.id);
	MTL::Texture *exposure = reinterpret_cast<MTL::Texture *>(p_userdata->exposure.id);

	MTL::Texture *dst_texture = reinterpret_cast<MTL::Texture *>(p_userdata->dst.id);

	MTLFX::TemporalScalerBase *scaler = p_userdata->scaler;
	scaler->setFence(obj->external_pass_fence());
	scaler->setReset(p_userdata->reset);
	scaler->setColorTexture(src_texture);
	scaler->setDepthTexture(depth);
	scaler->setMotionTexture(motion);
	scaler->setExposureTexture(exposure);
	scaler->setJitterOffsetX(p_userdata->jitter_offset.x);
	scaler->setJitterOffsetY(p_userdata->jitter_offset.y);
	scaler->setOutputTexture(dst_texture);
	MTLFX::TemporalScaler *s = static_cast<MTLFX::TemporalScaler *>(scaler);
	MTL3::MDCommandBuffer *cmd = (MTL3::MDCommandBuffer *)(p_command_buffer.id);
	s->encodeToCommandBuffer(cmd->get_command_buffer());
	obj->retain_resource(scaler);

	CallbackArgs::free(&p_userdata);
}

#pragma mark - Temporal Denoised Scaler

MFXDenoisedContext::~MFXDenoisedContext() {
	if (roughness_view) {
		roughness_view->release();
	}
	if (scaler) {
		scaler->release();
	}
}

MFXDenoisedEffect::MFXDenoisedEffect() {}
MFXDenoisedEffect::~MFXDenoisedEffect() {}

bool MFXDenoisedEffect::is_supported() {
	static int supported = -1;
	if (supported < 0) {
		supported = 0;
		if (RD::get_singleton()->has_feature(RD::SUPPORTS_METALFX_TEMPORAL)) {
			RenderingDeviceDriverMetal *rdd = (RenderingDeviceDriverMetal *)RD::get_singleton()->get_device_driver();
			if (__builtin_available(macOS 26.0, iOS 26.0, *)) {
				supported = MTLFX::TemporalDenoisedScalerDescriptor::supportsDevice(rdd->get_device()) ? 1 : 0;
			}
		}
	}
	return supported == 1;
}

MFXDenoisedContext *MFXDenoisedEffect::create_context(CreateParams p_params) const {
	RenderingDeviceDriverMetal *rdd = (RenderingDeviceDriverMetal *)RD::get_singleton()->get_device_driver();
	PixelFormats &pf = rdd->get_pixel_formats();
	MTL::Device *dev = rdd->get_device();

	NS::SharedPtr<MTLFX::TemporalDenoisedScalerDescriptor> desc = NS::TransferPtr(MTLFX::TemporalDenoisedScalerDescriptor::alloc()->init());
	desc->setInputWidth((NS::UInteger)p_params.input_size.width);
	desc->setInputHeight((NS::UInteger)p_params.input_size.height);
	desc->setOutputWidth((NS::UInteger)p_params.output_size.width);
	desc->setOutputHeight((NS::UInteger)p_params.output_size.height);

	desc->setColorTextureFormat((MTL::PixelFormat)pf.getMTLPixelFormat(p_params.input_format));
	desc->setDepthTextureFormat((MTL::PixelFormat)pf.getMTLPixelFormat(p_params.depth_format));
	desc->setMotionTextureFormat((MTL::PixelFormat)pf.getMTLPixelFormat(p_params.motion_format));
	desc->setDiffuseAlbedoTextureFormat((MTL::PixelFormat)pf.getMTLPixelFormat(p_params.diffuse_albedo_format));
	desc->setSpecularAlbedoTextureFormat((MTL::PixelFormat)pf.getMTLPixelFormat(p_params.specular_albedo_format));
	desc->setNormalTextureFormat((MTL::PixelFormat)pf.getMTLPixelFormat(p_params.normal_roughness_format));
	desc->setRoughnessTextureFormat((MTL::PixelFormat)pf.getMTLPixelFormat(p_params.normal_roughness_format));
	if (p_params.transparency_overlay) {
		desc->setTransparencyOverlayTextureEnabled(true);
		desc->setTransparencyOverlayTextureFormat((MTL::PixelFormat)pf.getMTLPixelFormat(p_params.transparency_overlay_format));
	}
	desc->setOutputTextureFormat((MTL::PixelFormat)pf.getMTLPixelFormat(p_params.output_format));
	desc->setAutoExposureEnabled(false);
	desc->setRequiresSynchronousInitialization(true);

	MTLFX::TemporalDenoisedScaler *scaler = desc->newTemporalDenoisedScaler(dev);
	ERR_FAIL_NULL_V_MSG(scaler, nullptr, vformat("MetalFX could not make a denoiser for %s -> %s.", p_params.input_size, p_params.output_size));

	MFXDenoisedContext *context = memnew(MFXDenoisedContext);
	context->scaler = scaler;
	scaler->setMotionVectorScaleX(p_params.motion_vector_scale.x);
	scaler->setMotionVectorScaleY(p_params.motion_vector_scale.y);
	scaler->setDepthReversed(true);
	return context;
}

void MFXDenoisedEffect::process(MFXDenoisedContext *p_ctx, Params p_params) {
	ERR_FAIL_NULL(p_ctx);
	RD *rd = RD::get_singleton();
	CallbackArgs *userdata = args_allocator.alloc();
	userdata->owner = this;
	userdata->ctx = p_ctx;
	userdata->src = RDD::TextureID(rd->get_driver_resource(RDC::DRIVER_RESOURCE_TEXTURE, p_params.src));
	userdata->depth = RDD::TextureID(rd->get_driver_resource(RDC::DRIVER_RESOURCE_TEXTURE, p_params.depth));
	userdata->motion = RDD::TextureID(rd->get_driver_resource(RDC::DRIVER_RESOURCE_TEXTURE, p_params.motion));
	userdata->diffuse_albedo = RDD::TextureID(rd->get_driver_resource(RDC::DRIVER_RESOURCE_TEXTURE, p_params.diffuse_albedo));
	userdata->specular_albedo = RDD::TextureID(rd->get_driver_resource(RDC::DRIVER_RESOURCE_TEXTURE, p_params.specular_albedo));
	userdata->normal_roughness = RDD::TextureID(rd->get_driver_resource(RDC::DRIVER_RESOURCE_TEXTURE, p_params.normal_roughness));
	userdata->transparency_overlay = p_params.transparency_overlay.is_valid() ? RDD::TextureID(rd->get_driver_resource(RDC::DRIVER_RESOURCE_TEXTURE, p_params.transparency_overlay)) : RDD::TextureID();
	userdata->dst = RDD::TextureID(rd->get_driver_resource(RDC::DRIVER_RESOURCE_TEXTURE, p_params.dst));
	userdata->jitter_offset = p_params.jitter_offset;
	userdata->world_to_view = p_params.world_to_view;
	userdata->view_to_clip = p_params.view_to_clip;
	userdata->reset = p_params.reset;

	RD::CallbackResource res[8] = {
		{ .rid = p_params.src, .usage = RD::CALLBACK_RESOURCE_USAGE_TEXTURE_SAMPLE },
		{ .rid = p_params.depth, .usage = RD::CALLBACK_RESOURCE_USAGE_TEXTURE_SAMPLE },
		{ .rid = p_params.motion, .usage = RD::CALLBACK_RESOURCE_USAGE_TEXTURE_SAMPLE },
		{ .rid = p_params.diffuse_albedo, .usage = RD::CALLBACK_RESOURCE_USAGE_TEXTURE_SAMPLE },
		{ .rid = p_params.specular_albedo, .usage = RD::CALLBACK_RESOURCE_USAGE_TEXTURE_SAMPLE },
		{ .rid = p_params.normal_roughness, .usage = RD::CALLBACK_RESOURCE_USAGE_TEXTURE_SAMPLE },
		{ .rid = p_params.dst, .usage = RD::CALLBACK_RESOURCE_USAGE_STORAGE_IMAGE_READ_WRITE },
		{ .rid = p_params.transparency_overlay, .usage = RD::CALLBACK_RESOURCE_USAGE_TEXTURE_SAMPLE },
	};
	rd->driver_callback_add((RDD::DriverCallback)MFXDenoisedEffect::callback, userdata, VectorView<RD::CallbackResource>(res, p_params.transparency_overlay.is_valid() ? 8 : 7));
}

static simd::float4x4 _mfx_matrix(const Projection &p_m) {
	simd::float4x4 m;
	for (int c = 0; c < 4; c++) {
		m.columns[c] = simd_make_float4((float)p_m.columns[c].x, (float)p_m.columns[c].y, (float)p_m.columns[c].z, (float)p_m.columns[c].w);
	}
	return m;
}

void MFXDenoisedEffect::callback(RDD *p_driver, RDD::CommandBufferID p_command_buffer, CallbackArgs *p_userdata) {
	MDCommandBufferBase *obj = (MDCommandBufferBase *)(p_command_buffer.id);
	obj->end();

	MFXDenoisedContext *ctx = p_userdata->ctx;
	MTL::Texture *normal = reinterpret_cast<MTL::Texture *>(p_userdata->normal_roughness.id);
	if (ctx->roughness_source != normal) {
		if (ctx->roughness_view) {
			ctx->roughness_view->release();
		}
		MTL::TextureSwizzleChannels alpha_in_red = { MTL::TextureSwizzleAlpha, MTL::TextureSwizzleZero, MTL::TextureSwizzleZero, MTL::TextureSwizzleOne };
		ctx->roughness_view = normal->newTextureView(normal->pixelFormat(), normal->textureType(), NS::Range(0, normal->mipmapLevelCount()), NS::Range(0, normal->arrayLength()), alpha_in_red);
		ctx->roughness_source = normal;
	}

	MTLFX::TemporalDenoisedScaler *scaler = ctx->scaler;
	scaler->setFence(obj->external_pass_fence());
	scaler->setShouldResetHistory(p_userdata->reset);
	scaler->setColorTexture(reinterpret_cast<MTL::Texture *>(p_userdata->src.id));
	scaler->setDepthTexture(reinterpret_cast<MTL::Texture *>(p_userdata->depth.id));
	scaler->setMotionTexture(reinterpret_cast<MTL::Texture *>(p_userdata->motion.id));
	scaler->setDiffuseAlbedoTexture(reinterpret_cast<MTL::Texture *>(p_userdata->diffuse_albedo.id));
	scaler->setSpecularAlbedoTexture(reinterpret_cast<MTL::Texture *>(p_userdata->specular_albedo.id));
	scaler->setNormalTexture(normal);
	scaler->setRoughnessTexture(ctx->roughness_view);
	if (p_userdata->transparency_overlay.id) {
		scaler->setTransparencyOverlayTexture(reinterpret_cast<MTL::Texture *>(p_userdata->transparency_overlay.id));
	}
	scaler->setJitterOffsetX(p_userdata->jitter_offset.x);
	scaler->setJitterOffsetY(p_userdata->jitter_offset.y);
	scaler->setWorldToViewMatrix(_mfx_matrix(p_userdata->world_to_view));
	scaler->setViewToClipMatrix(_mfx_matrix(p_userdata->view_to_clip));
	scaler->setOutputTexture(reinterpret_cast<MTL::Texture *>(p_userdata->dst.id));
	MTL3::MDCommandBuffer *cmd = (MTL3::MDCommandBuffer *)(p_command_buffer.id);
	scaler->encodeToCommandBuffer(cmd->get_command_buffer());
	obj->retain_resource(scaler);
	obj->retain_resource(ctx->roughness_view);

	CallbackArgs::free(&p_userdata);
}

#endif

#endif
