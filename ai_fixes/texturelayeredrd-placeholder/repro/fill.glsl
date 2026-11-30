#[compute]
#version 450
layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;
layout(rgba16f, set = 0, binding = 0) restrict writeonly uniform image2DArray target;
void main() {
	imageStore(target, ivec3(gl_GlobalInvocationID.xy, gl_GlobalInvocationID.z), vec4(0.78, 0.78, 0.78, 1.0));
}
