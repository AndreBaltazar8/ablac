// The MSL differential's driver (#1233, tools/test-kernels.sh): msl-run.ab's kernelMsl() compiled as C++ against the
// CPU-thread runner (tools/msl/cpu/metal_stdlib), each kernel launched on the inputs msl-run.ab printed, its <name>_args
// struct packed as the host packs it, and its buffers compared with the results printed there. msl-run-names.h, which
// tools/test-kernels.sh makes from the MSL, gives each kernel of an aliased import its short name. With a second
// argument, kernel-cuda's output, msl-subgroup's kernels, diverge and msl-store4's stores are compared with the GPU's
// results too.
//
//     msl-run <msl-run's output> [<kernel-cuda's output>]
#include <metal_stdlib>
#include <cstddef>
#include <deque>
#include <initializer_list>
#include "msl-run.metal"
#include "msl-run-names.h"

namespace {

using abla_msl::Ids;
using abla_msl::Memory;
using abla_msl::Reference;

// One launch of a kernel: its inputs read from `reference` under "<key>.<name>", its launch from "<key>.launch", and
// each buffer with a "<key>.<name>.out" compared after it.
class Case {
public:
    Case(Reference &reference_, const char *group_, std::string key_) : reference(reference_), group(group_), key(std::move(key_)) {}
    Case &buffer(const std::string &name) {
        buffers.emplace_back(name, reference.memory(key + "." + name));
        args.buffer(buffers.back().second);
        return *this;
    }
    Case &i64(const std::string &name) {
        args.i64(reference.i64(key + "." + name));
        return *this;
    }
    Case &u32(const std::string &name) {
        args.u32(reference.u32(key + "." + name));
        return *this;
    }
    Case &u64(const std::string &name) {
        args.u64((unsigned long)reference.i64(key + "." + name));
        return *this;
    }
    Case &i32(const std::string &name) {
        args.i32(int(reference.u32(key + "." + name)));
        return *this;
    }
    Case &f32(const std::string &name) {
        args.f32(reference.f32(key + "." + name));
        return *this;
    }
    Case &within(double tolerance_) {
        tolerance = tolerance_;
        return *this;
    }
    // The emitted struct's field offsets and size, checked against the host's packing before the launch.
    Case &layout(std::initializer_list<size_t> offsets_, size_t size_) {
        offsets = offsets_;
        size = size_;
        return *this;
    }
    template <class S, class F> void run(F call) {
        if (!offsets.empty()) {
            const bool same = std::vector<size_t>(offsets) == args.offsets() && size == sizeof(S);
            std::string shown;
            for (size_t offset : args.offsets()) shown += " " + std::to_string(offset);
            reference.note(same, std::string(group) + " " + key + ": the host's offsets" + shown + " and the struct's");
        }
        const std::vector<uint64_t> &l = reference.values(key + ".launch");
        if (l.size() != 5) abla_msl::fail("%s: a launch has 5 numbers", key.c_str());
        abla_msl::Launch launch;
        launch.groups = unsigned(l[0]);
        launch.groups_y = unsigned(l[1]);
        launch.threads = unsigned(l[2]);
        launch.dynamic_bytes = unsigned(l[3]);
        launch.simd = unsigned(l[4]);
        const S &packed = args.as<S>();
        abla_msl::dispatch(launch, [&](const Ids &id) { call(packed, id); });
        bool compared = false;
        for (auto &[name, memory] : buffers) {
            const std::string expected = key + "." + name + ".out";
            if (!reference.has(expected)) continue;
            reference.check(expected, memory, tolerance, std::string(group) + " " + key + " " + name);
            compared = true;
        }
        if (!compared) abla_msl::fail("%s: no results to compare", key.c_str());
    }

private:
    Reference &reference;
    const char *group;
    std::string key;
    std::deque<std::pair<std::string, Memory>> buffers;
    abla_msl::Args args;
    double tolerance = 0;
    std::vector<size_t> offsets;
    size_t size = 0;
};

#define KERNEL(name, ...)                                                                                                  \
    run<name##_args>([](const name##_args &a, const Ids &id) {                                                             \
        (void)id;                                                                                                          \
        name(a __VA_OPT__(, ) __VA_ARGS__);                                                                                \
    })

