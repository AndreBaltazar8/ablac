#include <metal_stdlib>
using namespace metal;

#ifdef ABLA_MSL_CHECK
#define ABLA_THREADGROUP static threadgroup
#define ABLA_TG0
#else
#define ABLA_THREADGROUP threadgroup
#define ABLA_TG0 [[threadgroup(0)]]
#endif

static inline bool abla_tile_inside(long index, long stride, unsigned long count) {
    const long n = (long)count;
    return stride >= 8L && stride <= n / 7L && index >= 0L && index <= n - 8L - 7L * stride;
}

struct tileGemmF16_args {
    device ushort* a;
    unsigned long a_count;
    device ushort* b;
    unsigned long b_count;
    device float* c;
    unsigned long c_count;
    long mode;
};

struct tileGemmBf16_args {
    device ushort* a;
    unsigned long a_count;
    device ushort* b;
    unsigned long b_count;
    device float* c;
    unsigned long c_count;
    long mode;
};

struct tileGemmF32_args {
    device float* a;
    unsigned long a_count;
    device float* b;
    unsigned long b_count;
    device float* c;
    unsigned long c_count;
    long mode;
};

struct tileEdges_args {
    device float* x;
    unsigned long x_count;
    device float* out;
    unsigned long out_count;
};

kernel void tileGemmF16(constant tileGemmF16_args& args [[buffer(0)]], uint abla_ltid [[thread_position_in_threadgroup]], uint abla_tgid [[threadgroup_position_in_grid]], uint abla_tgsz [[threads_per_threadgroup]]) {
    ABLA_THREADGROUP ushort abla_tg0[512];
    long l4 = 0;
    long l5 = 0;
    long l7 = 0;
    simdgroup_float8x8 l8 = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
    long l9 = 0;
    long l10 = 0;
    simdgroup_half8x8 l11 = make_filled_simdgroup_matrix<half, 8, 8>((half)(0.0f));
    simdgroup_half8x8 l12 = make_filled_simdgroup_matrix<half, 8, 8>((half)(0.0f));
    simdgroup_half8x8 l13 = make_filled_simdgroup_matrix<half, 8, 8>((half)(0.0f));
    simdgroup_half8x8 l14 = make_filled_simdgroup_matrix<half, 8, 8>((half)(0.0f));
    const long v2 = ((8) == 0 ? 0 : ((8) == -1 ? ((long)(0UL - (unsigned long)(((long)abla_tgid)))) : (((long)abla_tgid)) / (8)));
    const long v4 = (v2 * 8L);
    l4 = v4;
    const long v8 = ((8) == 0 ? 0 : ((8) == -1 ? 0 : (((long)abla_tgid)) % (8)));
    const long v10 = ((long)((int)(v8) * (int)(8)));
    l5 = v10;
    const long v17 = ((2) == 0 ? 0 : ((2) == -1 ? 0 : (args.mode) % (2)));
    const bool v19 = (v17 == 1);
    if (v19) {
        l7 = ((long)abla_ltid);
        while (true) {
            const bool v24 = (l7 < 512);
            if (!(v24)) {
                break;
            }
            const long v30 = (l4 * 64L);
            const long v32 = ((long)((unsigned long)(v30) + (unsigned long)(l7)));
            const long v33 = (((unsigned long)(v32) < args.a_count) ? (long)(args.a[v32]) : 0L);
            if (((unsigned long)(l7) < 512UL)) abla_tg0[l7] = ((ushort)(v33));
            const long v37 = ((long)((unsigned long)(l7) + (unsigned long)(((long)abla_tgsz))));
            l7 = v37;
        }
    }
    threadgroup_barrier(mem_flags::mem_threadgroup | mem_flags::mem_device);
    const simdgroup_float8x8 v43 = make_filled_simdgroup_matrix<float, 8, 8>(0x1.0000000000000p-2f);
    l8 = v43;
    l9 = 0;
    l9 = 0;
    while (true) {
        const long v47 = l9;
        const bool v48 = (v47 < 8);
        if (!(v48)) {
            break;
        }
        l10 = v47;
        l11 = make_filled_simdgroup_matrix<half, 8, 8>((half)(0.0f));
        const long v52 = ((2) == 0 ? 0 : ((2) == -1 ? 0 : (args.mode) % (2)));
        const bool v54 = (v52 == 1);
        if (v54) {
            const long v58 = ((long)((unsigned long)(l10) * 8UL));
            simdgroup_half8x8 v61 = make_filled_simdgroup_matrix<half, 8, 8>((half)(0.0f));
            if (abla_tile_inside(v58, 64, 512UL)) simdgroup_load(v61, ((threadgroup half*)(abla_tg0)) + (v58), (ulong)(64), ulong2(0), false);
            l11 = v61;
        } else {
            const long v65 = (l4 * 64L);
            const long v68 = ((long)((unsigned long)(l10) * 8UL));
            const long v69 = ((long)((unsigned long)(v65) + (unsigned long)(v68)));
            simdgroup_half8x8 v72 = make_filled_simdgroup_matrix<half, 8, 8>((half)(0.0f));
            if (abla_tile_inside(v69, 64, args.a_count)) simdgroup_load(v72, ((device half*)(args.a)) + (v69), (ulong)(64), ulong2(0), false);
            l11 = v72;
        }
        l12 = l11;
        l13 = make_filled_simdgroup_matrix<half, 8, 8>((half)(0.0f));
        const long v77 = ((2) == 0 ? 0 : ((2) == -1 ? ((long)(0UL - (unsigned long)(args.mode))) : (args.mode) / (2)));
        const bool v79 = (v77 == 1);
        if (v79) {
            const long v83 = ((long)((int)(l5) * (int)(64)));
            const long v86 = ((long)((unsigned long)(l10) * 8UL));
            const long v87 = ((long)((unsigned long)(v83) + (unsigned long)(v86)));
            simdgroup_half8x8 v90 = make_filled_simdgroup_matrix<half, 8, 8>((half)(0.0f));
            if (abla_tile_inside(v87, 64, args.b_count)) simdgroup_load(v90, ((device half*)(args.b)) + (v87), (ulong)(64), ulong2(0), true);
            l13 = v90;
        } else {
            const long v94 = ((long)((unsigned long)(l10) * 512UL));
            const long v96 = ((long)((unsigned long)(v94) + (unsigned long)(l5)));
            simdgroup_half8x8 v99 = make_filled_simdgroup_matrix<half, 8, 8>((half)(0.0f));
            if (abla_tile_inside(v96, 64, args.b_count)) simdgroup_load(v99, ((device half*)(args.b)) + (v96), (ulong)(64), ulong2(0), false);
            l13 = v99;
        }
        l14 = l13;
        simdgroup_float8x8 v105;
        simdgroup_multiply_accumulate(v105, l12, l14, l8);
        l8 = v105;
        const long v109 = ((long)((unsigned long)(l9) + 1UL));
        l9 = v109;
    }
    const long v114 = (l4 * 64L);
    const long v116 = (v114 + l5);
    if (abla_tile_inside(v116, 64, args.c_count)) simdgroup_store(l8, args.c + (v116), (ulong)(64));
    return;
}

