#pragma once

#include "llvm-c/Core.h"
#include "llvm/IR/ModuleSlotTracker.h"
#include "llvm/IR/Module.h"
#include "llvm/Support/raw_ostream.h"

// LLVMPrintValueToString builds a slot tracker for the entire module on
// every call. Use the same numbering, including metadata outside the batch.
// Nothing outlives this call except the messages owned by the caller.
extern "C" int abla_print_functions(llvm::Module *module, void **entries, size_t count) {
    llvm::ModuleSlotTracker slots(module, /*ShouldInitializeAllMetadata=*/true);
    for (size_t i = 0; i != count; ++i) {
        auto *function = static_cast<llvm::Function *>(entries[i]);
        std::string text;
        llvm::raw_string_ostream out(text);
        static_cast<llvm::Value *>(function)->print(out, slots);
        entries[i] = LLVMCreateMessage(text.c_str());
    }
    return 1;
}
