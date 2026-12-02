#include <metal_stdlib>
using namespace metal;

static inline float abla_f32_from_i64(long v) {
    if (v > -9007199254740992L && v < 9007199254740992L) return (float)v;
    return (float)((v >> 11) | ((v & 2047L) != 0 ? 1L : 0L)) * 2048.0f;
}

struct saxpy_args {
    device float* x;
    unsigned long x_count;
    device float* y;
    unsigned long y_count;
    float a;
    long n;
};

struct words_args {
    device uint* input;
    unsigned long input_count;
    device uint* output;
    unsigned long output_count;
    long shift;
};

struct pairs_args {
    device ushort* h;
    unsigned long h_count;
    device uchar* b;
    unsigned long b_count;
    device uint* out;
    unsigned long out_count;
};

struct pick_args {
    device float* xs_0;
    unsigned long xs_0_count;
    device float* xs_1;
    unsigned long xs_1_count;
    device float* out;
    unsigned long out_count;
    long k;
};

struct plane_args {
    device float* out;
    unsigned long out_count;
};

struct widths_args {
    device uint* out;
    unsigned long out_count;
    uint k;
    unsigned long wide;
    int small;
    uint last;
};

kernel void saxpy(constant saxpy_args& args [[buffer(0)]], uint abla_gtid [[thread_position_in_grid]]) {
    long l4 = 0;
    long l5 = 0;
    l4 = ((long)abla_gtid);
    l5 = 0;
    const bool v4 = (l4 < args.n);
    if (v4) {
        const float v11 = (((unsigned long)(l4) < args.x_count) ? args.x[l4] : 0.0f);
        const float v12 = (args.a * v11);
        const float v16 = (((unsigned long)(l4) < args.y_count) ? args.y[l4] : 0.0f);
        const float v17 = (v12 + v16);
        if (((unsigned long)(l4) < args.y_count)) args.y[l4] = v17;
    } else {
        l5 = 0;
    }
    return;
}

kernel void words(constant words_args& args [[buffer(0)]], uint abla_ltid [[thread_position_in_threadgroup]], uint abla_tgid [[threadgroup_position_in_grid]], uint abla_tgsz [[threads_per_threadgroup]]) {
    long l3 = 0;
    const long v3 = (((long)abla_tgid) * ((long)abla_tgsz));
    const long v4 = (((long)abla_ltid) + v3);
    l3 = v4;
    const long v10 = (((unsigned long)(l3) < args.input_count) ? (long)(args.input[l3]) : 0L);
    const long v12 = (((args.shift) < 0 || (args.shift) >= 64) ? 0 : (long)((((unsigned long)(v10))) << (args.shift)));
    if (((unsigned long)(l3) < args.output_count)) args.output[l3] = ((uint)(v12));
    return;
}

kernel void pairs(constant pairs_args& args [[buffer(0)]], uint abla_gtid [[thread_position_in_grid]]) {
    long l3 = 0;
    l3 = ((long)abla_gtid);
    const long v6 = (((unsigned long)(l3) < args.h_count) ? (long)(args.h[l3]) : 0L);
    const long v9 = (((unsigned long)(l3) < args.b_count) ? (long)(args.b[l3]) : 0L);
    const long v10 = ((long)((int)(v6) + (int)(v9)));
    if (((unsigned long)(l3) < args.out_count)) args.out[l3] = ((uint)(v10));
    return;
}

[[max_total_threads_per_threadgroup(256)]]
kernel void pick(constant pick_args& args [[buffer(0)]], uint abla_gtid [[thread_position_in_grid]]) {
    device float* abla_kb12 = (device float*)0;
    unsigned long abla_kb12_count = 0UL;
    long l3 = 0;
    l3 = ((long)abla_gtid);
    const float v8 = (((unsigned long)(l3) < args.xs_0_count) ? args.xs_0[l3] : 0.0f);
    abla_kb12 = ((args.k) == 0 ? args.xs_0 : ((args.k) == 1 ? args.xs_1 : (device float*)0));
    abla_kb12_count = ((args.k) == 0 ? args.xs_0_count : ((args.k) == 1 ? args.xs_1_count : 0UL));
    const float v14 = (((unsigned long)(l3) < abla_kb12_count) ? abla_kb12[l3] : 0.0f);
    const float v15 = (v8 + v14);
    if (((unsigned long)(l3) < args.out_count)) args.out[l3] = v15;
    return;
}

