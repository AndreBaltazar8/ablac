#include <metal_stdlib>
using namespace metal;

static inline float abla_f32_from_i64(long v) {
    if (v > -9007199254740992L && v < 9007199254740992L) return (float)v;
    return (float)((v >> 11) | ((v & 2047L) != 0 ? 1L : 0L)) * 2048.0f;
}

struct arrays4_args {
    device float* x;
    unsigned long x_count;
    device float* out;
    unsigned long out_count;
    long n;
};

static inline uint abla_k_f32ToBits(float a_value) {
    return ((uint)(((long)(as_type<int>(a_value)))));
}

static inline float abla_k_f32FromBits(uint a_value) {
    return as_type<float>(((int)(((long)(a_value)))));
}

kernel void arrays4(constant arrays4_args& args [[buffer(0)]], uint abla_gtid [[thread_position_in_grid]]) {
    long l3 = 0;
    long l4 = 0;
    long l5 = 0;
    long l8 = 0;
    long l11 = 0;
    long l14 = 0;
    long l15 = 0;
    long l16 = 0;
    long l17 = 0;
    float l18 = 0.0f;
    long l19 = 0;
    long l20 = 0;
    float abla_ka11[4];
    long abla_ka19[4];
    uint abla_ka27[2];
    l3 = ((long)abla_gtid);
    l4 = 0;
    const bool v4 = (l3 < args.n);
    if (v4) {
        l5 = 4;
        for (uint abla_z = 0u; abla_z < 4u; abla_z++) abla_ka11[abla_z] = 0.0f;
        l8 = 4;
        for (uint abla_z = 0u; abla_z < 4u; abla_z++) abla_ka19[abla_z] = 0L;
        l11 = 2;
        for (uint abla_z = 0u; abla_z < 2u; abla_z++) abla_ka27[abla_z] = 0u;
        l14 = 0;
        l14 = 0;
        #pragma unroll
        while (true) {
            const long v31 = l14;
            const bool v32 = (v31 < 4);
            if (!(v32)) {
                break;
            }
            l15 = v31;
            const long v39 = (l3 * 4L);
            const long v41 = ((long)((unsigned long)(v39) + (unsigned long)(l15)));
            const float v42 = (((unsigned long)(v41) < args.x_count) ? args.x[v41] : 0.0f);
            const float v46 = (v42 * 0x1.0000000000000p+1f);
            if (((unsigned long)(l15) < 4UL)) abla_ka11[l15] = v46;
            const long v51 = ((long)(3UL - (unsigned long)(l15)));
            const long v54 = ((long)((unsigned long)(l15) * (unsigned long)(l15)));
            const long v56 = ((long)((unsigned long)(v54) + (unsigned long)(l3)));
            if (((unsigned long)(v51) < 4UL)) abla_ka19[v51] = v56;
            const long v60 = ((long)((unsigned long)(l14) + 1UL));
            l14 = v60;
        }
        l16 = 0;
        l16 = 0;
        #pragma unroll
        while (true) {
            const long v64 = l16;
            const bool v65 = (v64 < 2);
            if (!(v65)) {
                break;
            }
            l17 = v64;
            const long v72 = ((long)((unsigned long)(l17) * 2UL));
            const long v74 = ((long)((unsigned long)(v72) + 1UL));
            const float v75 = (((unsigned long)(v74) < 4UL) ? abla_ka11[v74] : 0.0f);
            const uint v76 = abla_k_f32ToBits(v75);
            if (((unsigned long)(l17) < 2UL)) abla_ka27[l17] = v76;
            const long v80 = ((long)((unsigned long)(l16) + 1UL));
            l16 = v80;
        }
        const float v84 = (((unsigned long)(0) < 4UL) ? abla_ka11[0] : 0.0f);
        const float v88 = (((unsigned long)(3) < 4UL) ? abla_ka11[3] : 0.0f);
        const float v89 = (v84 + v88);
        l18 = v89;
        l19 = 0;
        l19 = 1;
        #pragma unroll(2)
        while (true) {
            const long v93 = l19;
            const bool v94 = (v93 < 3);
            if (!(v94)) {
                break;
            }
            l20 = v93;
            const float v100 = (((unsigned long)(1) < 4UL) ? abla_ka11[1] : 0.0f);
            const long v104 = (((unsigned long)(2) < 4UL) ? (long)(abla_ka19[2]) : 0L);
            const long v106 = ((7) == 0 ? 0 : ((7) == -1 ? 0 : (v104) % (7)));
            const float v108 = (v100 * abla_f32_from_i64(v106));
            const float v109 = (l18 + v108);
            l18 = v109;
            const long v113 = ((long)((unsigned long)(l19) + 1UL));
            l19 = v113;
        }
        const long v121 = (((unsigned long)(1) < 2UL) ? (long)(abla_ka27[1]) : 0L);
        const float v122 = abla_k_f32FromBits(((uint)(v121)));
        const float v123 = (l18 + v122);
        const long v127 = (((unsigned long)(0) < 4UL) ? (long)(abla_ka19[0]) : 0L);
        const float v129 = (v123 + abla_f32_from_i64(v127));
        const float v133 = (((unsigned long)(7) < 4UL) ? abla_ka11[7] : 0.0f);
        const float v134 = (v129 + v133);
        if (((unsigned long)(l3) < args.out_count)) args.out[l3] = v134;
    } else {
        l4 = 0;
    }
    return;
}

// abla-kernel arrays4 ffi
