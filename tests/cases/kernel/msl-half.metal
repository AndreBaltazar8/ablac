#include <metal_stdlib>
using namespace metal;

static inline uint abla_f32_to_bf16(float value) {
    const uint bits = as_type<uint>(value);
    if ((bits & 0x7fffffffu) > 0x7f800000u) return 0x7fffu;
    return (bits + 0x7fffu + ((bits >> 16) & 1u)) >> 16;
}

static inline uint abla_shift_round(uint bits, uint shift) {
    const uint result = bits >> shift;
    const uint remainder = bits & ((1u << shift) - 1u);
    const uint halfway = 1u << (shift - 1u);
    return (remainder > halfway || (remainder == halfway && (result & 1u) == 1u)) ? result + 1u : result;
}

static inline uint abla_round_binary(int exponent, uint fraction, int mantissa, int bias) {
    const int biased = exponent + bias;
    const uint significand = 0x800000u | fraction;
    if (biased >= 1) return ((uint)(biased - 1) << mantissa) + abla_shift_round(significand, (uint)(23 - mantissa));
    const int shift = 23 - mantissa + 1 - biased;
    return shift > 24 ? 0u : abla_shift_round(significand, (uint)shift);
}

static inline uint abla_f32_to_f16(float value) {
    const uint bits = as_type<uint>(value);
    const uint sign = (bits >> 16) & 0x8000u;
    const int exponent = (int)((bits >> 23) & 255u);
    const uint fraction = bits & 0x7fffffu;
    if (exponent == 255) return fraction != 0u ? 0x7fffu : (sign | 0x7c00u);
    if (exponent == 0) return sign;
    const uint magnitude = abla_round_binary(exponent - 127, fraction, 10, 15);
    return sign | (magnitude > 0x7c00u ? 0x7c00u : magnitude);
}

static inline long abla_round_to_int(float value) {
    const uint bits = as_type<uint>(value);
    const bool negative = (bits & 0x80000000u) != 0u;
    const int exponent = (int)((bits >> 23) & 255u);
    const uint fraction = bits & 0x7fffffu;
    if (exponent == 255 && fraction != 0u) return 0L;
    if (exponent < 126) return 0L;
    if (exponent >= 127 + 31) return negative ? (-2147483647L - 1L) : 2147483647L;
    const uint significand = fraction | 0x800000u;
    const long magnitude = exponent >= 127 + 23 ? (long)significand << (exponent - 127 - 23)
        : (long)abla_shift_round(significand, (uint)(127 + 23 - exponent));
    return negative ? -magnitude : magnitude;
}

static inline uint abla_f32_to_e4m3(float value) {
    const uint bits = as_type<uint>(value);
    const uint sign = (bits >> 24) & 0x80u;
    const int exponent = (int)((bits >> 23) & 255u);
    const uint fraction = bits & 0x7fffffu;
    if (exponent == 255 && fraction != 0u) return 0x7fu;
    if (exponent == 255 || exponent > 127 + 8) return sign | 0x7eu;
    if (exponent == 0) return sign;
    const uint magnitude = abla_round_binary(exponent - 127, fraction, 3, 7);
    return sign | (magnitude > 0x7eu ? 0x7eu : magnitude);
}

static inline uint abla_e4m3_to_f16(uint code) {
    const uint sign = (code & 0x80u) << 8;
    const uint exponent = (code >> 3) & 15u;
    const uint mantissa = code & 7u;
    if (exponent == 15u && mantissa == 7u) return 0x7fffu;
    if (exponent > 0u) return sign | ((exponent + 8u) << 10) | (mantissa << 7);
    if (mantissa == 0u) return sign;
    const uint top = mantissa >= 4u ? 2u : (mantissa >= 2u ? 1u : 0u);
    return sign | ((top + 6u) << 10) | ((mantissa - (1u << top)) << (10u - top));
}

static inline float abla_f16_to_f32(uint bits) {
    const uint sign = (bits & 0x8000u) << 16;
    const uint exponent = (bits >> 10) & 31u;
    const uint mantissa = bits & 1023u;
    if (exponent == 31u) return as_type<float>(sign | (mantissa == 0u ? 0x7f800000u : 0x7fc00000u));
    if (exponent != 0u) return as_type<float>(sign | ((exponent + 112u) << 23) | (mantissa << 13));
    return as_type<float>(sign | as_type<uint>((float)mantissa * as_type<float>(0x33800000u)));
}

static inline uint abla_f16x2_fma(uint a, uint b, uint c) {
    const half2 r = fma(as_type<half2>(a), as_type<half2>(b), as_type<half2>(c));
    uint low = (uint)as_type<ushort>(r.x);
    uint high = (uint)as_type<ushort>(r.y);
    if ((low & 0x7fffu) > 0x7c00u) low = 0x7fffu;
    if ((high & 0x7fffu) > 0x7c00u) high = 0x7fffu;
    return low | (high << 16);
}

struct halfFromF32_args {
    device uint* x;
    unsigned long x_count;
    device uint* out;
    unsigned long out_count;
    long n;
};

