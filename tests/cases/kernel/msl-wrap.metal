// hashOf(5, 8) = -7748436826898240915
#include <metal_stdlib>
using namespace metal;

struct hashes_args {
    device uint* out;
    unsigned long out_count;
    long n;
    long seed;
};

static inline long abla_k_hashOf(long a_seed, long a_count) {
    long l2 = 0;
    long l3 = 0;
    l2 = -3750763034362895579;
    l3 = 0;
    while (true) {
        const bool v6 = (l3 < a_count);
        if (!(v6)) {
            break;
        }
        const long v10 = ((long)((unsigned long)(a_seed) + (unsigned long)(l3)));
        const long v11 = (l2 ^ v10);
        const long v13 = ((long)((unsigned long)(v11) * 1099511628211UL));
        l2 = v13;
        const long v17 = ((long)((unsigned long)(l3) + 1UL));
        l3 = v17;
    }
    return l2;
}

static inline int abla_k_mix32(int a_a, int a_b) {
    const int v3 = ((int)((uint)(a_a) * (uint)(a_b)));
    const int v7 = ((int)((uint)(v3) + (uint)(((int)(7)))));
    return v7;
}

kernel void hashes(constant hashes_args& args [[buffer(0)]], uint abla_gtid [[thread_position_in_grid]], uint abla_ltid [[thread_position_in_threadgroup]], uint abla_lane [[thread_index_in_simdgroup]]) {
    long l3 = 0;
    long l4 = 0;
    long l5 = 0;
    long l6 = 0;
    long l7 = 0;
    long l8 = 0;
    l3 = ((long)abla_gtid);
    l4 = ((long)abla_ltid);
    l5 = ((long)abla_lane);
    const long v8 = ((long)((int)(l4) * (int)(4)));
    const long v10 = ((long)((int)(v8) + (int)(l5)));
    const long v12 = ((long)((int)(v10) - (int)(1)));
    l6 = v12;
    const long v16 = (l3 * 3L);
    l7 = v16;
    l8 = 0;
    const bool v20 = (l3 < args.n);
    if (v20) {
        const long v25 = ((long)((unsigned long)(args.seed) + (unsigned long)(l3)));
        const long v27 = abla_k_hashOf(v25, 8);
        const long v29 = ((long)((unsigned long)(v27) + (unsigned long)(l7)));
        const int v34 = abla_k_mix32(((int)(args.seed)), ((int)(l3)));
        const long v36 = ((long)((unsigned long)(v29) + (unsigned long)(((long)(v34)))));
        if (((unsigned long)(l6) < args.out_count)) args.out[l6] = ((uint)(v36));
    } else {
        l8 = 0;
    }
    return;
}

// abla-kernel hashes wii