void abi(Reference &r) {
    Case(r, "abi", "saxpy")
        .buffer("x").buffer("y").f32("a").i64("n")
        .layout({offsetof(saxpy_args, x), offsetof(saxpy_args, x_count), offsetof(saxpy_args, y), offsetof(saxpy_args, y_count),
                    offsetof(saxpy_args, a), offsetof(saxpy_args, n)}, sizeof(saxpy_args))
        .KERNEL(saxpy, id.gtid);
    Case(r, "abi", "words").buffer("input").buffer("output").i64("shift").KERNEL(words, id.ltid, id.tgid, id.tgsz);
    Case(r, "abi", "pairs").buffer("h").buffer("b").buffer("out").KERNEL(pairs, id.gtid);
    Case(r, "abi", "pick")
        .buffer("xs0").buffer("xs1").buffer("out").i64("k")
        .layout({offsetof(pick_args, xs_0), offsetof(pick_args, xs_0_count), offsetof(pick_args, xs_1),
                    offsetof(pick_args, xs_1_count), offsetof(pick_args, out), offsetof(pick_args, out_count), offsetof(pick_args, k)},
            sizeof(pick_args))
        .KERNEL(pick, id.gtid);
    Case(r, "abi", "plane").buffer("out").KERNEL(plane, id.tgid3);
    Case(r, "abi", "widths")
        .buffer("out").u32("k").u64("wide").i32("small").u32("last")
        .layout({offsetof(widths_args, out), offsetof(widths_args, out_count), offsetof(widths_args, k),
                    offsetof(widths_args, wide), offsetof(widths_args, small), offsetof(widths_args, last)},
            sizeof(widths_args))
        .KERNEL(widths, id.gtid);
    // The host's offsets above are computed: these are the documented ones, and the fields' C++ types.
    r.note(offsetof(widths_args, k) == 16 && offsetof(widths_args, wide) == 24 && offsetof(widths_args, small) == 32 &&
            offsetof(widths_args, last) == 36 && sizeof(widths_args) == 40 &&
            std::is_same_v<decltype(widths_args::k), metal::uint> && std::is_same_v<decltype(widths_args::wide), unsigned long> &&
            std::is_same_v<decltype(widths_args::small), int> && std::is_same_v<decltype(widths_args::last), metal::uint>,
        "abi widths: uint k at 16, unsigned long wide at 24, int small at 32, uint last at 36, 40 bytes");
}

void scalar(Reference &r) {
    for (const char *key : {"divide.0", "divide.1", "divide.2"})
        Case(r, "scalar", key).buffer("out").i64("a").i64("b").KERNEL(divide, id.gtid);
    for (const char *key : {"shifts.0", "shifts.1", "shifts.2"})
        Case(r, "scalar", key).buffer("out").i64("v").i64("k").KERNEL(shifts, id.gtid);
    Case(r, "scalar", "unsignedOps.0")
        .buffer("out").u32("v").i64("k")
        .layout({offsetof(unsignedOps_args, out), offsetof(unsignedOps_args, out_count), offsetof(unsignedOps_args, v),
                    offsetof(unsignedOps_args, k)}, sizeof(unsignedOps_args))
        .KERNEL(unsignedOps, id.gtid);
    Case(r, "scalar", "unsignedOps.1").buffer("out").u32("v").i64("k").KERNEL(unsignedOps, id.gtid);
    for (const char *key : {"logic.0", "logic.1", "logic.2"})
        Case(r, "scalar", key).buffer("out").i64("a").i64("b").KERNEL(logic, id.gtid);
    for (const char *key : {"floats.0", "floats.1"})
        Case(r, "scalar", key).buffer("out").f32("x").f32("y").KERNEL(floats, id.gtid);
    for (const char *key : {"conversions.0", "conversions.1", "conversions.2"})
        Case(r, "scalar", key).buffer("out").buffer("bits").i64("v").f32("x").KERNEL(conversions, id.gtid);
}

void flow(Reference &r) {
    for (const char *key : {"nested.0", "nested.1"}) Case(r, "flow", key).buffer("out").i64("n").KERNEL(nested, id.gtid);
    for (const char *key : {"labelled.0", "labelled.1"}) Case(r, "flow", key).buffer("out").i64("n").KERNEL(labelled, id.gtid);
    for (const char *key : {"early.0", "early.1", "early.2"})
        Case(r, "flow", key).buffer("x").buffer("out").i64("n").KERNEL(early, id.gtid);
    Case(r, "flow", "choose")
        .buffer("x").buffer("out").i64("n").f32("limit")
        .layout({offsetof(choose_args, x), offsetof(choose_args, x_count), offsetof(choose_args, out), offsetof(choose_args, out_count),
                    offsetof(choose_args, n), offsetof(choose_args, limit)}, sizeof(choose_args))
        .KERNEL(choose, id.gtid);
    for (const char *key : {"forever.0", "forever.1", "forever.2"})
        Case(r, "flow", key).buffer("x").buffer("out").i64("n").KERNEL(forever, id.gtid);
    for (const char *key : {"doit.0", "doit.1", "doit.2"}) Case(r, "flow", key).buffer("out").i64("n").KERNEL(doit, id.gtid);
}

