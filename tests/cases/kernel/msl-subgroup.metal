#include <metal_stdlib>
using namespace metal;

static inline float abla_shuffle_idx_f32(float v, long d, uint lane) {
    const uint k = (uint)d & 31u;
    const ushort from = (ushort)(k);
    const float other = simd_shuffle(v, from);
    return other;
}

static inline float abla_shuffle_xor_f32(float v, long d, uint lane) {
    const uint k = (uint)d & 31u;
    const ushort from = (ushort)(lane ^ k);
    const float other = simd_shuffle(v, from);
    return other;
}

static inline float abla_shuffle_up_f32(float v, long d, uint lane) {
    const uint k = (uint)d & 31u;
    const ushort from = (ushort)((lane - k) & 31u);
    const float other = simd_shuffle(v, from);
    return (k <= lane) ? other : v;
}

static inline float abla_shuffle_down_f32(float v, long d, uint lane) {
    const uint k = (uint)d & 31u;
    const ushort from = (ushort)((lane + k) & 31u);
    const float other = simd_shuffle(v, from);
    return (lane + k < 32u) ? other : v;
}

static inline long abla_join64(uint low, uint high) {
    return as_type<long>(((unsigned long)high << 32) | (unsigned long)low);
}

static inline long abla_shuffle_up_i64(long v, long d, uint lane) {
    const uint k = (uint)d & 31u;
    const ushort from = (ushort)((lane - k) & 31u);
    const long other = abla_join64(simd_shuffle((uint)v, from), simd_shuffle((uint)((unsigned long)v >> 32), from));
    return (k <= lane) ? other : v;
}

static inline long abla_shuffle_xor_i64(long v, long d, uint lane) {
    const uint k = (uint)d & 31u;
    const ushort from = (ushort)(lane ^ k);
    const long other = abla_join64(simd_shuffle((uint)v, from), simd_shuffle((uint)((unsigned long)v >> 32), from));
    return other;
}

static inline long abla_shuffle_down_i64(long v, long d, uint lane) {
    const uint k = (uint)d & 31u;
    const ushort from = (ushort)((lane + k) & 31u);
    const long other = abla_join64(simd_shuffle((uint)v, from), simd_shuffle((uint)((unsigned long)v >> 32), from));
    return (lane + k < 32u) ? other : v;
}

static inline long abla_ctz(long value) {
    const uint low = (uint)value;
    const uint high = (uint)((unsigned long)value >> 32);
    if (low != 0u) return (long)ctz(low);
    return high != 0u ? 32L + (long)ctz(high) : 64L;
}

struct reduce_args {
    device float* x;
    unsigned long x_count;
    device float* out;
    unsigned long out_count;
    device uint* lanes;
    unsigned long lanes_count;
};

struct shuffles_args {
    device float* x;
    unsigned long x_count;
    device uint* words;
    unsigned long words_count;
    device float* out;
    unsigned long out_count;
    device uint* wide;
    unsigned long wide_count;
    long d;
};

struct distances_args {
    device float* x;
    unsigned long x_count;
    device uint* words;
    unsigned long words_count;
    device float* out;
    unsigned long out_count;
    device uint* wide;
    unsigned long wide_count;
    long d;
};

struct votes_args {
    device float* x;
    unsigned long x_count;
    device uint* out;
    unsigned long out_count;
};

kernel void reduce(constant reduce_args& args [[buffer(0)]], uint abla_gtid [[thread_position_in_grid]], uint abla_lane [[thread_index_in_simdgroup]], uint abla_simdsz [[threads_per_simdgroup]]) {
    long l3 = 0;
    float l4 = 0.0f;
    float l5 = 0.0f;
    float l6 = 0.0f;
    long l7 = 0;
    l3 = ((long)abla_gtid);
    const float v4 = (((unsigned long)(l3) < args.x_count) ? args.x[l3] : 0.0f);
    l4 = v4;
    const float v7 = simd_sum(l4);
    l5 = v7;
    const float v10 = simd_max(l4);
    l6 = v10;
    l7 = ((long)abla_lane);
    const bool v16 = (l7 == 0);
    if (v16) {
        const long v20 = ((((long)abla_simdsz)) == 0 ? 0 : ((((long)abla_simdsz)) == -1 ? ((long)(0UL - (unsigned long)(l3))) : (l3) / (((long)abla_simdsz))));
        const float v24 = (l5 + l6);
        if (((unsigned long)(v20) < args.out_count)) args.out[v20] = v24;
    }
    if (((unsigned long)(l3) < args.lanes_count)) args.lanes[l3] = ((uint)(l7));
    return;
}

