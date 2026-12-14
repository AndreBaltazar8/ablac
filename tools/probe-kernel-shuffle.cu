// CUDA C reference for subgroupOps in tests/cases/kernel-cuda/src/subgroups.ab.
// nvcc -arch=sm_89 tools/probe-kernel-shuffle.cu -o build/probe-shuffle
// Run build/probe-shuffle under the GPU lock. Hash each lane's two float bit
// patterns and integer broadcast in order, as kernel-cuda's main.ab does.
extern "C" __global__ void shuffles(unsigned *out) {
    int i = blockIdx.x * blockDim.x + threadIdx.x;
    float x = ((i * 7) % 13 - 6) * 0.5f;
    if (i % 97 == 3) x += 10;
    if (i % 211 == 7) x += 200;
    if (i == 0) x = -0.0f;
    unsigned id = (i * 7919 + 13) % 1000003;
    out[3*i] = __float_as_uint(__shfl_sync(0xffffffff, x, 0));
    out[3*i+1] = __float_as_uint(__shfl_sync(0xffffffff, x, (i + 5) % 32));
    out[3*i+2] = __shfl_sync(0xffffffff, id, 31);
}

#ifndef __CUDACC_RTC__
#include <cstdio>

int main() {
    unsigned words[3 * 1024], *device;
    if (cudaMalloc(&device, sizeof words) != cudaSuccess) return 1;
    shuffles<<<4, 256>>>(device);
    if (cudaMemcpy(words, device, sizeof words, cudaMemcpyDeviceToHost) != cudaSuccess) return 1;
    cudaFree(device);
    unsigned hash = 2166136261u;
    for (unsigned word : words)
        for (int k = 0; k < 32; k += 8)
            hash = (hash ^ ((word >> k) & 255)) * 16777619u;
    printf("%u\n", hash);
}
#endif