void buffers(Reference &r) {
    for (const char *key : {"gather.0", "gather.1"})
        Case(r, "buffers", key).buffer("x").buffer("out").i64("n").KERNEL(gather, id.gtid);
    Case(r, "buffers", "sizes").buffer("f").buffer("w").buffer("h").buffer("b").buffer("out").KERNEL(sizes, id.gtid);
    Case(r, "buffers", "fill").buffer("out").i64("n").KERNEL(fill, id.ltid, id.tgid, id.tgsz);
    for (const char *key : {"pickSum.0", "pickSum.1", "pickSum.2"})
        Case(r, "buffers", key).buffer("xs0").buffer("xs1").buffer("xs2").buffer("out").i64("k").KERNEL(pickSum, id.gtid);
}

void shared(Reference &r) {
    Case(r, "shared", "sums").buffer("x").buffer("partial").buffer("out").i64("n").KERNEL(sums, id.ltid, id.tgid, id.tgsz);
    Case(r, "shared", "dynamic").buffer("x").buffer("out").KERNEL(dynamic, id.gtid, id.ltid, id.dyn, id.dyn_bytes);
    Case(r, "shared", "sumGroups")
        .buffer("partial").buffer("counter").buffer("total").i64("groups")
        .KERNEL(sumGroups, id.ltid, id.tgid);
}

void more(Reference &r) {
    Case(r, "atomics", "histogram")
        .buffer("values").buffer("x").buffer("bins").buffer("sums").i64("n")
        .KERNEL(histogram, id.gtid, id.ltid);
    for (const char *key : {"quads.0", "quads.1"})
        Case(r, "vector", key).buffer("x").buffer("src").buffer("dst").buffer("dst2").buffer("out").i64("n").i64("k").KERNEL(quads, id.gtid);
    Case(r, "vector", "quadsAligned")
        .buffer("x").buffer("src").buffer("bytes").buffer("dst").buffer("out").i64("n")
        .KERNEL(quadsAligned, id.gtid);
    Case(r, "narrow", "narrow").buffer("bytes").buffer("halves").buffer("out").i64("n").KERNEL(narrow, id.gtid);
    Case(r, "narrow", "narrowAligned").buffer("bytes").buffer("halves").buffer("out").i64("n").KERNEL(narrowAligned, id.gtid);
    Case(r, "half", "halfFromF32").buffer("x").buffer("out").i64("n").KERNEL(halfFromF32, id.gtid);
    for (const char *key : {"halfFromBits.0", "halfFromBits.1"})
        Case(r, "half", key).buffer("out").buffer("f").i64("n").KERNEL(halfFromBits, id.gtid);
    Case(r, "half", "halfFma").buffer("abc").buffer("out").i64("n").KERNEL(halfFma, id.gtid);
    Case(r, "bits", "bits").buffer("a").buffer("b").buffer("dots").buffer("perms").i64("n").KERNEL(bits, id.gtid);
    Case(r, "array", "arrays4").buffer("x").buffer("out").i64("n").KERNEL(arrays4, id.gtid);
    Case(r, "const", "scaleBy3").buffer("x").buffer("y").i64("n").KERNEL(scaleBy3, id.gtid);
    Case(r, "const (the specialised kernel)", "scaleBy3").buffer("x").buffer("y").i64("n").KERNEL(scaleBy__abla_const_3, id.gtid);
    Case(r, "math", "math").buffer("x").buffer("out").i64("n").within(1e-5).KERNEL(math, id.gtid);
    Case(r, "math", "remainders").buffer("x").buffer("y").buffer("out").i64("n").KERNEL(remainders, id.gtid);
    Case(r, "wrap", "hashes").buffer("out").i64("n").i64("seed").KERNEL(hashes, id.gtid, id.ltid, id.lane);
}

