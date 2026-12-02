#include <metal_stdlib>
using namespace metal;

static inline float4 abla_load4_f32_device(device float* p, unsigned long n, long i) {
    const unsigned long u = (unsigned long)i;
    if (i >= 0 && u + 3UL < n) return float4(*(device packed_float4*)(p + u));
    return float4(u < n ? p[u] : 0.0f, u + 1UL < n ? p[u + 1UL] : 0.0f, u + 2UL < n ? p[u + 2UL] : 0.0f, u + 3UL < n ? p[u + 3UL] : 0.0f);
}

static inline uint4 abla_load4_u32_device(device uint* p, unsigned long n, long i) {
    const unsigned long u = (unsigned long)i;
    if (i >= 0 && u + 3UL < n) return uint4(*(device packed_uint4*)(p + u));
    return uint4(u < n ? p[u] : 0u, u + 1UL < n ? p[u + 1UL] : 0u, u + 2UL < n ? p[u + 2UL] : 0u, u + 3UL < n ? p[u + 3UL] : 0u);
}

static inline uint2 abla_load2_u32_device(device uint* p, unsigned long n, long i) {
    const unsigned long u = (unsigned long)i;
    if (i >= 0 && u + 1UL < n) return uint2(*(device packed_uint2*)(p + u));
    return uint2(u < n ? p[u] : 0u, u + 1UL < n ? p[u + 1UL] : 0u);
}

static inline void abla_store4_u32_device(device uint* p, unsigned long n, long i, uint4 v) {
    const unsigned long u = (unsigned long)i;
    if (i >= 0 && u + 3UL < n) {
        *(device packed_uint4*)(p + u) = packed_uint4(v);
        return;
    }
    if (u < n) p[u] = v.x;
    if (u + 1UL < n) p[u + 1UL] = v.y;
    if (u + 2UL < n) p[u + 2UL] = v.z;
    if (u + 3UL < n) p[u + 3UL] = v.w;
}

static inline void abla_store2_u32_device(device uint* p, unsigned long n, long i, uint2 v) {
    const unsigned long u = (unsigned long)i;
    if (i >= 0 && u + 1UL < n) {
        *(device packed_uint2*)(p + u) = packed_uint2(v);
        return;
    }
    if (u < n) p[u] = v.x;
    if (u + 1UL < n) p[u + 1UL] = v.y;
}

static inline float abla_f32_from_i64(long v) {
    if (v > -9007199254740992L && v < 9007199254740992L) return (float)v;
    return (float)((v >> 11) | ((v & 2047L) != 0 ? 1L : 0L)) * 2048.0f;
}

struct quads_args {
    device float* x;
    unsigned long x_count;
    device uint* src;
    unsigned long src_count;
    device uint* dst;
    unsigned long dst_count;
    device uint* dst2;
    unsigned long dst2_count;
    device float* out;
    unsigned long out_count;
    long n;
    long k;
};

struct quadsAligned_args {
    device float* x;
    unsigned long x_count;
    device uint* src;
    unsigned long src_count;
    device uchar* bytes;
    unsigned long bytes_count;
    device uint* dst;
    unsigned long dst_count;
    device float* out;
    unsigned long out_count;
    long n;
};

static inline float4 abla_k_quadScaled(float4 a_a, float a_scale) {
    const float v2 = a_a.x;
    const float v5 = (v2 * a_scale);
    const float v8 = a_a.y;
    const float v11 = (v8 * a_scale);
    const float v14 = a_a.z;
    const float v17 = (v14 * a_scale);
    const float v20 = a_a.w;
    const float v23 = (v20 * a_scale);
    const float4 v24 = float4(v5, v11, v17, v23);
    return v24;
}

kernel void quads(constant quads_args& args [[buffer(0)]], uint abla_gtid [[thread_position_in_grid]]) {
    long l7 = 0;
    long l8 = 0;
    float4 l9 = float4(0);
    uint4 l10 = uint4(0);
    uint2 l11 = uint2(0);
    l7 = ((long)abla_gtid);
    l8 = 0;
    const bool v4 = (l7 < args.n);
    if (v4) {
        const float4 v13 = float4(0x0p+0f, 0x0p+0f, 0x0p+0f, 0x0p+0f);
        l9 = v13;
        const long v18 = (l7 * 4L);
        const long v20 = (v18 + 1L);
        const bool v22 = ((((unsigned long)(args.x + v20)) & ((unsigned long)(16) - 1UL)) == 0UL);
        if (v22) {
            const long v26 = (l7 * 4L);
            const long v28 = (v26 + 1L);
            const float4 v29 = abla_load4_f32_device(args.x, args.x_count, v28);
            l9 = v29;
        } else {
            const long v34 = (l7 * 4L);
            const float4 v35 = abla_load4_f32_device(args.x, args.x_count, v34);
            const float4 v38 = abla_k_quadScaled(v35, 0x1.0000000000000p-1f);
            l9 = v38;
        }
        const long v43 = (l7 * 4L);
        const long v45 = ((long)((unsigned long)(v43) + (unsigned long)(args.k)));
        const uint4 v46 = abla_load4_u32_device(args.src, args.src_count, v45);
        l10 = v46;
        const long v51 = (l7 * 2L);
        const long v53 = (v51 + 1L);
        const uint2 v54 = abla_load2_u32_device(args.src, args.src_count, v53);
        l11 = v54;
        const long v59 = (l7 * 4L);
        const uint v62 = l10.w;
        const uint v65 = l10.z;
        const uint v68 = l11.y;
        const uint v71 = l11[(int)((args.k) & 1L)];
        const uint4 v72 = uint4(v62, v65, v68, v71);
        abla_store4_u32_device(args.dst, args.dst_count, v59, v72);
        const long v77 = (l7 * 2L);
        const long v79 = (v77 + 1L);
        const uint v82 = l10.x;
        const uint v85 = l11.x;
        const uint2 v86 = uint2(v82, v85);
        abla_store2_u32_device(args.dst2, args.dst2_count, v79, v86);
        const float v92 = l9.x;
        const float v96 = l9.y;
        const float v97 = (v92 + v96);
        const float v101 = l9.z;
        const float v102 = (v97 + v101);
        const float v106 = l9[(int)((args.k) & 3L)];
        const float v107 = (v102 + v106);
        if (((unsigned long)(l7) < args.out_count)) args.out[l7] = v107;
    } else {
        l8 = 0;
    }
    return;
}

