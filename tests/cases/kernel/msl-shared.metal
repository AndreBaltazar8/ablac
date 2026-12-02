#include <metal_stdlib>
using namespace metal;

#ifdef ABLA_MSL_CHECK
#define ABLA_THREADGROUP static threadgroup
#define ABLA_TG0
#else
#define ABLA_THREADGROUP threadgroup
#define ABLA_TG0 [[threadgroup(0)]]
#endif

static inline float abla_f32_from_i64(long v) {
    if (v > -9007199254740992L && v < 9007199254740992L) return (float)v;
    return (float)((v >> 11) | ((v & 2047L) != 0 ? 1L : 0L)) * 2048.0f;
}

struct sums_args {
    device float* x;
    unsigned long x_count;
    device float* partial;
    unsigned long partial_count;
    device float* out;
    unsigned long out_count;
    long n;
};

struct dynamic_args {
    device float* x;
    unsigned long x_count;
    device uint* out;
    unsigned long out_count;
};

struct sumGroups_args {
    device uint* partial;
    unsigned long partial_count;
    device uint* counter;
    unsigned long counter_count;
    device uint* total;
    unsigned long total_count;
    long groups;
};

static inline float abla_k_groupSum__tg2(device float* a_x, unsigned long a_x_count, long a_n, threadgroup float* a_partial, unsigned long a_partial_count, uint abla_ltid, uint abla_tgsz) {
    long l3 = 0;
    long l4 = 0;
    float l5 = 0.0f;
    long l6 = 0;
    float l7 = 0.0f;
    long l8 = 0;
    l3 = ((long)abla_ltid);
    l4 = ((long)abla_tgsz);
    l5 = 0x0p+0f;
    l6 = l3;
    while (true) {
        const bool v11 = (l6 < a_n);
        if (!(v11)) {
            break;
        }
        const float v16 = (((unsigned long)(l6) < a_x_count) ? a_x[l6] : 0.0f);
        const float v17 = (l5 + v16);
        l5 = v17;
        const long v21 = ((long)((unsigned long)(l6) + (unsigned long)(l4)));
        l6 = v21;
    }
    if (((unsigned long)(l3) < a_partial_count)) a_partial[l3] = l5;
    threadgroup_barrier(mem_flags::mem_threadgroup | mem_flags::mem_device);
    l7 = 0x0p+0f;
    l8 = 0;
    while (true) {
        const bool v36 = (l8 < l4);
        if (!(v36)) {
            break;
        }
        const float v41 = (((unsigned long)(l8) < a_partial_count) ? a_partial[l8] : 0.0f);
        const float v42 = (l7 + v41);
        l7 = v42;
        const long v46 = ((long)((unsigned long)(l8) + 1UL));
        l8 = v46;
    }
    threadgroup_barrier(mem_flags::mem_threadgroup | mem_flags::mem_device);
    return l7;
}

static inline float abla_k_groupSum(device float* a_x, unsigned long a_x_count, long a_n, device float* a_partial, unsigned long a_partial_count, uint abla_ltid, uint abla_tgsz) {
    long l3 = 0;
    long l4 = 0;
    float l5 = 0.0f;
    long l6 = 0;
    float l7 = 0.0f;
    long l8 = 0;
    l3 = ((long)abla_ltid);
    l4 = ((long)abla_tgsz);
    l5 = 0x0p+0f;
    l6 = l3;
    while (true) {
        const bool v11 = (l6 < a_n);
        if (!(v11)) {
            break;
        }
        const float v16 = (((unsigned long)(l6) < a_x_count) ? a_x[l6] : 0.0f);
        const float v17 = (l5 + v16);
        l5 = v17;
        const long v21 = ((long)((unsigned long)(l6) + (unsigned long)(l4)));
        l6 = v21;
    }
    if (((unsigned long)(l3) < a_partial_count)) a_partial[l3] = l5;
    threadgroup_barrier(mem_flags::mem_threadgroup | mem_flags::mem_device);
    l7 = 0x0p+0f;
    l8 = 0;
    while (true) {
        const bool v36 = (l8 < l4);
        if (!(v36)) {
            break;
        }
        const float v41 = (((unsigned long)(l8) < a_partial_count) ? a_partial[l8] : 0.0f);
        const float v42 = (l7 + v41);
        l7 = v42;
        const long v46 = ((long)((unsigned long)(l8) + 1UL));
        l8 = v46;
    }
    threadgroup_barrier(mem_flags::mem_threadgroup | mem_flags::mem_device);
    return l7;
}

static inline float abla_k_scratchSum(device float* a_x, unsigned long a_x_count, long a_n, uint abla_ltid, uint abla_tgsz, threadgroup float* abla_tg2) {
    const float v6 = abla_k_groupSum__tg2(a_x, a_x_count, a_n, abla_tg2, 256UL, abla_ltid, abla_tgsz);
    return v6;
}