// msl-store4's kernels: store4 at offsets that take its 16-byte store and that miss it, its last stores partly past the
// end, in device and threadgroup memory, and store4Aligned.
void stores(Reference &r, const char *group) {
    for (const char *key : {"stores4.0", "stores4.1", "stores4.2"})
        Case(r, group, key).buffer("x").buffer("out").i64("n").i64("offset").KERNEL(stores4, id.gtid);
    Case(r, group, "stores4Aligned").buffer("x").buffer("out").i64("n").KERNEL(stores4Aligned, id.gtid);
    for (const char *key : {"stores4Shared.0", "stores4Shared.1", "stores4Shared.2"})
        Case(r, group, key).buffer("x").buffer("out").i64("offset").KERNEL(stores4Shared, id.gtid, id.ltid);
}

// liveOutSum and liveOutLoad, each leaving its loop through a store whose index the loop made.
void live_out(Reference &r, const char *group) {
    for (const std::string key : {"liveOut.0", "liveOut.1"}) {
        Case(r, group, key + ".sum").buffer("out").i64("n").i64("stop").KERNEL(liveOutSum);
        Case(r, group, key + ".load").buffer("out").i64("n").i64("stop").KERNEL(liveOutLoad);
    }
}

void hazards(Reference &r) {
    for (const char *key : {"selectInLoop.0", "selectInLoop.1"})
        Case(r, "hazards", key).buffer("xs0").buffer("xs1").buffer("out").i64("n").KERNEL(selectInLoop);
    for (const char *key : {"selectSnapshot.0", "selectSnapshot.1"})
        Case(r, "hazards", key).buffer("bufs0").buffer("bufs1").i64("k0").KERNEL(selectSnapshot);
    for (const char *key : {"orderOfLoads.0", "orderOfLoads.1"})
        Case(r, "hazards", key).buffer("out").i64("initial").i64("change").KERNEL(orderOfLoads);
    for (const char *key : {"orderOfCasts.0", "orderOfCasts.1"})
        Case(r, "hazards", key).buffer("out").i64("initial").i64("change").KERNEL(orderOfCasts);
    live_out(r, "hazards");
    // The scalar out_count and xs_1_count take the names after the fields of out's and xs's counts.
    Case(r, "hazards", "namedFields")
        .buffer("out").i64("out_count").buffer("xs0").buffer("xs1").u32("xs_1_count")
        .layout({offsetof(namedFields_args, out), offsetof(namedFields_args, out_count), offsetof(namedFields_args, out_count_1),
                    offsetof(namedFields_args, xs_0), offsetof(namedFields_args, xs_0_count), offsetof(namedFields_args, xs_1),
                    offsetof(namedFields_args, xs_1_count), offsetof(namedFields_args, xs_1_count_1)},
            sizeof(namedFields_args))
        .KERNEL(namedFields);
    Case(r, "hazards", "wideLiterals").buffer("out").i64("k").KERNEL(wideLiterals);
    for (const char *key : {"rangeEdges.0", "rangeEdges.1"})
        Case(r, "hazards", key).buffer("out").u32("p").u32("w").KERNEL(rangeEdges);
    for (const char *key : {"exitFlags.0", "exitFlags.1", "exitFlags.2", "exitFlags.3", "exitFlags.4"})
        Case(r, "hazards", key).buffer("out").i64("start").i64("n").KERNEL(exitFlags);
    Case(r, "hazards", "spaces").buffer("x").buffer("out").KERNEL(spaces, id.ltid);
}

void diverging(Reference &r, const char *group) {
    for (const char *key : {"diverge.0", "diverge.1"})
        Case(r, group, key).buffer("x").buffer("trips").buffer("out").buffer("words").i64("k").KERNEL(diverge, id.gtid, id.lane);
}

void subgroup(Reference &gpu) {
    Case(gpu, "subgroup", "reduce").buffer("x").buffer("out").buffer("lanes").KERNEL(reduce, id.gtid, id.lane, id.simdsz);
    for (const char *key : {"shuffles.0", "shuffles.1", "shuffles.2"})
        Case(gpu, "subgroup", key).buffer("x").buffer("words").buffer("out").buffer("wide").i64("d").KERNEL(shuffles, id.gtid, id.lane);
    for (const char *key : {"distances.0", "distances.1", "distances.2", "distances.3"})
        Case(gpu, "subgroup", key).buffer("x").buffer("words").buffer("out").buffer("wide").i64("d").KERNEL(distances, id.gtid, id.lane);
    Case(gpu, "subgroup", "votes").buffer("x").buffer("out").KERNEL(votes, id.gtid);
    diverging(gpu, "diverge");
    for (const char *key : {"orderOfLoads.0", "orderOfLoads.1"})
        Case(gpu, "hazards", key).buffer("out").i64("initial").i64("change").KERNEL(orderOfLoads);
    for (const char *key : {"orderOfCasts.0", "orderOfCasts.1"})
        Case(gpu, "hazards", key).buffer("out").i64("initial").i64("change").KERNEL(orderOfCasts);
    live_out(gpu, "hazards");
}