kernel void tileGemmBf16(constant tileGemmBf16_args& args [[buffer(0)]], uint abla_ltid [[thread_position_in_threadgroup]], uint abla_tgid [[threadgroup_position_in_grid]], uint abla_tgsz [[threads_per_threadgroup]]) {
    ABLA_THREADGROUP ushort abla_tg1[512];
    long l4 = 0;
    long l5 = 0;
    long l7 = 0;
    simdgroup_float8x8 l8 = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
    long l9 = 0;
    long l10 = 0;
    simdgroup_bfloat8x8 l11 = make_filled_simdgroup_matrix<bfloat, 8, 8>((bfloat)(0.0f));
    simdgroup_bfloat8x8 l12 = make_filled_simdgroup_matrix<bfloat, 8, 8>((bfloat)(0.0f));
    simdgroup_bfloat8x8 l13 = make_filled_simdgroup_matrix<bfloat, 8, 8>((bfloat)(0.0f));
    simdgroup_bfloat8x8 l14 = make_filled_simdgroup_matrix<bfloat, 8, 8>((bfloat)(0.0f));
    const long v2 = ((8) == 0 ? 0 : ((8) == -1 ? ((long)(0UL - (unsigned long)(((long)abla_tgid)))) : (((long)abla_tgid)) / (8)));
    const long v4 = (v2 * 8L);
    l4 = v4;
    const long v8 = ((8) == 0 ? 0 : ((8) == -1 ? 0 : (((long)abla_tgid)) % (8)));
    const long v10 = ((long)((int)(v8) * (int)(8)));
    l5 = v10;
    const long v17 = ((2) == 0 ? 0 : ((2) == -1 ? 0 : (args.mode) % (2)));
    const bool v19 = (v17 == 1);
    if (v19) {
        l7 = ((long)abla_ltid);
        while (true) {
            const bool v24 = (l7 < 512);
            if (!(v24)) {
                break;
            }
            const long v30 = (l4 * 64L);
            const long v32 = ((long)((unsigned long)(v30) + (unsigned long)(l7)));
            const long v33 = (((unsigned long)(v32) < args.a_count) ? (long)(args.a[v32]) : 0L);
            if (((unsigned long)(l7) < 512UL)) abla_tg1[l7] = ((ushort)(v33));
            const long v37 = ((long)((unsigned long)(l7) + (unsigned long)(((long)abla_tgsz))));
            l7 = v37;
        }
    }
    threadgroup_barrier(mem_flags::mem_threadgroup | mem_flags::mem_device);
    const simdgroup_float8x8 v43 = make_filled_simdgroup_matrix<float, 8, 8>(0x1.0000000000000p-2f);
    l8 = v43;
    l9 = 0;
    l9 = 0;
    while (true) {
        const long v47 = l9;
        const bool v48 = (v47 < 8);
        if (!(v48)) {
            break;
        }
        l10 = v47;
        l11 = make_filled_simdgroup_matrix<bfloat, 8, 8>((bfloat)(0.0f));
        const long v52 = ((2) == 0 ? 0 : ((2) == -1 ? 0 : (args.mode) % (2)));
        const bool v54 = (v52 == 1);
        if (v54) {
            const long v58 = ((long)((unsigned long)(l10) * 8UL));
            simdgroup_bfloat8x8 v61 = make_filled_simdgroup_matrix<bfloat, 8, 8>((bfloat)(0.0f));
            if (abla_tile_inside(v58, 64, 512UL)) simdgroup_load(v61, ((threadgroup bfloat*)(abla_tg1)) + (v58), (ulong)(64), ulong2(0), false);
            l11 = v61;
        } else {
            const long v65 = (l4 * 64L);
            const long v68 = ((long)((unsigned long)(l10) * 8UL));
            const long v69 = ((long)((unsigned long)(v65) + (unsigned long)(v68)));
            simdgroup_bfloat8x8 v72 = make_filled_simdgroup_matrix<bfloat, 8, 8>((bfloat)(0.0f));
            if (abla_tile_inside(v69, 64, args.a_count)) simdgroup_load(v72, ((device bfloat*)(args.a)) + (v69), (ulong)(64), ulong2(0), false);
            l11 = v72;
        }
        l12 = l11;
        l13 = make_filled_simdgroup_matrix<bfloat, 8, 8>((bfloat)(0.0f));
        const long v77 = ((2) == 0 ? 0 : ((2) == -1 ? ((long)(0UL - (unsigned long)(args.mode))) : (args.mode) / (2)));
        const bool v79 = (v77 == 1);
        if (v79) {
            const long v83 = ((long)((int)(l5) * (int)(64)));
            const long v86 = ((long)((unsigned long)(l10) * 8UL));
            const long v87 = ((long)((unsigned long)(v83) + (unsigned long)(v86)));
            simdgroup_bfloat8x8 v90 = make_filled_simdgroup_matrix<bfloat, 8, 8>((bfloat)(0.0f));
            if (abla_tile_inside(v87, 64, args.b_count)) simdgroup_load(v90, ((device bfloat*)(args.b)) + (v87), (ulong)(64), ulong2(0), true);
            l13 = v90;
        } else {
            const long v94 = ((long)((unsigned long)(l10) * 512UL));
            const long v96 = ((long)((unsigned long)(v94) + (unsigned long)(l5)));
            simdgroup_bfloat8x8 v99 = make_filled_simdgroup_matrix<bfloat, 8, 8>((bfloat)(0.0f));
            if (abla_tile_inside(v96, 64, args.b_count)) simdgroup_load(v99, ((device bfloat*)(args.b)) + (v96), (ulong)(64), ulong2(0), false);
            l13 = v99;
        }
        l14 = l13;
        simdgroup_float8x8 v105;
        simdgroup_multiply_accumulate(v105, l12, l14, l8);
        l8 = v105;
        const long v109 = ((long)((unsigned long)(l9) + 1UL));
        l9 = v109;
    }
    const long v114 = (l4 * 64L);
    const long v116 = (v114 + l5);
    if (abla_tile_inside(v116, 64, args.c_count)) simdgroup_store(l8, args.c + (v116), (ulong)(64));
    return;
}