kernel void shuffles(constant shuffles_args& args [[buffer(0)]], uint abla_gtid [[thread_position_in_grid]], uint abla_lane [[thread_index_in_simdgroup]]) {
    long l5 = 0;
    float l6 = 0.0f;
    long l7 = 0;
    float l8 = 0.0f;
    float l9 = 0.0f;
    long l10 = 0;
    l5 = ((long)abla_gtid);
    const float v4 = (((unsigned long)(l5) < args.x_count) ? args.x[l5] : 0.0f);
    l6 = v4;
    const long v8 = (((unsigned long)(l5) < args.words_count) ? (long)(args.words[l5]) : 0L);
    const long v11 = (((40) < 0 || (40) >= 64) ? 0 : (long)((((unsigned long)(l5))) << (40)));
    const long v12 = (v8 | v11);
    l7 = v12;
    const float v16 = simd_shuffle(l6, 3);
    const float v20 = simd_shuffle_xor(l6, 16);
    const float v21 = (v16 + v20);
    const float v25 = simd_shuffle_up(l6, 1);
    const float v26 = (v21 + v25);
    const float v30 = simd_shuffle_down(l6, 2);
    const float v31 = (v26 + v30);
    l8 = v31;
    const float v35 = abla_shuffle_idx_f32(l6, args.d, abla_lane);
    const float v39 = abla_shuffle_xor_f32(l6, args.d, abla_lane);
    const float v40 = (v35 + v39);
    const float v44 = abla_shuffle_up_f32(l6, args.d, abla_lane);
    const float v45 = (v40 + v44);
    const float v49 = abla_shuffle_down_f32(l6, args.d, abla_lane);
    const float v50 = (v45 + v49);
    l9 = v50;
    const float v57 = (l8 + l9);
    if (((unsigned long)(l5) < args.out_count)) args.out[l5] = v57;
    const long v61 = abla_join64(simd_shuffle((uint)(l7), 0), simd_shuffle((uint)((unsigned long)(l7) >> 32), 0));
    const long v64 = abla_join64(simd_shuffle_xor((uint)(l7), 1), simd_shuffle_xor((uint)((unsigned long)(l7) >> 32), 1));
    const long v65 = (v61 ^ v64);
    const long v68 = abla_shuffle_up_i64(l7, args.d, abla_lane);
    const long v69 = (v65 ^ v68);
    const long v72 = abla_join64(simd_shuffle_down((uint)(l7), 4), simd_shuffle_down((uint)((unsigned long)(l7) >> 32), 4));
    const long v73 = (v69 ^ v72);
    l10 = v73;
    const long v78 = (2L * l5);
    if (((unsigned long)(v78) < args.wide_count)) args.wide[v78] = ((uint)(l10));
    const long v84 = (2L * l5);
    const long v86 = (v84 + 1L);
    const long v89 = (((40) < 0 || (40) >= 64) ? 0 : (l10) >> (40));
    if (((unsigned long)(v86) < args.wide_count)) args.wide[v86] = ((uint)(v89));
    return;
}

