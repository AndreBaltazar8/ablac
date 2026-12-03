#include <metal_stdlib>
using namespace metal;

static inline float4 abla_load4_f32_device(device float* p, unsigned long n, long i) {
    const unsigned long u = (unsigned long)i;
    if (i >= 0 && u + 3UL < n) return float4(*(device packed_float4*)(p + u));
    return float4(u < n ? p[u] : 0.0f, u + 1UL < n ? p[u + 1UL] : 0.0f, u + 2UL < n ? p[u + 2UL] : 0.0f, u + 3UL < n ? p[u + 3UL] : 0.0f);
}

static inline void abla_store4_f32_device(device float* p, unsigned long n, long i, float4 v) {
    const unsigned long u = (unsigned long)i;
    if (i >= 0 && u + 3UL < n && ((unsigned long)(p + u) & 15UL) == 0UL) {
        *(device float4*)(p + u) = v;
        return;
    }
    if (u < n) p[u] = v.x;
    if (u + 1UL < n) p[u + 1UL] = v.y;
    if (u + 2UL < n) p[u + 2UL] = v.z;
    if (u + 3UL < n) p[u + 3UL] = v.w;
}

#ifdef ABLA_MSL_CHECK
#define ABLA_THREADGROUP static threadgroup
#define ABLA_TG0
#else
#define ABLA_THREADGROUP threadgroup
#define ABLA_TG0 [[threadgroup(0)]]
#endif

static inline void abla_store4_f32_threadgroup(threadgroup float* p, unsigned long n, long i, float4 v) {
    const unsigned long u = (unsigned long)i;
    if (i >= 0 && u + 3UL < n && ((unsigned long)(p + u) & 15UL) == 0UL) {
        *(threadgroup float4*)(p + u) = v;
        return;
    }
    if (u < n) p[u] = v.x;
    if (u + 1UL < n) p[u + 1UL] = v.y;
    if (u + 2UL < n) p[u + 2UL] = v.z;
    if (u + 3UL < n) p[u + 3UL] = v.w;
}

struct stores4_args {
    device float* x;
    unsigned long x_count;
    device float* out;
    unsigned long out_count;
    long n;
    long offset;
};

struct stores4Aligned_args {
    device float* x;
    unsigned long x_count;
    device float* out;
    unsigned long out_count;
    long n;
};

struct stores4Shared_args {
    device float* x;
    unsigned long x_count;
    device float* out;
    unsigned long out_count;
    long offset;
};

static inline float4 abla_k_stores4Mix(float4 a_v) {
    const float v2 = a_v.x;
    const float v6 = (v2 * 0x1.0000000000000p+1f);
    const float v9 = a_v.y;
    const float v13 = (v9 + 0x1.0000000000000p+0f);
    const float v16 = a_v.z;
    const float v20 = a_v.w;
    const float v21 = (v16 - v20);
    const float v24 = a_v.w;
    const float4 v25 = float4(v6, v13, v21, v24);
    return v25;
}

kernel void stores4(constant stores4_args& args [[buffer(0)]], uint abla_gtid [[thread_position_in_grid]]) {
    long l4 = 0;
    long l5 = 0;
    l4 = ((long)abla_gtid);
    l5 = 0;
    const bool v4 = (l4 < args.n);
    if (v4) {
        const long v8 = (l4 * 4L);
        const long v10 = ((long)((unsigned long)(v8) + (unsigned long)(args.offset)));
        const long v14 = (l4 * 4L);
        const float4 v15 = abla_load4_f32_device(args.x, args.x_count, v14);
        const float4 v16 = abla_k_stores4Mix(v15);
        abla_store4_f32_device(args.out, args.out_count, v10, v16);
    } else {
        l5 = 0;
    }
    return;
}

kernel void stores4Aligned(constant stores4Aligned_args& args [[buffer(0)]], uint abla_gtid [[thread_position_in_grid]]) {
    long l3 = 0;
    long l4 = 0;
    bool l5 = false;
    int abla_exit = 0;
    l3 = ((long)abla_gtid);
    l4 = 0;
    l5 = false;
    const bool v4 = (l3 < args.n);
    if (v4) {
        const long v7 = (l3 * 4L);
        const long v9 = (v7 + 3L);
        const bool v12 = (v9 < ((long)(args.out_count)));
        if (v12) {
            const long v16 = (l3 * 4L);
            const bool v18 = ((((unsigned long)(args.out + v16)) & ((unsigned long)(16) - 1UL)) == 0UL);
            l5 = v18;
            abla_exit = 1;
        }
    }
    if (abla_exit == 1) {
        abla_exit = 0;
    } else {
        l5 = false;
    }
    if (l5) {
        const long v24 = (l3 * 4L);
        const long v28 = (l3 * 4L);
        const float4 v29 = abla_load4_f32_device(args.x, args.x_count, v28);
        const float4 v30 = abla_k_stores4Mix(v29);
        *(device float4*)(args.out + v24) = v30;
    } else {
        l4 = 0;
    }
    return;
}

kernel void stores4Shared(constant stores4Shared_args& args [[buffer(0)]], uint abla_gtid [[thread_position_in_grid]], uint abla_ltid [[thread_position_in_threadgroup]]) {
    ABLA_THREADGROUP float abla_tg0[130];
    long l4 = 0;
    long l5 = 0;
    long l6 = 0;
    l4 = ((long)abla_ltid);
    l5 = ((long)abla_gtid);
    const long v10 = ((long)((int)(l4) * (int)(4)));
    const long v12 = ((long)((unsigned long)(v10) + (unsigned long)(args.offset)));
    const long v16 = (l5 * 4L);
    const float4 v17 = abla_load4_f32_device(args.x, args.x_count, v16);
    abla_store4_f32_threadgroup(abla_tg0, 130UL, v12, v17);
    const long v21 = ((long)((int)(l4) * (int)(4)));
    const long v23 = ((long)((unsigned long)(v21) + (unsigned long)(args.offset)));
    l6 = v23;
    const float v29 = (((unsigned long)(l6) < 130UL) ? abla_tg0[l6] : 0.0f);
    const long v37 = ((long)((unsigned long)(l6) + 1UL));
    const float v38 = (((unsigned long)(v37) < 130UL) ? abla_tg0[v37] : 0.0f);
    const float v39 = (0x1.0000000000000p+1f * v38);
    const float v40 = (v29 + v39);
    const long v48 = ((long)((unsigned long)(l6) + 2UL));
    const float v49 = (((unsigned long)(v48) < 130UL) ? abla_tg0[v48] : 0.0f);
    const float v50 = (0x1.8000000000000p+1f * v49);
    const float v51 = (v40 + v50);
    const long v59 = ((long)((unsigned long)(l6) + 3UL));
    const float v60 = (((unsigned long)(v59) < 130UL) ? abla_tg0[v59] : 0.0f);
    const float v61 = (0x1.0000000000000p+2f * v60);
    const float v62 = (v51 + v61);
    if (((unsigned long)(l5) < args.out_count)) args.out[l5] = v62;
    return;
}

// abla-kernel stores4 ffii
// abla-kernel stores4Aligned ffi
// abla-kernel stores4Shared ffi
