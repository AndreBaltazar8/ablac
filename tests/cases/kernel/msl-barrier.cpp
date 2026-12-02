// The CPU-thread runner's threadgroup barrier (tools/msl/cpu/metal_stdlib, run by tools/test-kernels.sh), on one
// threadgroup of 32 threads: every thread of the group must reach it. complete, every thread passing the barrier and
// half of them returning after it, finishes with the right words; early-first, thread 0 returning before the others
// reach the barrier, and early-last, thread 0 returning while the others wait in it, must fail the run (exit 3).
//
//     msl-barrier complete|early-first|early-last
#include <metal_stdlib>
#include <atomic>
#include <chrono>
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

std::atomic<unsigned> ready{0};

// Thread 0 returns at once (early-first: the others reach the barrier a while after it has gone) or once the others are
// waiting in the barrier (early-last).
kernel void early(constant barrier_args &args, uint ltid, bool last) {
    using namespace std::chrono_literals;
    if (ltid == 0) {
        if (last) {
            while (ready.load() != 31) std::this_thread::yield();
            std::this_thread::sleep_for(200ms);
        } else {
            ready.store(1);
        }
        return;
    }
    if (last) {
        ready.fetch_add(1);
    } else {
        while (ready.load() == 0) std::this_thread::yield();
        std::this_thread::sleep_for(200ms);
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
