#include <metal_stdlib>
using namespace metal;

#ifdef ABLA_MSL_CHECK
#define ABLA_THREADGROUP static threadgroup
#define ABLA_TG0
#else
#define ABLA_THREADGROUP threadgroup
#define ABLA_TG0 [[threadgroup(0)]]
#endif

struct selectInLoop_args {
    device uint* xs_0;
    unsigned long xs_0_count;
    device uint* xs_1;
    unsigned long xs_1_count;
    device uint* out;
    unsigned long out_count;
    long n;
};

struct selectSnapshot_args {
    device uint* bufs_0;
    unsigned long bufs_0_count;
    device uint* bufs_1;
    unsigned long bufs_1_count;
    long k0;
};

struct orderOfLoads_args {
    device uint* out;
    unsigned long out_count;
    long initial;
    long change;
};

struct orderOfCasts_args {
    device uint* out;
    unsigned long out_count;
    long initial;
    long change;
};

struct liveOutSum_args {
    device uint* out;
    unsigned long out_count;
    long n;
    long stop;
};

struct liveOutLoad_args {
    device uint* out;
    unsigned long out_count;
    long n;
    long stop;
};

struct namedFields_args {
    device uint* out;
    unsigned long out_count;
    long out_count_1;
    device uint* xs_0;
    unsigned long xs_0_count;
    device uint* xs_1;
    unsigned long xs_1_count;
    uint xs_1_count_1;
};

struct wideLiterals_args {
    device uint* out;
    unsigned long out_count;
    long k;
};

struct rangeEdges_args {
    device uint* out;
    unsigned long out_count;
    int p;
    uint w;
};

struct exitFlags_args {
    device uint* out;
    unsigned long out_count;
    long start;
    long n;
};

struct spaces_args {
    device uint* x;
    unsigned long x_count;
    device uint* out;
    unsigned long out_count;
};

static inline void abla_k_storeCount(device uint* a_out, unsigned long a_out_count, long a_out_count_1) {
    if (((unsigned long)(2) < a_out_count)) a_out[2] = ((uint)(a_out_count_1));
    return;
}

static inline long abla_k_pick__tg0_1(threadgroup uint* a_x, unsigned long a_x_count, long a_i) {
    const long v2 = (((unsigned long)(a_i) < a_x_count) ? (long)(a_x[a_i]) : 0L);
    const long v4 = (v2 + 1000L);
    return v4;
}

static inline long abla_k_pick__tg0(device uint* a_x, unsigned long a_x_count, long a_i) {
    const long v2 = (((unsigned long)(a_i) < a_x_count) ? (long)(a_x[a_i]) : 0L);
    const long v4 = (v2 + 2000L);
    return v4;
}

kernel void selectInLoop(constant selectInLoop_args& args [[buffer(0)]]) {
    device uint* abla_kb9 = (device uint*)0;
    unsigned long abla_kb9_count = 0UL;
    long l3 = 0;
    int abla_exit = 0;
    l3 = 0;
    while (true) {
        const bool v4 = (l3 < args.n);
        if (!(v4)) {
            abla_exit = 1;
            break;
        }
        const long v8 = ((2) == 0 ? 0 : ((2) == -1 ? 0 : (l3) % (2)));
        abla_kb9 = ((v8) == 0 ? args.xs_0 : ((v8) == 1 ? args.xs_1 : (device uint*)0));
        abla_kb9_count = ((v8) == 0 ? args.xs_0_count : ((v8) == 1 ? args.xs_1_count : 0UL));
        const long v13 = (((unsigned long)(l3) < abla_kb9_count) ? (long)(abla_kb9[l3]) : 0L);
        const bool v15 = (v13 > 500);
        if (v15) {
            break;
        }
        const long v30 = ((long)((unsigned long)(l3) + 1UL));
        l3 = v30;
    }
    if (abla_exit == 1) {
        abla_exit = 0;
    } else {
        const long v20 = ((long)(7UL + (unsigned long)(l3)));
        if (((unsigned long)(l3) < abla_kb9_count)) abla_kb9[l3] = ((uint)(v20));
        if (((unsigned long)(1) < args.out_count)) args.out[1] = ((uint)(((long)(abla_kb9_count))));
    }
    if (((unsigned long)(0) < args.out_count)) args.out[0] = ((uint)(l3));
    return;
}