kernel void distances(constant distances_args& args [[buffer(0)]], uint abla_gtid [[thread_position_in_grid]], uint abla_lane [[thread_index_in_simdgroup]]) {
    long l5 = 0;
    float l6 = 0.0f;
    long l7 = 0;
    long l8 = 0;
    l5 = ((long)abla_gtid);
    const float v4 = (((unsigned long)(l5) < args.x_count) ? args.x[l5] : 0.0f);
    l6 = v4;
    const long v8 = (((unsigned long)(l5) < args.words_count) ? (long)(args.words[l5]) : 0L);
    const long v11 = (((40) < 0 || (40) >= 64) ? 0 : (long)((((unsigned long)(l5))) << (40)));
    const long v12 = (v8 | v11);
    l7 = v12;
    const long v16 = (16L * l5);
    l8 = v16;
    const float v22 = simd_shuffle(l6, 0);
    if (((unsigned long)(l8) < args.out_count)) args.out[l8] = v22;
    const long v27 = (l8 + 1L);
    const float v30 = simd_shuffle(l6, 8);
    if (((unsigned long)(v27) < args.out_count)) args.out[v27] = v30;
    const long v35 = (l8 + 2L);
    const float v38 = abla_shuffle_idx_f32(l6, -1, abla_lane);
    if (((unsigned long)(v35) < args.out_count)) args.out[v35] = v38;
    const long v43 = (l8 + 3L);
    const float v46 = abla_shuffle_idx_f32(l6, args.d, abla_lane);
    if (((unsigned long)(v43) < args.out_count)) args.out[v43] = v46;
    const long v51 = (l8 + 4L);
    const float v54 = simd_shuffle_xor(l6, 0);
    if (((unsigned long)(v51) < args.out_count)) args.out[v51] = v54;
    const long v59 = (l8 + 5L);
    const float v62 = simd_shuffle_xor(l6, 8);
    if (((unsigned long)(v59) < args.out_count)) args.out[v59] = v62;
    const long v67 = (l8 + 6L);
    const float v70 = abla_shuffle_xor_f32(l6, -3, abla_lane);
    if (((unsigned long)(v67) < args.out_count)) args.out[v67] = v70;
    const long v75 = (l8 + 7L);
    const float v78 = abla_shuffle_xor_f32(l6, args.d, abla_lane);
    if (((unsigned long)(v75) < args.out_count)) args.out[v75] = v78;
    const long v83 = (l8 + 8L);
    const float v86 = simd_shuffle_up(l6, 0);
    if (((unsigned long)(v83) < args.out_count)) args.out[v83] = v86;
    const long v91 = (l8 + 9L);
    const float v94 = simd_shuffle_up(l6, 8);
    if (((unsigned long)(v91) < args.out_count)) args.out[v91] = v94;
    const long v99 = (l8 + 10L);
    const float v102 = abla_shuffle_up_f32(l6, -31, abla_lane);
    if (((unsigned long)(v99) < args.out_count)) args.out[v99] = v102;
    const long v107 = (l8 + 11L);
    const float v110 = abla_shuffle_up_f32(l6, args.d, abla_lane);
    if (((unsigned long)(v107) < args.out_count)) args.out[v107] = v110;
    const long v115 = (l8 + 12L);
    const float v118 = simd_shuffle_down(l6, 0);
    if (((unsigned long)(v115) < args.out_count)) args.out[v115] = v118;
    const long v123 = (l8 + 13L);
    const float v126 = simd_shuffle_down(l6, 8);
    if (((unsigned long)(v123) < args.out_count)) args.out[v123] = v126;
    const long v131 = (l8 + 14L);
    const float v134 = abla_shuffle_down_f32(l6, -30, abla_lane);
    if (((unsigned long)(v131) < args.out_count)) args.out[v131] = v134;
    const long v139 = (l8 + 15L);
    const float v142 = abla_shuffle_down_f32(l6, args.d, abla_lane);
    if (((unsigned long)(v139) < args.out_count)) args.out[v139] = v142;
    const long v147 = (4L * l5);
    const long v150 = abla_join64(simd_shuffle((uint)(l7), 8), simd_shuffle((uint)((unsigned long)(l7) >> 32), 8));
    const long v152 = (((40) < 0 || (40) >= 64) ? 0 : (v150) >> (40));
    if (((unsigned long)(v147) < args.wide_count)) args.wide[v147] = ((uint)(v152));
    const long v157 = (4L * l5);
    const long v159 = (v157 + 1L);
    const long v162 = abla_shuffle_xor_i64(l7, -1, abla_lane);
    const long v164 = (((40) < 0 || (40) >= 64) ? 0 : (v162) >> (40));
    if (((unsigned long)(v159) < args.wide_count)) args.wide[v159] = ((uint)(v164));
    const long v169 = (4L * l5);
    const long v171 = (v169 + 2L);
    const long v174 = abla_join64(simd_shuffle_up((uint)(l7), 1), simd_shuffle_up((uint)((unsigned long)(l7) >> 32), 1));
    const long v176 = (((40) < 0 || (40) >= 64) ? 0 : (v174) >> (40));
    if (((unsigned long)(v171) < args.wide_count)) args.wide[v171] = ((uint)(v176));
    const long v181 = (4L * l5);
    const long v183 = (v181 + 3L);
    const long v186 = abla_shuffle_down_i64(l7, args.d, abla_lane);
    const long v188 = (((40) < 0 || (40) >= 64) ? 0 : (v186) >> (40));
    if (((unsigned long)(v183) < args.wide_count)) args.wide[v183] = ((uint)(v188));
    return;
}

kernel void votes(constant votes_args& args [[buffer(0)]], uint abla_gtid [[thread_position_in_grid]]) {
    long l2 = 0;
    bool l3 = false;
    long l4 = 0;
    long l5 = 0;
    bool l7 = false;
    l2 = ((long)abla_gtid);
    const float v4 = (((unsigned long)(l2) < args.x_count) ? args.x[l2] : 0.0f);
    const bool v9 = (v4 > 0x0p+0f);
    l3 = v9;
    const long v12 = ((long)((unsigned long)simd_ballot(l3) & 0xffffffffUL));
    l4 = v12;
    const long v15 = abla_ctz(l4);
    l5 = v15;
    simdgroup_barrier(mem_flags::mem_threadgroup);
    l7 = false;
    const bool v19 = simd_any(l3);
    if (v19) {
        const bool v21 = simd_all(l3);
        const bool v22 = (!(v21));
        l7 = v22;
    } else {
        l7 = false;
    }
    if (l7) {
        if (((unsigned long)(l2) < args.out_count)) args.out[l2] = ((uint)(l5));
    } else {
        if (((unsigned long)(l2) < args.out_count)) args.out[l2] = ((uint)(l4));
    }
    return;
}

// abla-kernel reduce ffw
// abla-kernel shuffles fwfwi
// abla-kernel distances fwfwi
// abla-kernel votes fw
