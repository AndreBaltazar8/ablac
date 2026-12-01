#include <metal_stdlib>
using namespace metal;

struct math_args {
    device float* x;
    unsigned long x_count;
    device float* out;
    unsigned long out_count;
    long n;
};

kernel void math(constant math_args& args [[buffer(0)]], uint abla_gtid [[thread_position_in_grid]]) {
    long l3 = 0;
    long l4 = 0;
    float l5 = 0.0f;
    float l6 = 0.0f;
    float l7 = 0.0f;
    l3 = ((long)abla_gtid);
    l4 = 0;
    const bool v4 = (l3 < args.n);
    if (v4) {
        const float v7 = (((unsigned long)(l3) < args.x_count) ? args.x[l3] : 0.0f);
        l5 = v7;
        const float v10 = precise::exp(l5);
        const float v13 = precise::tanh(l5);
        const float v14 = (v10 + v13);
        const float v17 = (1.0f / (1.0f + precise::exp(-(l5))));
        const float v18 = (v14 + v17);
        l6 = v18;
        const float v21 = precise::rsqrt(l5);
        const float v24 = precise::sqrt(l5);
        const float v25 = (v21 * v24);
        l7 = v25;
        const float v32 = fma(l6, l7, l5);
        if (((unsigned long)(l3) < args.out_count)) args.out[l3] = v32;
    } else {
        l4 = 0;
    }
    return;
}

// abla-kernel math ffi