kernel void tileGemmF32(constant tileGemmF32_args& args [[buffer(0)]], uint abla_ltid [[thread_position_in_threadgroup]], uint abla_tgid [[threadgroup_position_in_grid]], uint abla_tgsz [[threads_per_threadgroup]]) {
    ABLA_THREADGROUP float abla_tg2[512];
    long l4 = 0;
    long l5 = 0;
    long l7 = 0;
    simdgroup_float8x8 l8 = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
    long l9 = 0;
    long l10 = 0;
    simdgroup_float8x8 l11 = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
    simdgroup_float8x8 l12 = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
    simdgroup_float8x8 l13 = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
    simdgroup_float8x8 l14 = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
    const long v2 = ((8) == 0 ? 0 : ((8) == -1 ? ((long)(0UL - (unsigned long)(((long)abla_tgid)))) : (((long)abla_tgid)) / (8)));
    const long v4 = (v2 * 8L);
    l4 = v4;
    const long v8 = ((8) == 0 ? 0 : ((8) == -1 ? 0 : (((long)abla_tgid)) % (8)));
    const long v10 = ((long)((int)(v8) * (int)(8)));
    l5 = v10;
    const long v17 = ((2) == 0 ? 0 : ((2) == -1 ? 0 : (args.mode) % (2)));
    const bool v19 = (v17 == 1);
    if (v19) {
        l7 = ((long)abla_ltid);
        while (true) {
            const bool v24 = (l7 < 512);
            if (!(v24)) {
                break;
            }
            const long v30 = (l4 * 64L);
            const long v32 = ((long)((unsigned long)(v30) + (unsigned long)(l7)));
            const float v33 = (((unsigned long)(v32) < args.a_count) ? args.a[v32] : 0.0f);
            if (((unsigned long)(l7) < 512UL)) abla_tg2[l7] = v33;
            const long v37 = ((long)((unsigned long)(l7) + (unsigned long)(((long)abla_tgsz))));
            l7 = v37;
        }
    }
    threadgroup_barrier(mem_flags::mem_threadgroup | mem_flags::mem_device);
    const simdgroup_float8x8 v43 = make_filled_simdgroup_matrix<float, 8, 8>(0x1.0000000000000p-2f);
    l8 = v43;
    l9 = 0;
    l9 = 0;
    while (true) {
        const long v47 = l9;
        const bool v48 = (v47 < 8);
        if (!(v48)) {
            break;
        }
        l10 = v47;
        l11 = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
        const long v52 = ((2) == 0 ? 0 : ((2) == -1 ? 0 : (args.mode) % (2)));
        const bool v54 = (v52 == 1);
        if (v54) {
            const long v58 = ((long)((unsigned long)(l10) * 8UL));
            simdgroup_float8x8 v61 = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
            if (abla_tile_inside(v58, 64, 512UL)) simdgroup_load(v61, abla_tg2 + (v58), (ulong)(64), ulong2(0), false);
            l11 = v61;
        } else {
            const long v65 = (l4 * 64L);
            const long v68 = ((long)((unsigned long)(l10) * 8UL));
            const long v69 = ((long)((unsigned long)(v65) + (unsigned long)(v68)));
            simdgroup_float8x8 v72 = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
            if (abla_tile_inside(v69, 64, args.a_count)) simdgroup_load(v72, args.a + (v69), (ulong)(64), ulong2(0), false);
            l11 = v72;
        }
        l12 = l11;
        l13 = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
        const long v77 = ((2) == 0 ? 0 : ((2) == -1 ? ((long)(0UL - (unsigned long)(args.mode))) : (args.mode) / (2)));
        const bool v79 = (v77 == 1);
        if (v79) {
            const long v83 = ((long)((int)(l5) * (int)(64)));
            const long v86 = ((long)((unsigned long)(l10) * 8UL));
            const long v87 = ((long)((unsigned long)(v83) + (unsigned long)(v86)));
            simdgroup_float8x8 v90 = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
            if (abla_tile_inside(v87, 64, args.b_count)) simdgroup_load(v90, args.b + (v87), (ulong)(64), ulong2(0), true);
            l13 = v90;
        } else {
            const long v94 = ((long)((unsigned long)(l10) * 512UL));
            const long v96 = ((long)((unsigned long)(v94) + (unsigned long)(l5)));
            simdgroup_float8x8 v99 = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
            if (abla_tile_inside(v96, 64, args.b_count)) simdgroup_load(v99, args.b + (v96), (ulong)(64), ulong2(0), false);
            l13 = v99;
        }
        l14 = l13;
        simdgroup_float8x8 v105;
        simdgroup_multiply_accumulate(v105, l12, l14, l8);
        l8 = v105;
        const long v109 = ((long)((unsigned long)(l9) + 1UL));
        l9 = v109;
    }
    const long v114 = (l4 * 64L);
    const long v116 = (v114 + l5);
    if (abla_tile_inside(v116, 64, args.c_count)) simdgroup_store(l8, args.c + (v116), (ulong)(64));
    return;
}