kernel void selectSnapshot(constant selectSnapshot_args& args [[buffer(0)]]) {
    device uint* abla_kb4 = (device uint*)0;
    unsigned long abla_kb4_count = 0UL;
    long l2 = 0;
    l2 = args.k0;
    abla_kb4 = ((l2) == 0 ? args.bufs_0 : ((l2) == 1 ? args.bufs_1 : (device uint*)0));
    abla_kb4_count = ((l2) == 0 ? args.bufs_0_count : ((l2) == 1 ? args.bufs_1_count : 0UL));
    const long v8 = ((long)(1UL - (unsigned long)(l2)));
    l2 = v8;
    const long v14 = ((long)(5UL + (unsigned long)(l2)));
    if (((unsigned long)(0) < abla_kb4_count)) abla_kb4[0] = ((uint)(v14));
    if (((unsigned long)(1) < abla_kb4_count)) abla_kb4[1] = ((uint)(((long)(abla_kb4_count))));
    return;
}

kernel void orderOfLoads(constant orderOfLoads_args& args [[buffer(0)]]) {
    long l3 = 0;
    long l4 = 0;
    long l5 = 0;
    l3 = args.initial;
    const long v2 = l3;
    l4 = 0;
    const bool v5 = (args.change > 0);
    if (v5) {
        l3 = 9;
        l4 = l3;
    } else {
        l4 = l3;
    }
    const long v11 = ((long)((unsigned long)(v2) + (unsigned long)(l4)));
    l5 = v11;
    if (((unsigned long)(0) < args.out_count)) args.out[0] = ((uint)(l5));
    if (((unsigned long)(1) < args.out_count)) args.out[1] = ((uint)(l3));
    return;
}

kernel void orderOfCasts(constant orderOfCasts_args& args [[buffer(0)]]) {
    long l3 = 0;
    uint l4 = 0;
    uint l5 = 0;
    l3 = args.initial;
    const uint v4 = ((uint)(l3));
    l4 = 0;
    const bool v7 = (args.change > 0);
    if (v7) {
        l3 = 9;
        l4 = ((uint)(l3));
    } else {
        l4 = ((uint)(l3));
    }
    const uint v15 = (v4 + l4);
    l5 = v15;
    if (((unsigned long)(0) < args.out_count)) args.out[0] = ((uint)(((long)(l5))));
    if (((unsigned long)(1) < args.out_count)) args.out[1] = ((uint)(l3));
    return;
}

kernel void liveOutSum(constant liveOutSum_args& args [[buffer(0)]]) {
    long v8 = 0;
    long l3 = 0;
    long l4 = 0;
    int abla_exit = 0;
    l3 = 0;
    while (true) {
        const bool v4 = (l3 < args.n);
        if (!(v4)) {
            abla_exit = 1;
            break;
        }
        v8 = ((long)((unsigned long)(l3) + 1UL));
        l4 = 0;
        const bool v11 = (l3 == args.stop);
        if (v11) {
            break;
        }
        const long v15 = ((long)((unsigned long)(l3) + 1UL));
        l3 = v15;
    }
    if (abla_exit == 1) {
        abla_exit = 0;
    } else {
        l4 = 7;
        if (((unsigned long)(v8) < args.out_count)) args.out[v8] = ((uint)(l4));
    }
    return;
}

