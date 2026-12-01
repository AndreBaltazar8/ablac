#include <metal_stdlib>
using namespace metal;

static inline float abla_f32_from_i64(long v) {
    if (v > -9007199254740992L && v < 9007199254740992L) return (float)v;
    return (float)((v >> 11) | ((v & 2047L) != 0 ? 1L : 0L)) * 2048.0f;
}

static inline int abla_sat_i32(float x) {
    if (x != x) return 0;
    if (x >= 2147483648.0f) return 2147483647;
    if (x < -2147483648.0f) return (-2147483647 - 1);
    return (int)x;
}

static inline uint abla_sat_u32(float x) {
    if (x != x) return 0u;
    if (x >= 4294967296.0f) return 4294967295u;
    if (x <= 0.0f) return 0u;
    return (uint)x;
}

struct divide_args {
    device uint* out;
    unsigned long out_count;
    long a;
    long b;
};

struct shifts_args {
    device uint* out;
    unsigned long out_count;
    long v;
    long k;
};

struct unsignedOps_args {
    device uint* out;
    unsigned long out_count;
    uint v;
    long k;
};

struct logic_args {
    device uint* out;
    unsigned long out_count;
    long a;
    long b;
};

struct floats_args {
    device float* out;
    unsigned long out_count;
    float x;
    float y;
};

struct conversions_args {
    device float* out;
    unsigned long out_count;
    device uint* bits;
    unsigned long bits_count;
    long v;
    float x;
};

static inline float abla_k_f32FromBits(uint a_value) {
    return as_type<float>(((int)(((long)(a_value)))));
}

static inline int abla_k_f32ToI32(float a_value) {
    return abla_sat_i32(a_value);
}

static inline uint abla_k_f32ToU32(float a_value) {
    return abla_sat_u32(a_value);
}

static inline float abla_k_f32FromU32(uint a_value) {
    return ((float)(a_value));
}

kernel void divide(constant divide_args& args [[buffer(0)]], uint abla_gtid [[thread_position_in_grid]]) {
    long l3 = 0;
    l3 = ((long)abla_gtid);
    const long v6 = ((args.b) == 0 ? 0 : ((args.b) == -1 ? ((long)(0UL - (unsigned long)(args.a))) : (args.a) / (args.b)));
    const long v9 = ((args.b) == 0 ? 0 : ((args.b) == -1 ? 0 : (args.a) % (args.b)));
    const long v10 = ((long)((unsigned long)(v6) + (unsigned long)(v9)));
    if (((unsigned long)(l3) < args.out_count)) args.out[l3] = ((uint)(v10));
    return;
}

kernel void shifts(constant shifts_args& args [[buffer(0)]], uint abla_gtid [[thread_position_in_grid]]) {
    long l3 = 0;
    l3 = ((long)abla_gtid);
    const long v6 = (((args.k) < 0 || (args.k) >= 64) ? 0 : (long)((((unsigned long)(args.v))) << (args.k)));
    const long v9 = (((args.k) < 0 || (args.k) >= 64) ? 0 : (args.v) >> (args.k));
    const long v10 = ((long)((unsigned long)(v6) + (unsigned long)(v9)));
    const long v13 = (((args.k) < 0 || (args.k) >= 64) ? 0 : (((unsigned long)(args.v))) >> (args.k));
    const long v14 = ((long)((unsigned long)(v10) + (unsigned long)(v13)));
    if (((unsigned long)(l3) < args.out_count)) args.out[l3] = ((uint)(v14));
    return;
}

kernel void unsignedOps(constant unsignedOps_args& args [[buffer(0)]], uint abla_gtid [[thread_position_in_grid]]) {
    long l3 = 0;
    uint l4 = 0;
    l3 = ((long)abla_gtid);
    const uint v6 = ((((uint)(args.k))) == 0 ? 0 : (args.v) / (((uint)(args.k))));
    const uint v12 = ((((uint)(args.k))) == 0 ? 0 : (args.v) % (((uint)(args.k))));
    const uint v13 = (v6 + v12);
    l4 = v13;
    const uint v21 = (((((uint)(args.k))) >= 32) ? 0 : (l4) << (((uint)(args.k))));
    if (((unsigned long)(l3) < args.out_count)) args.out[l3] = ((uint)(((long)(v21))));
    return;
}