kernel void tileEdges(constant tileEdges_args& args [[buffer(0)]]) {
    simdgroup_float8x8 l2 = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
    simdgroup_float8x8 l3 = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
    simdgroup_float8x8 l4 = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
    simdgroup_float8x8 l5 = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
    const long v4 = (((long)(args.x_count)) - 63L);
    simdgroup_float8x8 v7 = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
    if (abla_tile_inside(v4, 8, args.x_count)) simdgroup_load(v7, args.x + (v4), (ulong)(8), ulong2(0), false);
    l2 = v7;
    const long v14 = ((25) == 0 ? 0 : ((25) == -1 ? ((long)(0UL - (unsigned long)(((long)(args.x_count))))) : (((long)(args.x_count))) / (25)));
    simdgroup_float8x8 v16 = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
    if (abla_tile_inside(0, v14, args.x_count)) simdgroup_load(v16, args.x + (0), (ulong)(v14), ulong2(0), true);
    l3 = v16;
    const simdgroup_float8x8 v20 = make_filled_simdgroup_matrix<float, 8, 8>(0x1.0000000000000p+0f);
    l4 = v20;
    const simdgroup_float8x8 v26 = make_filled_simdgroup_matrix<float, 8, 8>(0x1.0000000000000p+1f);
    simdgroup_float8x8 v27;
    simdgroup_multiply_accumulate(v27, l2, l4, v26);
    l5 = v27;
    simdgroup_float8x8 v35;
    simdgroup_multiply_accumulate(v35, l3, l4, l5);
    if (abla_tile_inside(0, 8, args.out_count)) simdgroup_store(v35, args.out + (0), (ulong)(8));
    const long v44 = (((long)(args.x_count)) - 64L);
    simdgroup_float8x8 v47 = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
    if (abla_tile_inside(v44, 8, args.x_count)) simdgroup_load(v47, args.x + (v44), (ulong)(8), ulong2(0), true);
    if (abla_tile_inside(64, 8, args.out_count)) simdgroup_store(v47, args.out + (64), (ulong)(8));
    const long v53 = (((long)(args.out_count)) - 63L);
    const simdgroup_float8x8 v57 = make_filled_simdgroup_matrix<float, 8, 8>(0x1.4000000000000p+2f);
    if (abla_tile_inside(v53, 8, args.out_count)) simdgroup_store(v57, args.out + (v53), (ulong)(8));
    const long v65 = ((6) == 0 ? 0 : ((6) == -1 ? ((long)(0UL - (unsigned long)(((long)(args.x_count))))) : (((long)(args.x_count))) / (6)));
    const long v66 = (8L - v65);
    const simdgroup_float8x8 v69 = make_filled_simdgroup_matrix<float, 8, 8>(0x1.8000000000000p+2f);
    if (abla_tile_inside(128, v66, args.out_count)) simdgroup_store(v69, args.out + (128), (ulong)(v66));
    const long v76 = ((40) == 0 ? 0 : ((40) == -1 ? ((long)(0UL - (unsigned long)(((long)(args.out_count))))) : (((long)(args.out_count))) / (40)));
    const simdgroup_float8x8 v79 = make_filled_simdgroup_matrix<float, 8, 8>(0x1.c000000000000p+2f);
    if (abla_tile_inside(124, v76, args.out_count)) simdgroup_store(v79, args.out + (124), (ulong)(v76));
    return;
}

// abla-kernel tileGemmF16 hhfi
// abla-kernel tileGemmBf16 hhfi
// abla-kernel tileGemmF32 fffi
// abla-kernel tileEdges ff