kernel void liveOutLoad(constant liveOutLoad_args& args [[buffer(0)]]) {
    long v6 = 0;
    long l3 = 0;
    long l4 = 0;
    int abla_exit = 0;
    l3 = 0;
    while (true) {
        const bool v4 = (l3 < args.n);
        if (!(v4)) {
            abla_exit = 1;
            break;
        }
        v6 = l3;
        l4 = 0;
        const bool v9 = (l3 == args.stop);
        if (v9) {
            break;
        }
        const long v17 = ((long)((unsigned long)(l3) + 1UL));
        l3 = v17;
    }
    if (abla_exit == 1) {
        abla_exit = 0;
    } else {
        const long v12 = ((long)((unsigned long)(l3) + 1UL));
        l3 = v12;
        l4 = 7;
        if (((unsigned long)(v6) < args.out_count)) args.out[v6] = ((uint)(l4));
    }
    return;
}

kernel void namedFields(constant namedFields_args& args [[buffer(0)]]) {
    if (((unsigned long)(0) < args.out_count)) args.out[0] = ((uint)(args.out_count_1));
    if (((unsigned long)(1) < args.out_count)) args.out[1] = ((uint)(((long)(args.out_count))));
    const long v12 = ((long)((unsigned long)(args.out_count_1) + 1UL));
    abla_k_storeCount(args.out, args.out_count, v12);
    const long v22 = (((long)(args.xs_1_count)) + ((long)(args.xs_1_count_1)));
    if (((unsigned long)(3) < args.out_count)) args.out[3] = ((uint)(v22));
    if (((unsigned long)(0) < args.xs_0_count)) args.xs_0[0] = ((uint)(((long)(args.xs_1_count_1))));
    return;
}

kernel void wideLiterals(constant wideLiterals_args& args [[buffer(0)]]) {
    long l2 = 0;
    const long v2 = (65536L * 65536L);
    l2 = v2;
    const long v8 = (((32) < 0 || (32) >= 64) ? 0 : (l2) >> (32));
    if (((unsigned long)(0) < args.out_count)) args.out[0] = ((uint)(v8));
    const long v14 = (2147483647L + 1L);
    const long v16 = (((31) < 0 || (31) >= 64) ? 0 : (v14) >> (31));
    if (((unsigned long)(1) < args.out_count)) args.out[1] = ((uint)(v16));
    const long v23 = ((long)((unsigned long)(args.k) + 40UL));
    const long v24 = (((v23) < 0 || (v23) >= 64) ? 0 : (4096L) >> (v23));
    if (((unsigned long)(2) < args.out_count)) args.out[2] = ((uint)(v24));
    const long v30 = (l2 * 3L);
    const long v32 = (v30 + 5L);
    const long v34 = (((32) < 0 || (32) >= 64) ? 0 : (v32) >> (32));
    if (((unsigned long)(3) < args.out_count)) args.out[3] = ((uint)(v34));
    return;
}

kernel void rangeEdges(constant rangeEdges_args& args [[buffer(0)]]) {
    const int v4 = ((int)(0u - (uint)(args.p)));
    const long v7 = (((long)(v4)) - 1L);
    const long v9 = (v7 + 0L);
    const long v11 = (((32) < 0 || (32) >= 64) ? 0 : (v9) >> (32));
    if (((unsigned long)(0) < args.out_count)) args.out[0] = ((uint)(v11));
    const uint v19 = (args.w & ((uint)(7)));
    const uint v21 = (-(v19));
    const long v24 = (((long)(v21)) + 1L);
    const long v26 = (((32) < 0 || (32) >= 64) ? 0 : (v24) >> (32));
    if (((unsigned long)(1) < args.out_count)) args.out[1] = ((uint)(v26));
    const int v32 = ((int)(0u - (uint)(args.p)));
    const int v36 = ((int)((uint)(v32) - (uint)(((int)(1)))));
    if (((unsigned long)(2) < args.out_count)) args.out[2] = ((uint)(((long)(v36))));
    const int v48 = (args.p & ((int)(7)));
    const int v49 = (((int)(-1)) - v48);
    const int v53 = (((((int)(40))) < 0 || (((int)(40))) >= 32) ? 0 : (v49) >> (((int)(40))));
    const long v56 = ((long)((int)(((long)(v53))) + (int)(2147483647)));
    const long v58 = (v56 + 1L);
    const long v60 = (((31) < 0 || (31) >= 64) ? 0 : (v58) >> (31));
    if (((unsigned long)(3) < args.out_count)) args.out[3] = ((uint)(v60));
    const int v71 = (args.p & ((int)(7)));
    const int v72 = (((int)(-1)) - v71);
    const int v76 = (((((int)(32))) < 0 || (((int)(32))) >= 32) ? 0 : (((uint)(v72))) >> (((int)(32))));
    const long v79 = ((long)((int)(((long)(v76))) + (int)(2147483647)));
    const long v81 = (v79 + 1L);
    const long v83 = (((31) < 0 || (31) >= 64) ? 0 : (v81) >> (31));
    if (((unsigned long)(4) < args.out_count)) args.out[4] = ((uint)(v83));
    const uint v92 = (((((uint)(31))) >= 32) ? 0 : (((uint)(3))) << (((uint)(31))));
    if (((unsigned long)(5) < args.out_count)) args.out[5] = ((uint)(((long)(v92))));
    return;
}

