#pragma once

#include "llvm/IR/Module.h"
#include "llvm/Support/raw_ostream.h"
#include <algorithm>
#include <cstdint>
#include <vector>

// Match bootstrapReleasePartPlan, including first-minimum ties. Part zero
// owns the data. Its zero maximum occupies the first launch-hint line.
static bool abla_write_release_plan(llvm::Module &module, llvm::StringRef path,
                                    unsigned parts, llvm::raw_ostream *hints,
                                    std::error_code &error) {
    llvm::raw_fd_ostream output(path, error);
    if (error) return false;
    std::vector<uint64_t> sizes(parts), largest(parts + 1);
    for (const llvm::Function &function : module) {
        if (function.isDeclaration()) continue;
        auto part = std::min_element(sizes.begin(), sizes.end());
        const unsigned unit = part - sizes.begin() + 1;
        uint64_t size = 0;
        for (const llvm::BasicBlock &block : function) size += block.size();
        *part += size;
        largest[unit] = std::max(largest[unit], size);
        output << unit << '\n';
    }
    output.close();
    if (output.has_error()) {
        output.clear_error();
        return false;
    }
    if (hints)
        for (uint64_t size : largest) *hints << size << '\n';
    return true;
}
