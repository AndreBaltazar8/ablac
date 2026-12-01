#include <metal_stdlib>
using namespace metal;

struct nested_args {
    device uint* out;
    unsigned long out_count;
    long n;
};

struct labelled_args {
    device uint* out;
    unsigned long out_count;
    long n;
};

struct early_args {
    device float* x;
    unsigned long x_count;
    device uint* out;
    unsigned long out_count;
    long n;
};

struct choose_args {
    device float* x;
    unsigned long x_count;
    device float* out;
    unsigned long out_count;
    long n;
    float limit;
};

struct forever_args {
    device float* x;
    unsigned long x_count;
    device uint* out;
    unsigned long out_count;
    long n;
};

struct doit_args {
    device uint* out;
    unsigned long out_count;
    long n;
};

kernel void nested(constant nested_args& args [[buffer(0)]], uint abla_gtid [[thread_position_in_grid]]) {
    long l2 = 0;
    long l3 = 0;
    long l4 = 0;
    long l5 = 0;
    l2 = ((long)abla_gtid);
    l3 = 0;
    l4 = 0;
    while (true) {
        const bool v8 = (l4 < args.n);
        if (!(v8)) {
            break;
        }
        l5 = 0;
        while (true) {
            const bool v13 = (l5 < l4);
            if (!(v13)) {
                break;
            }
            const long v16 = ((long)((unsigned long)(l5) + 1UL));
            l5 = v16;
            const bool v20 = (l5 == 3);
            if (v20) {
                continue;
            }
            const long v24 = ((long)((unsigned long)(l5) * (unsigned long)(l4)));
            const bool v26 = (v24 > l2);
            if (v26) {
                break;
            }
            const long v30 = ((long)((unsigned long)(l3) + (unsigned long)(l5)));
            l3 = v30;
        }
        const long v35 = ((long)((unsigned long)(l4) + 1UL));
        l4 = v35;
    }
    if (((unsigned long)(l2) < args.out_count)) args.out[l2] = ((uint)(l3));
    return;
}

kernel void labelled(constant labelled_args& args [[buffer(0)]], uint abla_gtid [[thread_position_in_grid]]) {
    long l2 = 0;
    long l3 = 0;
    long l4 = 0;
    long l5 = 0;
    long l6 = 0;
    long l7 = 0;
    int abla_exit = 0;
    l2 = ((long)abla_gtid);
    l3 = 0;
    l4 = 0;
    l4 = 0;
    while (true) {
        const long v6 = l4;
        const bool v7 = (v6 < args.n);
        if (!(v7)) {
            abla_exit = 2;
            break;
        }
        l5 = v6;
        l6 = 0;
        l6 = 0;
        while (true) {
            const long v11 = l6;
            const bool v12 = (v11 < args.n);
            if (!(v12)) {
                break;
            }
            l7 = v11;
            const bool v16 = (l7 > l5);
            if (v16) {
                break;
            }
            const long v20 = ((long)((unsigned long)(l5) * (unsigned long)(l7)));
            const bool v22 = (v20 == l2);
            if (v22) {
                abla_exit = 1;
                break;
            }
            const long v32 = ((long)((unsigned long)(l6) + 1UL));
            l6 = v32;
        }
        if (abla_exit == 1) {
            abla_exit = 0;
            break;
        }
        const long v36 = ((long)((unsigned long)(l4) + 1UL));
        l4 = v36;
    }
    if (abla_exit == 2) {
        abla_exit = 0;
    } else {
        const long v25 = ((long)((unsigned long)(l5) * 100UL));
        const long v27 = ((long)((unsigned long)(v25) + (unsigned long)(l7)));
        l3 = v27;
    }
    if (((unsigned long)(l2) < args.out_count)) args.out[l2] = ((uint)(l3));
    return;
}

kernel void early(constant early_args& args [[buffer(0)]], uint abla_gtid [[thread_position_in_grid]]) {
    long l3 = 0;
    long l4 = 0;
    long l5 = 0;
    int abla_exit = 0;
    l3 = ((long)abla_gtid);
    l4 = 0;
    while (true) {
        const bool v6 = (l4 < args.n);
        if (!(v6)) {
            break;
        }
        l5 = 0;
        while (true) {
            const bool v11 = (l5 < 4);
            if (!(v11)) {
                break;
            }
            const long v15 = ((long)((unsigned long)(l4) + (unsigned long)(l5)));
            const float v16 = (((unsigned long)(v15) < args.x_count) ? args.x[v15] : 0.0f);
            const bool v21 = (v16 < 0x0p+0f);
            if (v21) {
                abla_exit = 1;
                break;
            }
            const long v29 = ((long)((unsigned long)(l5) + 1UL));
            l5 = v29;
        }
        if (abla_exit == 1) {
            break;
        }
        const long v34 = ((long)((unsigned long)(l4) + 4UL));
        l4 = v34;
    }
    if (abla_exit == 1) {
        abla_exit = 0;
    } else {
        const long v41 = ((long)((unsigned long)(args.n) + 1UL));
        if (((unsigned long)(l3) < args.out_count)) args.out[l3] = ((uint)(v41));
        return;
    }
    if (((unsigned long)(l3) < args.out_count)) args.out[l3] = ((uint)(l4));
    return;
}

