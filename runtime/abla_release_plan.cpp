#include "llvm/IR/Module.h"
#include "llvm/IR/PassManager.h"
#include "llvm/Passes/PassBuilder.h"
#include "llvm/Plugins/PassPlugin.h"
#include "llvm/Support/FileSystem.h"
#include "llvm/Support/raw_ostream.h"

#include "abla_release_plan.h"
#include <cstdlib>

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
        if (!abla_write_release_plan(module, path, parts, nullptr, error)) {
            if (error) module.getContext().emitError(Twine("cannot open Abla release plan: ") + error.message());
            else module.getContext().emitError("cannot write Abla release plan");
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
