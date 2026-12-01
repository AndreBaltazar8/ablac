#include <metal_stdlib>
using namespace metal;

#ifdef ABLA_MSL_CHECK
#define ABLA_THREADGROUP static threadgroup
#define ABLA_TG0
#else
#define ABLA_THREADGROUP threadgroup
#define ABLA_TG0 [[threadgroup(0)]]
#endif

static inline float abla_atomic_add_f32_threadgroup(threadgroup float* p, float v) {
    threadgroup atomic_uint* word = (threadgroup atomic_uint*)p;
    uint expected = atomic_load_explicit(word, memory_order_relaxed);
    while (!atomic_compare_exchange_weak_explicit(word, &expected, as_type<uint>(as_type<float>(expected) + v),
        memory_order_relaxed, memory_order_relaxed)) {
    }
    return as_type<float>(expected);
}

struct histogram_args {
    device uint* values;
    unsigned long values_count;
    device float* x;
    unsigned long x_count;
    device uint* bins;
    unsigned long bins_count;
    device float* sums;
    unsigned long sums_count;
    long n;
};

kernel void histogram(constant histogram_args& args [[buffer(0)]], uint abla_gtid [[thread_position_in_grid]], uint abla_ltid [[thread_position_in_threadgroup]]) {
    ABLA_THREADGROUP uint abla_tg0[16];
    ABLA_THREADGROUP float abla_tg1[16];
    long l7 = 0;
    long l8 = 0;
    long l9 = 0;
    long l10 = 0;
    float l11 = 0.0f;
    bool l12 = false;
    float l13 = 0.0f;
    l7 = ((long)abla_gtid);
    l8 = ((long)abla_ltid);
    const bool v12 = (l8 < 16);
    if (v12) {
        if (((unsigned long)(l8) < 16UL)) abla_tg0[l8] = ((uint)(0));
        if (((unsigned long)(l8) < 16UL)) abla_tg1[l8] = 0x0p+0f;
    }
    threadgroup_barrier(mem_flags::mem_threadgroup | mem_flags::mem_device);
    const bool v25 = (l7 < args.n);
    if (v25) {
        const long v28 = (((unsigned long)(l7) < args.values_count) ? (long)(args.values[l7]) : 0L);
        const long v30 = (v28 & 15);
        l9 = v30;
        const long v35 = (((unsigned long)(l9) < 16UL) ? (long)atomic_fetch_add_explicit((threadgroup atomic_uint*)&(abla_tg0)[l9], ((uint)(1)), memory_order_relaxed) : 0L);
        l10 = v35;
        const float v41 = (((unsigned long)(l7) < args.x_count) ? args.x[l7] : 0.0f);
        const float v42 = (((unsigned long)(l9) < 16UL) ? abla_atomic_add_f32_threadgroup(&(abla_tg1)[l9], v41) : 0.0f);
        l11 = v42;
        l12 = false;
        const bool v46 = (l10 > 1000);
        if (v46) {
            l12 = true;
        } else {
            const bool v52 = (l11 < 0x0p+0f);
            l12 = v52;
        }
        if (l12) {
            if (((unsigned long)(16) < args.bins_count)) args.bins[16] = ((uint)(l10));
        }
    }
    threadgroup_barrier(mem_flags::mem_threadgroup | mem_flags::mem_device);
    l13 = 0.0f;
    const bool v62 = (l8 < 16);
    if (v62) {
        const long v67 = (((unsigned long)(l8) < 16UL) ? (long)(abla_tg0[l8]) : 0L);
        const long v68 = (((unsigned long)(l8) < args.bins_count) ? (long)atomic_fetch_add_explicit((device atomic_uint*)&(args.bins)[l8], ((uint)(v67)), memory_order_relaxed) : 0L);
        const float v73 = (((unsigned long)(l8) < 16UL) ? abla_tg1[l8] : 0.0f);
        const float v74 = (((unsigned long)(l8) < args.sums_count) ? atomic_fetch_add_explicit((device atomic_float*)&(args.sums)[l8], v73, memory_order_relaxed) : 0.0f);
        l13 = v74;
    } else {
        l13 = ((float)(0));
    }
    return;
}

// abla-kernel histogram wfwfi
