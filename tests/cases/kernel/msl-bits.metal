#include <metal_stdlib>
using namespace metal;

static inline long abla_dp4a(uint a, uint b, uint c) {
    const char4 x = as_type<char4>(a);
    const char4 y = as_type<char4>(b);
    const uint sum = c + (uint)((int)x.x * (int)y.x) + (uint)((int)x.y * (int)y.y) +
        (uint)((int)x.z * (int)y.z) + (uint)((int)x.w * (int)y.w);
    return (long)as_type<int>(sum);
}

static inline long abla_byte_perm(uint a, uint b, uint selector) {
    uint result = 0u;
    for (uint n = 0u; n < 4u; n++) {
        const uint pick = (selector >> (4u * n)) & 7u;
        const uint word = pick < 4u ? a : b;
        result = result | (((word >> (8u * (pick & 3u))) & 255u) << (8u * n));
    }
    return (long)result;
}

struct bits_args {
    device uint* a;
    unsigned long a_count;
    device uint* b;
    unsigned long b_count;
    device uint* dots;
    unsigned long dots_count;
    device uint* perms;
    unsigned long perms_count;
    long n;
};

kernel void bits(constant bits_args& args [[buffer(0)]], uint abla_gtid [[thread_position_in_grid]]) {
    long l5 = 0;
    long l6 = 0;
    long l7 = 0;
    long l8 = 0;
    l5 = ((long)abla_gtid);
    l6 = 0;
    const bool v4 = (l5 < args.n);
    if (v4) {
        const long v7 = (((unsigned long)(l5) < args.a_count) ? (long)(args.a[l5]) : 0L);
        l7 = v7;
        const long v11 = (((unsigned long)(l5) < args.b_count) ? (long)(args.b[l5]) : 0L);
        l8 = v11;
        const long v19 = (l5 * 1000L);
        const long v21 = (v19 - 500000L);
        const long v22 = abla_dp4a(((uint)(l7)), ((uint)(l8)), ((uint)(v21)));
        if (((unsigned long)(l5) < args.dots_count)) args.dots[l5] = ((uint)(v22));
        const long v30 = ((long)((unsigned long)(l5) * 2654435761UL));
        const long v32 = (v30 & 65535);
        const long v33 = abla_byte_perm(((uint)(l7)), ((uint)(l8)), ((uint)(v32)));
        if (((unsigned long)(l5) < args.perms_count)) args.perms[l5] = ((uint)(v33));
    } else {
        l6 = 0;
    }
    return;
}

// abla-kernel bits wwwwi