kernel void plane(constant plane_args& args [[buffer(0)]], uint3 abla_tgid [[threadgroup_position_in_grid]]) {
    long l1 = 0;
    l1 = ((long)abla_tgid.y);
    const long v5 = (2L * l1);
    const long v7 = (v5 + ((long)abla_tgid.x));
    if (((unsigned long)(v7) < args.out_count)) args.out[v7] = abla_f32_from_i64(l1);
    return;
}

kernel void widths(constant widths_args& args [[buffer(0)]], uint abla_gtid [[thread_position_in_grid]]) {
    long l5 = 0;
    unsigned long l6 = 0;
    long l7 = 0;
    long l8 = 0;
    l5 = ((long)abla_gtid);
    const unsigned long v6 = (args.wide + ((unsigned long)(l5)));
    l6 = v6;
    const long v11 = (8L * l5);
    const unsigned long v15 = (((((unsigned long)(32))) >= 64) ? 0 : (l6) >> (((unsigned long)(32))));
    if (((unsigned long)(v11) < args.out_count)) args.out[v11] = ((uint)(((long)(v15))));
    const long v21 = (8L * l5);
    const long v23 = (v21 + 1L);
    const unsigned long v28 = (l6 & ((unsigned long)(4294967295)));
    if (((unsigned long)(v23) < args.out_count)) args.out[v23] = ((uint)(((long)(v28))));
    const long v34 = (8L * l5);
    const long v36 = (v34 + 2L);
    const unsigned long v40 = (((((unsigned long)(63))) >= 64) ? 0 : (l6) >> (((unsigned long)(63))));
    if (((unsigned long)(v36) < args.out_count)) args.out[v36] = ((uint)(((long)(v40))));
    const long v46 = (8L * l5);
    const long v48 = (v46 + 3L);
    const unsigned long v53 = ((((unsigned long)(1000000007))) == 0 ? 0 : (l6) / (((unsigned long)(1000000007))));
    if (((unsigned long)(v48) < args.out_count)) args.out[v48] = ((uint)(((long)(v53))));
    const long v59 = (8L * l5);
    const long v61 = (v59 + 4L);
    l7 = 0;
    const long v65 = (l5 + 1L);
    const bool v69 = (l6 > ((unsigned long)(v65)));
    if (v69) {
        l7 = 1;
    } else {
        l7 = 0;
    }
    if (((unsigned long)(v61) < args.out_count)) args.out[v61] = ((uint)(l7));
    const long v77 = (8L * l5);
    const long v79 = (v77 + 5L);
    const int v84 = (((((int)(3))) < 0 || (((int)(3))) >= 32) ? 0 : (args.small) >> (((int)(3))));
    if (((unsigned long)(v79) < args.out_count)) args.out[v79] = ((uint)(((long)(v84))));
    const long v90 = (8L * l5);
    const long v92 = (v90 + 6L);
    l8 = 0;
    const bool v96 = (args.small < ((int)(0)));
    if (v96) {
        l8 = ((long)(args.last));
    } else {
        l8 = 0;
    }
    if (((unsigned long)(v92) < args.out_count)) args.out[v92] = ((uint)(l8));
    const long v105 = (8L * l5);
    const long v107 = (v105 + 7L);
    const long v111 = ((long)((unsigned long)(((long)(args.small))) * (unsigned long)(l5)));
    const long v114 = ((long)((unsigned long)(v111) + (unsigned long)(((long)(args.k)))));
    if (((unsigned long)(v107) < args.out_count)) args.out[v107] = ((uint)(v114));
    return;
}

// abla-kernel saxpy ffxi
// abla-kernel words wwi
// abla-kernel pairs hrw
// abla-kernel pick fffi
// abla-kernel plane f
// abla-kernel widths w?i??
// abla-kernel-bounds pick 256