struct halfFromBits_args {
    device uint* out;
    unsigned long out_count;
    device float* f;
    unsigned long f_count;
    long n;
};

struct halfFma_args {
    device uint* abc;
    unsigned long abc_count;
    device uint* out;
    unsigned long out_count;
    long n;
};

static inline float abla_k_f32FromBits(uint a_value) {
    return as_type<float>(((int)(((long)(a_value)))));
}

static inline uint abla_k_f32ToBits(float a_value) {
    return ((uint)(((long)(as_type<int>(a_value)))));
}

kernel void halfFromF32(constant halfFromF32_args& args [[buffer(0)]], uint abla_gtid [[thread_position_in_grid]]) {
    long l3 = 0;
    long l4 = 0;
    float l5 = 0.0f;
    long l6 = 0;
    float l7 = 0.0f;
    l3 = ((long)abla_gtid);
    l4 = 0;
    const bool v4 = (l3 < args.n);
    if (v4) {
        const long v7 = (((unsigned long)(l3) < args.x_count) ? (long)(args.x[l3]) : 0L);
        const float v9 = abla_k_f32FromBits(((uint)(v7)));
        l5 = v9;
        l6 = 0;
        const long v14 = (l3 + 1L);
        const bool v16 = (v14 < args.n);
        if (v16) {
            const long v19 = (l3 + 1L);
            l6 = v19;
        } else {
            l6 = 0;
        }
        const long v22 = (((unsigned long)(l6) < args.x_count) ? (long)(args.x[l6]) : 0L);
        const float v24 = abla_k_f32FromBits(((uint)(v22)));
        l7 = v24;
        const long v29 = (4L * l3);
        const long v31 = ((long)abla_f32_to_bf16(l5));
        if (((unsigned long)(v29) < args.out_count)) args.out[v29] = ((uint)(v31));
        const long v36 = (4L * l3);
        const long v38 = (v36 + 1L);
        const long v40 = ((long)abla_f32_to_f16(l5));
        if (((unsigned long)(v38) < args.out_count)) args.out[v38] = ((uint)(v40));
        const long v45 = (4L * l3);
        const long v47 = (v45 + 2L);
        const long v49 = abla_round_to_int(l5);
        if (((unsigned long)(v47) < args.out_count)) args.out[v47] = ((uint)(v49));
        const long v54 = (4L * l3);
        const long v56 = (v54 + 3L);
        const long v59 = ((long)((abla_f32_to_e4m3(l5) << 8) | abla_f32_to_e4m3(l7)));
        if (((unsigned long)(v56) < args.out_count)) args.out[v56] = ((uint)(v59));
    } else {
        l4 = 0;
    }
    return;
}

kernel void halfFromBits(constant halfFromBits_args& args [[buffer(0)]], uint abla_gtid [[thread_position_in_grid]]) {
    long l3 = 0;
    long l4 = 0;
    l3 = ((long)abla_gtid);
    l4 = 0;
    const bool v4 = (l3 < args.n);
    if (v4) {
        const long v8 = ((long)(abla_e4m3_to_f16((uint)(((ushort)(l3))) & 255u) | (abla_e4m3_to_f16((uint)(((ushort)(l3))) >> 8) << 16)));
        if (((unsigned long)(l3) < args.out_count)) args.out[l3] = ((uint)(v8));
        const long v13 = ((long)((unsigned long)(args.n) + (unsigned long)(l3)));
        const float v15 = as_type<float>((((uint)(l3))) << 16);
        const uint v16 = abla_k_f32ToBits(v15);
        if (((unsigned long)(v13) < args.out_count)) args.out[v13] = ((uint)(((long)(v16))));
        const float v22 = abla_f16_to_f32(((ushort)(l3)));
        if (((unsigned long)(l3) < args.f_count)) args.f[l3] = v22;
    } else {
        l4 = 0;
    }
    return;
}

kernel void halfFma(constant halfFma_args& args [[buffer(0)]], uint abla_gtid [[thread_position_in_grid]]) {
    long l3 = 0;
    long l4 = 0;
    l3 = ((long)abla_gtid);
    l4 = 0;
    const bool v4 = (l3 < args.n);
    if (v4) {
        const long v10 = (3L * l3);
        const long v11 = (((unsigned long)(v10) < args.abc_count) ? (long)(args.abc[v10]) : 0L);
        const long v15 = (3L * l3);
        const long v17 = (v15 + 1L);
        const long v18 = (((unsigned long)(v17) < args.abc_count) ? (long)(args.abc[v17]) : 0L);
        const long v22 = (3L * l3);
        const long v24 = (v22 + 2L);
        const long v25 = (((unsigned long)(v24) < args.abc_count) ? (long)(args.abc[v24]) : 0L);
        const long v26 = ((long)abla_f16x2_fma(((uint)(v11)), ((uint)(v18)), ((uint)(v25))));
        if (((unsigned long)(l3) < args.out_count)) args.out[l3] = ((uint)(v26));
    } else {
        l4 = 0;
    }
    return;
}

// abla-kernel halfFromF32 wwi
// abla-kernel halfFromBits wfi
// abla-kernel halfFma wwi