kernel void choose(constant choose_args& args [[buffer(0)]], uint abla_gtid [[thread_position_in_grid]]) {
    long l4 = 0;
    float l5 = 0.0f;
    bool l6 = false;
    bool l7 = false;
    bool l8 = false;
    bool l9 = false;
    float l10 = 0.0f;
    bool l11 = false;
    float l12 = 0.0f;
    float l13 = 0.0f;
    l4 = ((long)abla_gtid);
    const float v4 = (((unsigned long)(l4) < args.x_count) ? args.x[l4] : 0.0f);
    l5 = v4;
    l6 = false;
    const bool v8 = (l4 < args.n);
    if (v8) {
        const bool v13 = (l5 < args.limit);
        l6 = v13;
    } else {
        l6 = false;
    }
    l7 = l6;
    l8 = false;
    const bool v19 = (l4 == 0);
    if (v19) {
        l8 = true;
    } else {
        const long v23 = ((long)((unsigned long)(args.n) - 1UL));
        const bool v24 = (l4 == v23);
        l8 = v24;
    }
    l9 = l8;
    l10 = 0.0f;
    l11 = false;
    if (l7) {
        const bool v30 = (!(l9));
        l11 = v30;
    } else {
        l11 = false;
    }
    if (l11) {
        const float v37 = (l5 * 0x1.0000000000000p+1f);
        l10 = v37;
    } else {
        l12 = 0.0f;
        if (l9) {
            l12 = 0x1.0000000000000p+0f;
        } else {
            l12 = 0x0p+0f;
        }
        l10 = l12;
    }
    l13 = l10;
    if (((unsigned long)(l4) < args.out_count)) args.out[l4] = l13;
    return;
}

kernel void forever(constant forever_args& args [[buffer(0)]], uint abla_gtid [[thread_position_in_grid]]) {
    long l3 = 0;
    long l4 = 0;
    int abla_exit = 0;
    l3 = ((long)abla_gtid);
    l4 = 0;
    while (true) {
        const float v7 = (((unsigned long)(l4) < args.x_count) ? args.x[l4] : 0.0f);
        const bool v12 = (v7 < 0x0p+0f);
        if (v12) {
            abla_exit = 1;
            break;
        }
        const long v20 = ((long)((unsigned long)(l4) + 1UL));
        l4 = v20;
        const bool v24 = (l4 > args.n);
        if (v24) {
            break;
        }
    }
    if (abla_exit == 1) {
        abla_exit = 0;
    } else {
        const long v31 = ((long)((unsigned long)(l4) + 100UL));
        if (((unsigned long)(l3) < args.out_count)) args.out[l3] = ((uint)(v31));
        return;
    }
    if (((unsigned long)(l3) < args.out_count)) args.out[l3] = ((uint)(l4));
    return;
}

kernel void doit(constant doit_args& args [[buffer(0)]], uint abla_gtid [[thread_position_in_grid]]) {
    long l2 = 0;
    long l3 = 0;
    l2 = ((long)abla_gtid);
    l3 = 0;
    while (true) {
        const long v6 = ((long)((unsigned long)(l3) + 2UL));
        l3 = v6;
        const bool v10 = (l3 < args.n);
        if (v10) {
            continue;
        }
        break;
    }
    const bool v14 = (l3 == 3);
    if (v14) {
        if (((unsigned long)(l2) < args.out_count)) args.out[l2] = ((uint)(1));
    } else {
        const bool v21 = (l3 > 7);
        if (v21) {
            if (((unsigned long)(l2) < args.out_count)) args.out[l2] = ((uint)(2));
        } else {
            if (((unsigned long)(l2) < args.out_count)) args.out[l2] = ((uint)(3));
        }
    }
    return;
}

// abla-kernel nested wi
// abla-kernel labelled wi
// abla-kernel early fwi
// abla-kernel choose ffix
// abla-kernel forever fwi
// abla-kernel doit wi
