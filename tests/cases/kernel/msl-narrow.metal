#include <metal_stdlib>
using namespace metal;

static inline long abla_load_u32_device(device uchar* p, unsigned long n, long i) {
    const unsigned long u = (unsigned long)i;
    return (long)((u < n ? (uint)p[u] : 0u) | ((u + 1UL < n ? (uint)p[u + 1UL] : 0u) << 8) | ((u + 2UL < n ? (uint)p[u + 2UL] : 0u) << 16) | ((u + 3UL < n ? (uint)p[u + 3UL] : 0u) << 24));
}

static inline long abla_load_u16_device(device uchar* p, unsigned long n, long i) {
    const unsigned long u = (unsigned long)i;
    return (long)((u < n ? (uint)p[u] : 0u) | ((u + 1UL < n ? (uint)p[u + 1UL] : 0u) << 8));
}

struct narrow_args {
    device uchar* bytes;
    unsigned long bytes_count;
    device ushort* halves;
    unsigned long halves_count;
    device uint* out;
    unsigned long out_count;
    long n;
};

struct narrowAligned_args {
    device uchar* bytes;
    unsigned long bytes_count;
    device ushort* halves;
    unsigned long halves_count;
    device uint* out;
    unsigned long out_count;
    long n;
};

static inline long abla_k_extension_KernelU8Buffer_loadS8(device uchar* a_this, unsigned long a_this_count, long a_index) {
    const long v2 = (((unsigned long)(a_index) < a_this_count) ? (long)(a_this[a_index]) : 0L);
    const long v4 = (v2 ^ 128);
    const long v6 = ((long)((int)(v4) - (int)(128)));
    return v6;
}

kernel void narrow(constant narrow_args& args [[buffer(0)]], uint abla_gtid [[thread_position_in_grid]]) {
    long l4 = 0;
    long l5 = 0;
    long l6 = 0;
    long l7 = 0;
    long l8 = 0;
    l4 = ((long)abla_gtid);
    l5 = 0;
    const bool v4 = (l4 < args.n);
    if (v4) {
        const long v8 = (l4 * 3L);
        const long v10 = (v8 + 1L);
        const long v11 = abla_load_u32_device(args.bytes, args.bytes_count, v10);
        const long v15 = (l4 * 3L);
        const long v16 = abla_load_u16_device(args.bytes, args.bytes_count, v15);
        const long v17 = (v11 ^ v16);
        l6 = v17;
        l7 = 0;
        l8 = 0;
        while (true) {
            const bool v25 = (l8 < 4);
            if (!(v25)) {
                break;
            }
            const long v30 = (l4 * 4L);
            const long v32 = ((long)((unsigned long)(v30) + (unsigned long)(l8)));
            const long v33 = abla_k_extension_KernelU8Buffer_loadS8(args.bytes, args.bytes_count, v32);
            const long v36 = ((long)((unsigned long)(l8) + 1UL));
            const long v37 = ((long)((unsigned long)(v33) * (unsigned long)(v36)));
            const long v38 = ((long)((unsigned long)(l7) + (unsigned long)(v37)));
            l7 = v38;
            const long v42 = ((long)((unsigned long)(l8) + 1UL));
            l8 = v42;
        }
        const long v49 = (((unsigned long)(l4) < args.bytes_count) ? (long)(args.bytes[l4]) : 0L);
        const long v53 = (l4 + 1L);
        const long v54 = (((unsigned long)(v53) < args.halves_count) ? (long)(args.halves[v53]) : 0L);
        const long v55 = ((long)((int)(v49) + (int)(v54)));
        if (((unsigned long)(l4) < args.halves_count)) args.halves[l4] = ((ushort)(v55));
        const long v61 = ((long)((unsigned long)(l6) + (unsigned long)(l7)));
        if (((unsigned long)(l4) < args.out_count)) args.out[l4] = ((uint)(v61));
    } else {
        l5 = 0;
    }
    return;
}

kernel void narrowAligned(constant narrowAligned_args& args [[buffer(0)]], uint abla_gtid [[thread_position_in_grid]]) {
    long l4 = 0;
    long l5 = 0;
    bool l6 = false;
    long l7 = 0;
    long l8 = 0;
    int abla_exit = 0;
    l4 = ((long)abla_gtid);
    l5 = 0;
    l6 = false;
    const bool v4 = (l4 < args.n);
    if (v4) {
        const long v7 = (l4 * 8L);
        const long v9 = (v7 + 7L);
        const bool v12 = (v9 < ((long)(args.bytes_count)));
        if (v12) {
            const long v16 = (l4 * 8L);
            const bool v18 = ((((unsigned long)(args.bytes + v16)) & ((unsigned long)(8) - 1UL)) == 0UL);
            if (v18) {
                const bool v22 = (l4 < ((long)(args.halves_count)));
                l6 = v22;
                abla_exit = 1;
            }
        }
    }
    if (abla_exit == 1) {
        abla_exit = 0;
    } else {
        l6 = false;
    }
    if (l6) {
        const long v28 = (l4 * 8L);
        const long v29 = ((long)(*(device uint*)(args.bytes + v28)));
        l7 = v29;
        const long v34 = (l4 * 8L);
        const long v36 = (v34 + 4L);
        const long v37 = ((long)(*(device ushort*)(args.bytes + v36)));
        l8 = v37;
        const long v43 = (l7 + l8);
        const long v47 = (l4 * 8L);
        const long v49 = (v47 + 6L);
        const long v50 = ((long)(args.bytes[v49]));
        const long v51 = (v43 + v50);
        const long v54 = ((long)(args.halves[l4]));
        const long v55 = (v51 + v54);
        if (((unsigned long)(l4) < args.out_count)) args.out[l4] = ((uint)(v55));
    } else {
        l5 = 0;
    }
    return;
}

// abla-kernel narrow rhwi
// abla-kernel narrowAligned rhwi
