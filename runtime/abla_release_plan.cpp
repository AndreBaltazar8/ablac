#include "llvm/IR/Module.h"
#include "llvm/IR/PassManager.h"
#include "llvm/Passes/PassBuilder.h"
#include "llvm/Plugins/PassPlugin.h"
#include "llvm/Support/FileSystem.h"
#include "llvm/Support/raw_ostream.h"

#include <algorithm>
#include <cstdlib>
#include <cstdint>
#include <vector>

using namespace llvm;

namespace {
struct ReleasePlanPass : PassInfoMixin<ReleasePlanPass> {
    PreservedAnalyses run(Module &module, ModuleAnalysisManager &) {
        const char *path = std::getenv("ABLA_RELEASE_PLAN_FILE");
        const char *partsText = std::getenv("ABLA_RELEASE_PLAN_PARTS");
        unsigned parts = 0;
        if (!path || !partsText || StringRef(partsText).getAsInteger(10, parts) ||
            parts == 0 || parts > 256) {
            module.getContext().emitError("invalid Abla release plan arguments");
            return PreservedAnalyses::all();
        }
        std::error_code error;
        raw_fd_ostream output(path, error, sys::fs::OF_None);
        if (error) {
            module.getContext().emitError(Twine("cannot open Abla release plan: ") + error.message());
            return PreservedAnalyses::all();
        }
        std::vector<uint64_t> sizes(parts);
        for (const Function &function : module) {
            if (function.isDeclaration()) continue;
            const auto part = std::min_element(sizes.begin(), sizes.end());
            for (const BasicBlock &block : function) *part += block.size();
            output << (part - sizes.begin() + 1) << '\n';
        }
        output.close();
        if (output.has_error()) {
            module.getContext().emitError("cannot write Abla release plan");
            output.clear_error();
        }
        return PreservedAnalyses::all();
    }
};
}

extern "C" LLVM_ATTRIBUTE_WEAK PassPluginLibraryInfo llvmGetPassPluginInfo() {
    return {LLVM_PLUGIN_API_VERSION, "AblaReleasePlan", LLVM_VERSION_STRING,
            [](PassBuilder &passes) {
                passes.registerPipelineParsingCallback(
                    [](StringRef name, ModulePassManager &manager, ArrayRef<PassBuilder::PipelineElement>) {
                        if (name != "abla-release-plan") return false;
                        manager.addPass(ReleasePlanPass());
                        return true;
                    });
            }};
}
