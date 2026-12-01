#include <metal_stdlib>
using namespace metal;

static inline float abla_f32_from_i64(long v) {
    if (v > -9007199254740992L && v < 9007199254740992L) return (float)v;
    return (float)((v >> 11) | ((v & 2047L) != 0 ? 1L : 0L)) * 2048.0f;
}

struct scaleBy3_args {
    device float* x;
    unsigned long x_count;
    device float* y;
    unsigned long y_count;
    long n;
};

struct scaleBy__abla_const_3_args {
    device float* x;
    unsigned long x_count;
    device float* y;
    unsigned long y_count;
    long n;
};

static inline void abla_k_scaleBy__abla_const_3(device float* a_x, unsigned long a_x_count, device float* a_y, unsigned long a_y_count, long a_n, uint abla_gtid) {
    long l3 = 0;
    long l4 = 0;
    l3 = ((long)abla_gtid);
    l4 = 0;
    const bool v4 = (l3 < a_n);
    if (v4) {
        const float v9 = (((unsigned long)(l3) < a_x_count) ? a_x[l3] : 0.0f);
        const float v13 = (v9 * abla_f32_from_i64(3));
        if (((unsigned long)(l3) < a_y_count)) a_y[l3] = v13;
    } else {
        l4 = 0;
    }
    return;
}

kernel void scaleBy3(constant scaleBy3_args& args [[buffer(0)]], uint abla_gtid [[thread_position_in_grid]]) {
    abla_k_scaleBy__abla_const_3(args.x, args.x_count, args.y, args.y_count, args.n, abla_gtid);
    return;
}

[[max_total_threads_per_threadgroup(64)]]
kernel void scaleBy__abla_const_3(constant scaleBy__abla_const_3_args& args [[buffer(0)]], uint abla_gtid [[thread_position_in_grid]]) {
    long l3 = 0;
    long l4 = 0;
    l3 = ((long)abla_gtid);
    l4 = 0;
    const bool v4 = (l3 < args.n);
    if (v4) {
        const float v9 = (((unsigned long)(l3) < args.x_count) ? args.x[l3] : 0.0f);
        const float v13 = (v9 * abla_f32_from_i64(3));
        if (((unsigned long)(l3) < args.y_count)) args.y[l3] = v13;
    } else {
        l4 = 0;
    }
    return;
}

// abla-kernel scaleBy3 ffi
// abla-kernel scaleBy__abla_const_3 ffi
// abla-kernel-bounds scaleBy__abla_const_3 64