kernel void exitFlags(constant exitFlags_args& args [[buffer(0)]]) {
    long l3 = 0;
    long l4 = 0;
    int abla_exit = 0;
    l3 = args.start;
    while (true) {
        const bool v4 = (l3 < args.n);
        if (!(v4)) {
            abla_exit = 3;
            break;
        }
        const long v7 = ((long)((unsigned long)(l3) * 3UL));
        l4 = v7;
        const long v11 = ((4) == 0 ? 0 : ((4) == -1 ? 0 : (l3) % (4)));
        const bool v13 = (v11 == 1);
        if (v13) {
            abla_exit = 1;
            break;
        }
        const bool v20 = (v11 == 2);
        if (v20) {
            abla_exit = 2;
            break;
        }
        const bool v28 = (l3 > 5);
        if (v28) {
            break;
        }
        const long v38 = ((long)((unsigned long)(l3) + 1UL));
        l3 = v38;
    }
    if (abla_exit == 2) {
        abla_exit = 0;
    } else if (abla_exit == 0) {
        const long v33 = ((long)((unsigned long)(l4) + 1UL));
        if (((unsigned long)(2) < args.out_count)) args.out[2] = ((uint)(v33));
        abla_exit = 3;
    }
    if (abla_exit == 1) {
        abla_exit = 0;
    } else if (abla_exit == 0) {
        if (((unsigned long)(1) < args.out_count)) args.out[1] = ((uint)(l4));
        abla_exit = 3;
    }
    if (abla_exit == 3) {
        abla_exit = 0;
    } else {
        if (((unsigned long)(0) < args.out_count)) args.out[0] = ((uint)(l4));
    }
    if (((unsigned long)(3) < args.out_count)) args.out[3] = ((uint)(l3));
    return;
}

kernel void spaces(constant spaces_args& args [[buffer(0)]], uint abla_ltid [[thread_position_in_threadgroup]]) {
    ABLA_THREADGROUP uint abla_tg0[2];
    const bool v5 = (((long)abla_ltid) == 0);
    if (v5) {
        if (((unsigned long)(0) < 2UL)) abla_tg0[0] = ((uint)(5));
    }
    threadgroup_barrier(mem_flags::mem_threadgroup | mem_flags::mem_device);
    const long v15 = abla_k_pick__tg0_1(abla_tg0, 2UL, 0);
    if (((unsigned long)(0) < args.out_count)) args.out[0] = ((uint)(v15));
    const long v21 = abla_k_pick__tg0(args.x, args.x_count, 1);
    if (((unsigned long)(1) < args.out_count)) args.out[1] = ((uint)(v21));
    return;
}

// abla-kernel selectInLoop wwwi
// abla-kernel selectSnapshot wwi
// abla-kernel orderOfLoads wii
// abla-kernel orderOfCasts wii
// abla-kernel liveOutSum wii
// abla-kernel liveOutLoad wii
// abla-kernel namedFields wiww?
// abla-kernel wideLiterals wi
// abla-kernel rangeEdges w??
// abla-kernel exitFlags wii
// abla-kernel spaces ww