kernel void sums(constant sums_args& args [[buffer(0)]], uint abla_ltid [[thread_position_in_threadgroup]], uint abla_tgid [[threadgroup_position_in_grid]], uint abla_tgsz [[threads_per_threadgroup]]) {
    ABLA_THREADGROUP float abla_tg0[256];
    ABLA_THREADGROUP uint abla_tg1[1];
    ABLA_THREADGROUP float abla_tg2[256];
    float l6 = 0.0f;
    float l7 = 0.0f;
    float l8 = 0.0f;
    long l9 = 0;
    const bool v8 = (((long)abla_ltid) == 0);
    if (v8) {
        if (((unsigned long)(0) < 1UL)) abla_tg1[0] = ((uint)(1));
    }
    const float v16 = abla_k_groupSum__tg2(args.x, args.x_count, args.n, abla_tg0, 256UL, abla_ltid, abla_tgsz);
    l6 = v16;
    const float v21 = abla_k_groupSum(args.x, args.x_count, args.n, args.partial, args.partial_count, abla_ltid, abla_tgsz);
    l7 = v21;
    const float v25 = abla_k_scratchSum(args.x, args.x_count, args.n, abla_ltid, abla_tgsz, abla_tg2);
    l8 = v25;
    l9 = 0;
    const bool v29 = (((long)abla_ltid) == 0);
    if (v29) {
        const float v35 = (l6 + l7);
        const float v38 = (v35 + l8);
        const long v42 = (((unsigned long)(0) < 1UL) ? (long)(abla_tg1[0]) : 0L);
        const float v44 = (v38 + abla_f32_from_i64(v42));
        if (((unsigned long)(((long)abla_tgid)) < args.out_count)) args.out[((long)abla_tgid)] = v44;
    } else {
        l9 = 0;
    }
    return;
}

kernel void dynamic(constant dynamic_args& args [[buffer(0)]], uint abla_gtid [[thread_position_in_grid]], uint abla_ltid [[thread_position_in_threadgroup]], threadgroup uchar* abla_dyn ABLA_TG0, constant uint& abla_dyn_bytes [[buffer(1)]]) {
    long l4 = 0;
    l4 = ((long)abla_ltid);
    const float v10 = (((unsigned long)(((long)abla_gtid)) < args.x_count) ? args.x[((long)abla_gtid)] : 0.0f);
    if (((unsigned long)(l4) < ((unsigned long)(abla_dyn_bytes >> 2)))) ((threadgroup float*)abla_dyn)[l4] = v10;
    threadgroup_barrier(mem_flags::mem_threadgroup | mem_flags::mem_device);
    const long v17 = (((unsigned long)(l4) < ((unsigned long)(abla_dyn_bytes >> 2))) ? (long)(((threadgroup uint*)abla_dyn)[l4]) : 0L);
    const long v20 = (v17 + ((long)(((unsigned long)(abla_dyn_bytes >> 2)))));
    if (((unsigned long)(((long)abla_gtid)) < args.out_count)) args.out[((long)abla_gtid)] = ((uint)(v20));
    return;
}

kernel void sumGroups(constant sumGroups_args& args [[buffer(0)]], uint abla_ltid [[thread_position_in_threadgroup]], uint abla_tgid [[threadgroup_position_in_grid]]) {
    long l4 = 0;
    long l5 = 0;
    long l6 = 0;
    long l7 = 0;
    long l8 = 0;
    const bool v2 = (((long)abla_ltid) != 0);
    if (v2) {
        return;
    }
    l4 = ((long)abla_tgid);
    const long v10 = (7L * l4);
    const long v12 = (v10 + 1L);
    const long v13 = (((unsigned long)(l4) < args.partial_count) ? (long)atomic_fetch_add_explicit((device atomic_uint*)&(args.partial)[l4], ((uint)(v12)), memory_order_relaxed) : 0L);
    atomic_thread_fence(mem_flags::mem_device, memory_order_seq_cst, thread_scope_device);
    const long v18 = (((unsigned long)(0) < args.counter_count) ? (long)atomic_fetch_add_explicit((device atomic_uint*)&(args.counter)[0], ((uint)(1)), memory_order_relaxed) : 0L);
    l5 = v18;
    l6 = 0;
    const long v23 = ((long)((unsigned long)(args.groups) - 1UL));
    const bool v24 = (l5 == v23);
    if (v24) {
        atomic_thread_fence(mem_flags::mem_device, memory_order_seq_cst, thread_scope_device);
        l7 = 0;
        l8 = 0;
        while (true) {
            const bool v32 = (l8 < args.groups);
            if (!(v32)) {
                break;
            }
            const long v37 = (((unsigned long)(l8) < args.partial_count) ? (long)atomic_fetch_add_explicit((device atomic_uint*)&(args.partial)[l8], ((uint)(0)), memory_order_relaxed) : 0L);
            const long v38 = ((long)((unsigned long)(l7) + (unsigned long)(v37)));
            l7 = v38;
            if (((unsigned long)(l8) < args.partial_count)) args.partial[l8] = ((uint)(0));
            const long v46 = ((long)((unsigned long)(l8) + 1UL));
            l8 = v46;
        }
        if (((unsigned long)(0) < args.total_count)) args.total[0] = ((uint)(l7));
        if (((unsigned long)(0) < args.counter_count)) args.counter[0] = ((uint)(0));
    } else {
        l6 = 0;
    }
    return;
}

// abla-kernel sums fffi
// abla-kernel dynamic fw
// abla-kernel sumGroups wwwi
