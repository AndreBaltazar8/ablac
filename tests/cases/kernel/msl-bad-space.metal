// A seeded bad MSL program for the stub metal_stdlib (tools/test-kernels.sh): device memory passed where a helper takes
// threadgroup memory, which Metal rejects (the address spaces differ), so the stub check must fail on it.
#include <metal_stdlib>
using namespace metal;

static inline float abla_k_first(threadgroup float* p) {
    return p[0];
}

kernel void wrongSpace(device float* x [[buffer(0)]], uint abla_gtid [[thread_position_in_grid]]) {
    x[abla_gtid] = abla_k_first(x);
}
