// The shim must give the same input to the live body hash as the C API,
// including slots outside the batch. Exercise a non-module print order.
#include "../runtime/abla_print_functions.h"
#include "llvm/IRReader/IRReader.h"
#include "llvm/Support/SourceMgr.h"
#include <cassert>
#include <map>
#include <string>

using Bodies = std::map<std::string, std::string>;

static Bodies print(bool edited) {
    llvm::LLVMContext ctx;
    llvm::SMDiagnostic diag;
    std::string ir = R"(
        @counter = global i32 1
        @other = global i32 2
        define i32 @changed(i32) #0 {
          %2 = load i32, ptr @counter
          ret i32 %2
        }
        define i32 @a(i32) #0 {
          %2 = load i32, ptr @counter, !range !0
          %3 = add i32 %2, %0
          store i32 %3, ptr @other
          ret i32 %3
        }
        define i32 @b(i32) #1 {
          %2 = load i32, ptr @other, !range !1
          %3 = add i32 %2, %0
          store i32 %3, ptr @counter
          ret i32 %3
        }
        attributes #0 = { noinline nounwind }
        attributes #1 = { alwaysinline }
        !extra = !{!3}
        !0 = !{i32 0, i32 99}
        !1 = !{i32 1, i32 98}
        !2 = !{i32 2, i32 97}
        !3 = !{!"hello"}
    )";
    if (edited) {
        auto at = ir.find("ret i32 %2");
        ir.replace(at, 10, "%3 = add i32 %2, 1\n          ret i32 %3");
        ir.insert(ir.find("@counter\n") + 8, ", !range !2");
    }
    auto mod = llvm::parseIR(llvm::MemoryBufferRef(ir, "live"), diag, ctx);
    if (!mod) { diag.print("live", llvm::errs()); std::abort(); }
    const char *names[] = {"b", "changed", "a"};
    void *batch[3];
    for (unsigned i = 0; i < 3; ++i) batch[i] = mod->getFunction(names[i]);
    int ok = abla_print_functions(mod.get(), batch, 3);
    assert(ok == 1);
    Bodies result;
    for (unsigned i = 0; i < 3; ++i) {
        auto *old = LLVMPrintValueToString(llvm::wrap(mod->getFunction(names[i])));
        auto *text = static_cast<char *>(batch[i]);
        assert(std::string(old) == text);
        result[names[i]] = text;
        LLVMDisposeMessage(text);
        LLVMDisposeMessage(old);
    }
    return result;
}

// Require byte equality even before hashing except for metadata slot digits,
// which bootstrapLlvmLiveBodyHash skips together with the preceding '!'.
static std::string stable(std::string s) {
    for (auto i = s.find('!'); i != s.npos; i = s.find('!', i + 1)) {
        auto j = s.find_first_not_of("0123456789", i + 1);
        s.erase(i + 1, j - i - 1);
    }
    return s;
}

int main() {
    const auto a = print(false), b = print(true);
    for (const auto &[name, body] : a)
        assert((stable(body) != stable(b.at(name))) == (name == "changed"));
}