kernel void quadsAligned(constant quadsAligned_args& args [[buffer(0)]], uint abla_gtid [[thread_position_in_grid]]) {
    long l6 = 0;
    long l7 = 0;
    bool l8 = false;
    float4 l9 = float4(0);
    uint4 l10 = uint4(0);
    uint2 l11 = uint2(0);
    uint4 l12 = uint4(0);
    uint2 l13 = uint2(0);
    int abla_exit = 0;
    l6 = ((long)abla_gtid);
    l7 = 0;
    l8 = false;
    const bool v4 = (l6 < args.n);
    if (v4) {
        const long v7 = (l6 * 4L);
        const long v9 = (v7 + 3L);
        const bool v12 = (v9 < ((long)(args.x_count)));
        if (v12) {
            const long v16 = (l6 * 4L);
            const bool v18 = ((((unsigned long)(args.x + v16)) & ((unsigned long)(16) - 1UL)) == 0UL);
            if (v18) {
                const long v21 = (l6 * 4L);
                const long v23 = (v21 + 3L);
                const bool v26 = (v23 < ((long)(args.src_count)));
                if (v26) {
                    const long v30 = (l6 * 4L);
                    const bool v32 = ((((unsigned long)(args.src + v30)) & ((unsigned long)(16) - 1UL)) == 0UL);
                    if (v32) {
                        const long v35 = (l6 * 16L);
                        const long v37 = (v35 + 15L);
                        const bool v40 = (v37 < ((long)(args.bytes_count)));
                        if (v40) {
                            const long v44 = (l6 * 16L);
                            const bool v46 = ((((unsigned long)(args.bytes + v44)) & ((unsigned long)(16) - 1UL)) == 0UL);
                            l8 = v46;
                            abla_exit = 1;
                        }
                    }
                }
            }
        }
    }
    if (abla_exit == 1) {
        abla_exit = 0;
    } else {
        l8 = false;
    }
    if (l8) {
        const long v52 = (l6 * 4L);
        const float4 v53 = (*(device float4*)(args.x + v52));
        l9 = v53;
        const long v58 = (l6 * 4L);
        const uint4 v59 = (*(device uint4*)(args.src + v58));
        l10 = v59;
        const long v64 = (l6 * 4L);
        const long v66 = (v64 + 2L);
        const uint2 v67 = (*(device uint2*)(args.src + v66));
        l11 = v67;
        const long v72 = (l6 * 16L);
        const uint4 v73 = (*(device uint4*)(args.bytes + v72));
        l12 = v73;
        const long v78 = (l6 * 16L);
        const long v80 = (v78 + 8L);
        const uint2 v81 = (*(device uint2*)(args.bytes + v80));
        l13 = v81;
        const long v86 = (l6 * 4L);
        const uint v89 = l10.x;
        const uint v93 = l12.w;
        const long v95 = (((long)(v89)) ^ ((long)(v93)));
        const uint v99 = l11.y;
        const uint v102 = l13.x;
        const uint v105 = l12.y;
        const uint4 v106 = uint4(((uint)(v95)), v99, v102, v105);
        abla_store4_u32_device(args.dst, args.dst_count, v86, v106);
        const float v112 = l9.w;
        const long v117 = (l6 * 4L);
        const float v118 = args.x[v117];
        const float v119 = (v112 + v118);
        const long v124 = (l6 * 4L);
        const long v125 = ((long)(args.src[v124]));
        const float v127 = (v119 + abla_f32_from_i64(v125));
        if (((unsigned long)(l6) < args.out_count)) args.out[l6] = v127;
    } else {
        l7 = 0;
    }
    return;
}

// abla-kernel quads fwwwfii
// abla-kernel quadsAligned fwrwfi
