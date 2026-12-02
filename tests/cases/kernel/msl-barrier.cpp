// The CPU-thread runner's threadgroup barrier (tools/msl/cpu/metal_stdlib, run by tools/test-kernels.sh), on one
// threadgroup of 32 threads: every thread of the group must reach it. complete, every thread passing the barrier and
// half of them returning after it, finishes with the right words; early-first, thread 0 returning before the others
// reach the barrier, and early-last, thread 0 returning while the others wait in it, must fail the run (exit 3). Each
// order is made by waiting on the group's own count of the threads in the barrier and of those that returned, not by
// timing.
//
//     msl-barrier complete|early-first|early-last
#include <metal_stdlib>
#include <thread>

using namespace metal;

namespace {

struct barrier_args {
    device uint *out;
    unsigned long out_count;
};

kernel void complete(constant barrier_args &args, uint ltid) {
    args.out[ltid] = ltid + 1;
    threadgroup_barrier(mem_flags::mem_threadgroup | mem_flags::mem_device);
    if (ltid % 2 == 0) return;
    args.out[ltid] += args.out[ltid - 1];
}

// Thread 0 returns at once and the others reach the barrier once the group has counted it returned (early-first), or
// thread 0 returns once the group counts the other 31 waiting in the barrier (early-last).
kernel void early(constant barrier_args &args, uint ltid, bool last) {
    abla_msl::Rendezvous &group = abla_msl::current().group->meet;
    if (ltid == 0) {
        if (last) {
            while (group.waiting() != 31) std::this_thread::yield();
        }
        return;
    }
    if (!last) {
        while (group.returned() == 0) std::this_thread::yield();
    }
    args.out[ltid] = ltid;
    threadgroup_barrier(mem_flags::mem_threadgroup);
}

} // namespace

int main(int argc, char **argv) {
    const std::string mode = argc == 2 ? argv[1] : "";
    if (mode != "complete" && mode != "early-first" && mode != "early-last") {
        std::fprintf(stderr, "usage: msl-barrier complete|early-first|early-last\n");
        return 2;
    }
    abla_msl::Memory out(4, 32);
    abla_msl::Args args;
    args.buffer(out);
    abla_msl::Launch launch;
    abla_msl::dispatch(launch, [&](const abla_msl::Ids &id) {
        if (mode == "complete") complete(args.as<barrier_args>(), id.ltid);
        else early(args.as<barrier_args>(), id.ltid, mode == "early-last");
    });
    if (mode != "complete") {
        std::printf("msl-barrier %s: the runner accepted a threadgroup barrier that thread 0 never reaches\n", mode.c_str());
        return 1;
    }
    bool right = true;
    for (uint i = 0; i < 32; i++) right = right && out.element(i) == (i % 2 == 0 ? i + 1 : 2 * i + 1);
    std::printf("msl-barrier complete: 32 threads through the barrier, half returning after it: %s\n", right ? "true" : "false");
    return right ? 0 : 1;
}
