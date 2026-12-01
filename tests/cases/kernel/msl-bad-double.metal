// A seeded bad MSL program for the stub metal_stdlib (tools/test-kernels.sh): a double, which Metal does not have, so
// the stub check must fail on it.
#include <metal_stdlib>
using namespace metal;

kernel void wide(device float* x [[buffer(0)]], uint abla_gtid [[thread_position_in_grid]]) {
    const double v = x[abla_gtid];
    x[abla_gtid] = (float)(v * 0.5);
}