kernel void logic(constant logic_args& args [[buffer(0)]], uint abla_gtid [[thread_position_in_grid]]) {
    long l3 = 0;
    bool l4 = false;
    bool l5 = false;
    bool l6 = false;
    bool l7 = false;
    long l8 = 0;
    bool l10 = false;
    l3 = ((long)abla_gtid);
    l4 = false;
    const bool v4 = (args.a > 0);
    if (v4) {
        const bool v7 = (args.b > 0);
        l4 = v7;
    } else {
        l4 = false;
    }
    l5 = l4;
    l6 = false;
    const bool v13 = (args.a == 0);
    if (v13) {
        l6 = true;
    } else {
        const bool v16 = (args.b == 0);
        l6 = v16;
    }
    l7 = l6;
    const long v21 = ((long)(0UL - (unsigned long)(args.a)));
    const long v23 = (~(args.b));
    const long v24 = ((long)((unsigned long)(v21) + (unsigned long)(v23)));
    l8 = v24;
    l10 = false;
    if (l5) {
        const bool v28 = (!(l7));
        l10 = v28;
    } else {
        l10 = false;
    }
    if (l10) {
        if (((unsigned long)(l3) < args.out_count)) args.out[l3] = ((uint)(l8));
    } else {
        const long v39 = (args.a ^ args.b);
        const long v42 = (args.a & args.b);
        const long v43 = (v39 | v42);
        if (((unsigned long)(l3) < args.out_count)) args.out[l3] = ((uint)(v43));
    }
    return;
}

kernel void floats(constant floats_args& args [[buffer(0)]], uint abla_gtid [[thread_position_in_grid]]) {
    long l3 = 0;
    float l4 = 0.0f;
    float l5 = 0.0f;
    l3 = ((long)abla_gtid);
    const float v5 = (args.x * args.y);
    const float v10 = (args.x / args.y);
    const float v11 = (v5 + v10);
    const float v14 = (v11 - args.y);
    l4 = v14;
    l5 = 0.0f;
    const bool v23 = (l4 > 0x0p+0f);
    if (v23) {
        l5 = l4;
    } else {
        const float v27 = (-(l4));
        l5 = v27;
    }
    if (((unsigned long)(l3) < args.out_count)) args.out[l3] = l5;
    return;
}

kernel void conversions(constant conversions_args& args [[buffer(0)]], uint abla_gtid [[thread_position_in_grid]]) {
    long l4 = 0;
    float l5 = 0.0f;
    float l6 = 0.0f;
    int l7 = 0;
    uint l8 = 0;
    l4 = ((long)abla_gtid);
    l5 = abla_f32_from_i64(args.v);
    const long v7 = (((unsigned long)(l4) < args.bits_count) ? (long)(args.bits[l4]) : 0L);
    const float v9 = abla_k_f32FromBits(((uint)(v7)));
    l6 = v9;
    const int v12 = abla_k_f32ToI32(args.x);
    l7 = v12;
    const uint v15 = abla_k_f32ToU32(args.x);
    l8 = v15;
    const float v22 = (l5 + l6);
    const float v27 = (v22 + abla_f32_from_i64(((long)(l7))));
    const float v30 = abla_k_f32FromU32(l8);
    const float v31 = (v27 + v30);
    if (((unsigned long)(l4) < args.out_count)) args.out[l4] = v31;
    return;
}

// abla-kernel divide wii
// abla-kernel shifts wii
// abla-kernel unsignedOps w?i
// abla-kernel logic wii
// abla-kernel floats fxx
// abla-kernel conversions fwix
