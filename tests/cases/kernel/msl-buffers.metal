#include <metal_stdlib>
using namespace metal;

struct gather_args {
    device float* x;
    unsigned long x_count;
    device float* out;
    unsigned long out_count;
    long n;
};

struct sizes_args {
    device float* f;
    unsigned long f_count;
    device uint* w;
    unsigned long w_count;
    device ushort* h;
    unsigned long h_count;
    device uchar* b;
    unsigned long b_count;
    device uint* out;
    unsigned long out_count;
};

struct fill_args {
    device uint* out;
    unsigned long out_count;
    long n;
};

struct pickSum_args {
    device uint* xs_0;
    unsigned long xs_0_count;
    device uint* xs_1;
    unsigned long xs_1_count;
    device uint* xs_2;
    unsigned long xs_2_count;
    device uint* out;
    unsigned long out_count;
    long k;
};

static inline float abla_k_totalOf(device float* a_x, unsigned long a_x_count, long a_n) {
    float l2 = 0.0f;
    long l3 = 0;
    l2 = 0x0p+0f;
    l3 = 0;
    while (true) {
        const bool v7 = (l3 < a_n);
        if (!(v7)) {
            break;
        }
        const float v12 = (((unsigned long)(l3) < a_x_count) ? a_x[l3] : 0.0f);
        const float v13 = (l2 + v12);
        l2 = v13;
        const long v17 = ((long)((unsigned long)(l3) + 1UL));
        l3 = v17;
    }
    return l2;
}

static inline float abla_k_clamp__f32_f32_f32(float a_x, float a_low, float a_high) {
    const bool v4 = (a_x < a_low);
    if (v4) {
        return a_low;
    }
    const bool v10 = (a_x > a_high);
    if (v10) {
        return a_high;
    }
    return a_x;
}

kernel void gather(constant gather_args& args [[buffer(0)]], uint abla_gtid [[thread_position_in_grid]]) {
    long l3 = 0;
    l3 = ((long)abla_gtid);
    const float v6 = abla_k_totalOf(args.x, args.x_count, args.n);
    const float v11 = abla_k_clamp__f32_f32_f32(v6, 0x0p+0f, 0x1.f400000000000p+9f);
    if (((unsigned long)(l3) < args.out_count)) args.out[l3] = v11;
    return;
}

kernel void sizes(constant sizes_args& args [[buffer(0)]], uint abla_gtid [[thread_position_in_grid]]) {
    long l5 = 0;
    l5 = ((long)abla_gtid);
    const long v8 = (((long)(args.f_count)) + ((long)(args.w_count)));
    const long v11 = (v8 + ((long)(args.h_count)));
    const long v14 = (v11 + ((long)(args.b_count)));
    if (((unsigned long)(l5) < args.out_count)) args.out[l5] = ((uint)(v14));
    return;
}

kernel void fill(constant fill_args& args [[buffer(0)]], uint abla_ltid [[thread_position_in_threadgroup]], uint abla_tgid [[threadgroup_position_in_grid]], uint abla_tgsz [[threads_per_threadgroup]]) {
    long l2 = 0;
    long l3 = 0;
    const long v3 = (((long)abla_tgid) * ((long)abla_tgsz));
    const long v4 = (((long)abla_ltid) + v3);
    l2 = v4;
    l3 = 0;
    const bool v8 = (l2 < args.n);
    if (v8) {
        const long v13 = (l2 * 3L);
        if (((unsigned long)(l2) < args.out_count)) args.out[l2] = ((uint)(v13));
    } else {
        l3 = 0;
    }
    return;
}

kernel void pickSum(constant pickSum_args& args [[buffer(0)]], uint abla_gtid [[thread_position_in_grid]]) {
    device uint* abla_kb11 = (device uint*)0;
    unsigned long abla_kb11_count = 0UL;
    long l3 = 0;
    l3 = ((long)abla_gtid);
    const long v8 = (((unsigned long)(l3) < args.xs_1_count) ? (long)(args.xs_1[l3]) : 0L);
    abla_kb11 = ((args.k) == 0 ? args.xs_0 : ((args.k) == 1 ? args.xs_1 : ((args.k) == 2 ? args.xs_2 : (device uint*)0)));
    abla_kb11_count = ((args.k) == 0 ? args.xs_0_count : ((args.k) == 1 ? args.xs_1_count : ((args.k) == 2 ? args.xs_2_count : 0UL)));
    const long v13 = (((unsigned long)(l3) < abla_kb11_count) ? (long)(abla_kb11[l3]) : 0L);
    const long v14 = (v8 + v13);
    if (((unsigned long)(l3) < args.out_count)) args.out[l3] = ((uint)(v14));
    return;
}

// abla-kernel gather ffi
// abla-kernel sizes fwhrw
// abla-kernel fill wi
// abla-kernel pickSum wwwwi