// An input element of tilegemm.ab's kind (0 f16, 1 bf16, 2 f32).
double tile_value(int kind, uint64_t bits) {
    if (kind == 0) {
        const uint16_t b = uint16_t(bits);
        _Float16 h;
        std::memcpy(&h, &b, sizeof h);
        return double(h);
    }
    const uint32_t b = kind == 1 ? uint32_t(bits) << 16 : uint32_t(bits);
    float f;
    std::memcpy(&f, &b, sizeof f);
    return double(f);
}

// tilegemm.ab's GEMMs, C = A B + 0.25 in 64 threadgroups of one 32-lane SIMD group, against an FP64 product of the
// same inputs: each element within 1e-5 of the sum of |a b| over its products plus 0.25. And tileEdges.
void tiles(Reference &r) {
    const char *names[3] = {"tileGemmF16", "tileGemmBf16", "tileGemmF32"};
    for (int kind = 0; kind < 3; kind++) {
        for (int mode = 0; mode < 4; mode++) {
            Memory a = r.memory("tile" + std::to_string(kind) + ".a");
            Memory b = r.memory("tile" + std::to_string(kind) + ".b" + std::to_string(mode / 2));
            Memory c(4, 4096);
            const float minus_one = -1.0f;
            uint32_t fill;
            std::memcpy(&fill, &minus_one, sizeof fill);
            for (size_t i = 0; i < 4096; i++) c.set(i, fill);
            abla_msl::Args args;
            args.buffer(a).buffer(b).buffer(c).i64(mode);
            abla_msl::Launch launch;
            launch.groups = 64;
            launch.threads = 32;
            abla_msl::dispatch(launch, [&](const Ids &id) {
                if (kind == 0) tileGemmF16(args.as<tileGemmF16_args>(), id.ltid, id.tgid, id.tgsz);
                else if (kind == 1) tileGemmBf16(args.as<tileGemmBf16_args>(), id.ltid, id.tgid, id.tgsz);
                else tileGemmF32(args.as<tileGemmF32_args>(), id.ltid, id.tgid, id.tgsz);
            });
            double worst = 0;
            for (int i = 0; i < 64; i++) {
                for (int j = 0; j < 64; j++) {
                    double sum = 0.25, scale = 0.25;
                    for (int k = 0; k < 64; k++) {
                        const double product = tile_value(kind, a.element(size_t(i * 64 + k))) *
                            tile_value(kind, b.element(size_t(mode / 2 == 1 ? j * 64 + k : k * 64 + j)));
                        sum += product;
                        scale += std::fabs(product);
                    }
                    const double error = std::fabs(tile_value(2, c.element(size_t(i * 64 + j))) - sum) / scale;
                    if (!(error <= 1.0)) worst = 1.0;
                    else if (error > worst) worst = error;
                }
            }
            char what[160];
            std::snprintf(what, sizeof what, "tile %s mode %d: within %.3g of an FP64 product (at most 1e-5 of the sum of |a b|)",
                names[kind], mode, worst);
            r.note(worst <= 1e-5, what);
        }
    }
    Case(r, "tile", "tileEdges").buffer("x").buffer("out").KERNEL(tileEdges);
}

} // namespace

int main(int argc, char **argv) {
    if (argc != 2 && argc != 3) {
        std::fprintf(stderr, "usage: msl-run <msl-run's output> [<kernel-cuda's output>]\n");
        return 2;
    }
    Reference cpu(argv[1], "msl-run");
    abi(cpu);
    scalar(cpu);
    flow(cpu);
    buffers(cpu);
    shared(cpu);
    more(cpu);
    stores(cpu, "store4");
    hazards(cpu);
    diverging(cpu, "diverge (model)");
    tiles(cpu);
    int status = cpu.finish();
    if (argc == 3) {
        Reference gpu(argv[2], "msl-run (GPU)");
        subgroup(gpu);
        stores(gpu, "store4");
        status |= gpu.finish();
    } else {
        std::printf("msl-run subgroup: skipped (no GPU results)\n");
    }
    return status;
}
