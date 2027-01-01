#pragma once

// The first cleanup of a large release module, in processes of its own. opt works on one core and is most of a release build. What
// it does first (stack slots into registers, the always-inline helpers into their callers) needs one function and those helpers,
// so eight processes each do it to an eighth of the functions, and the module that goes on to the inliner is much smaller.
//
// The processes start before opt reads the module, which takes it as long as half of their work. Each reads the input file
// itself, into a context of its own, and writes only its functions. The parts are the same
// whatever the number of cores, and a part whose process cannot start or fails is made here instead: the result depends on the
// input alone. Used by opt's plugin (abla_release_plan.cpp) and by the static compiler's own opt (abla_lld_shim.cpp).

#include "llvm/ADT/DenseSet.h"
#include "llvm/Bitcode/BitcodeReader.h"
#include "llvm/Bitcode/BitcodeWriter.h"
#include "llvm/IR/Module.h"
#include "llvm/IR/PassManager.h"
#include "llvm/Linker/Linker.h"
#include "llvm/MC/TargetRegistry.h"
#include "llvm/Passes/PassBuilder.h"
#include "llvm/Support/FileSystem.h"
#include "llvm/Support/MemoryBuffer.h"
#include "llvm/Support/raw_ostream.h"
#include "llvm/Target/TargetMachine.h"
#include <cerrno>
#include <cstdio>
#include <memory>
#include <string>
#include <sys/types.h>
#include <sys/wait.h>
#include <unistd.h>
#include <vector>

// Only the bodies kept by this release worker remain materializable. Do not
// expose llvm::Error (or its target-dependent return ABI) to the C caller.
extern "C" int abla_materialize_part(llvm::Module *module) {
    if (auto error = module->materializeAll()) {
        llvm::logAllUnhandledErrors(std::move(error), llvm::errs(), "cannot read release part: ");
        return 1;
    }
    return 0;
}

static const unsigned ablaPrepareParts = 8;

#define ABLA_PREPARE_CFG \
    "simplifycfg<bonus-inst-threshold=1;no-forward-switch-cond;switch-range-to-icmp;no-switch-to-arithmetic;no-switch-to-lookup;" \
    "keep-loops;no-hoist-common-insts;no-hoist-loads-stores-with-cond-faulting;no-sink-common-insts;speculate-blocks;" \
    "simplify-cond-branch;no-speculate-unpredictables>"
static const char *const ablaPreparePasses =
    "function<eager-inv>(sroa<modify-cfg>,early-cse<>," ABLA_PREPARE_CFG "),always-inline,"
    "function<eager-inv>(sroa<modify-cfg>,early-cse<memssa>,instcombine<max-iterations=1;no-verify-fixpoint>," ABLA_PREPARE_CFG ")";

// Every copy of the module gives an unnamed value the same name.
static void abla_prepare_names(llvm::Module &module) {
    unsigned index = 0;
    for (llvm::GlobalVariable &global : module.globals()) {
        if (!global.hasName()) global.setName("__abla_part.g" + llvm::Twine(index));
        index++;
    }
    index = 0;
    for (llvm::Function &function : module) {
        if (!function.hasName()) function.setName("__abla_part.f" + llvm::Twine(index));
        index++;
    }
}

// The functions that parts share out, in the module's order. What an alias names stays where the alias is.
static std::vector<llvm::Function *> abla_prepare_shared(llvm::Module &module) {
    llvm::DenseSet<const llvm::GlobalValue *> aliased;
    for (llvm::GlobalAlias &alias : module.aliases()) aliased.insert(alias.getAliaseeObject());
    std::vector<llvm::Function *> shared;
    for (llvm::Function &function : module)
        if (!function.isDeclaration() && !aliased.count(&function)) shared.push_back(&function);
    return shared;
}

// Other parts can name it. The program's own names never leave the final link.
static void abla_prepare_expose(llvm::GlobalValue &value) {
    if (!value.hasLocalLinkage()) return;
    value.setLinkage(llvm::GlobalValue::ExternalLinkage);
    value.setVisibility(llvm::GlobalValue::HiddenVisibility);
    value.setDSOLocal(true);
}

// As opt does: a module without a target is optimized without knowing one, and one without a layout has the target's.
static bool abla_prepare_target(llvm::Module &module, std::unique_ptr<llvm::TargetMachine> &machine, std::string &error) {
    if (!module.getTargetTriple().empty()) {
        const llvm::Target *target = llvm::TargetRegistry::lookupTarget(module.getTargetTriple(), error);
        if (!target) return false;
        machine.reset(target->createTargetMachine(module.getTargetTriple(), "", "", llvm::TargetOptions(), std::nullopt));
        if (module.getDataLayoutStr().empty()) module.setDataLayout(machine->createDataLayout());
    }
    return true;
}

static bool abla_prepare_run(llvm::Module &module, llvm::TargetMachine *machine, std::string &error) {
    llvm::LoopAnalysisManager loops;
    llvm::FunctionAnalysisManager functions;
    llvm::CGSCCAnalysisManager components;
    llvm::ModuleAnalysisManager modules;
    llvm::PassBuilder builder(machine);
    builder.registerModuleAnalyses(modules);
    builder.registerCGSCCAnalyses(components);
    builder.registerFunctionAnalyses(functions);
    builder.registerLoopAnalyses(loops);
    builder.crossRegisterProxies(loops, functions, components, modules);
    llvm::ModulePassManager passes;
    if (llvm::Error failure = builder.parsePassPipeline(passes, ablaPreparePasses)) {
        error = llvm::toString(std::move(failure));
        return false;
    }
    passes.run(module, modules);
    if (module.getContext().getDiagHandlerPtr()->HasErrors) { error = "LLVM failed preparing a part"; return false; }
    return true;
}

// Cleans one part of the module in `input` and writes its functions to `output`. `ending`: the process ends next, so what it holds is
// left for the system to free.
static bool abla_prepare_part(const std::string &input, const std::string &output, unsigned part, bool ending, std::string &error) {
    using namespace llvm;
    auto buffer = MemoryBuffer::getFile(input);
    if (!buffer) { error = buffer.getError().message(); return false; }
    auto owned = std::make_unique<LLVMContext>();
    LLVMContext &context = *owned;
    context.setDiscardValueNames(true);
    auto read = getLazyBitcodeModule((*buffer)->getMemBufferRef(), context);
    if (!read) { error = toString(read.takeError()); return false; }
    Module &module = **read;
    if (Error failure = module.materializeMetadata()) { error = toString(std::move(failure)); return false; }
    std::unique_ptr<TargetMachine> machine;
    if (!abla_prepare_target(module, machine, error)) return false;
    abla_prepare_names(module);
    module.removeModuleInlineAsm();

    // Its own functions, and a copy of each always-inline helper for them. The other bodies are never read.
    std::vector<Function *> all, shared = abla_prepare_shared(module);
    for (Function &function : module) all.push_back(&function);
    DenseSet<Function *> own;
    for (size_t index = part; index < shared.size(); index += ablaPrepareParts) own.insert(shared[index]);
    for (Function *function : all) {
        if (function->isDeclaration() || own.count(function)) continue;
        if (!function->hasFnAttribute(Attribute::AlwaysInline)) function->deleteBody();
    }
    if (Error failure = module.materializeAll()) { error = toString(std::move(failure)); return false; }
    for (Function *function : all) {
        if (function->isDeclaration()) continue;
        if (own.count(function)) abla_prepare_expose(*function);
        else function->setLinkage(GlobalValue::AvailableExternallyLinkage);
    }

    // The data stays behind: the constants' values are only read here.
    std::vector<GlobalAlias *> aliases;
    for (GlobalAlias &alias : module.aliases()) aliases.push_back(&alias);
    for (GlobalAlias *alias : aliases) {
        GlobalValue *declared;
        if (auto *type = dyn_cast<FunctionType>(alias->getValueType())) {
            Function *function = Function::Create(type, GlobalValue::ExternalLinkage, alias->getAddressSpace(), "", &module);
            if (auto *named = dyn_cast<Function>(alias->getAliaseeObject())) function->copyAttributesFrom(named);
            declared = function;
        } else {
            declared = new GlobalVariable(module, alias->getValueType(), false, GlobalValue::ExternalLinkage, nullptr);
        }
        declared->takeName(alias);
        alias->replaceAllUsesWith(declared);
        alias->eraseFromParent();
    }
    std::vector<GlobalVariable *> tables;
    for (GlobalVariable &global : module.globals()) {
        if (global.hasAppendingLinkage()) { tables.push_back(&global); continue; }
        abla_prepare_expose(global);
        if (!global.hasInitializer()) continue;
        if (global.isConstant()) global.setLinkage(GlobalValue::AvailableExternallyLinkage);
        else global.setInitializer(nullptr);
    }
    for (GlobalVariable *table : tables) table->eraseFromParent();

    if (!abla_prepare_run(module, machine.get(), error)) return false;

    std::vector<GlobalValue *> unused;
    for (GlobalVariable &global : module.globals())
        if (global.hasAvailableExternallyLinkage()) { global.setInitializer(nullptr); global.setLinkage(GlobalValue::ExternalLinkage); }
    for (Function &function : module) if (function.hasAvailableExternallyLinkage()) function.deleteBody();
    for (GlobalVariable &global : module.globals()) {
        global.removeDeadConstantUsers();
        if (global.isDeclaration() && global.use_empty()) unused.push_back(&global);
    }
    for (Function &function : module) {
        function.removeDeadConstantUsers();
        if (function.isDeclaration() && function.use_empty()) unused.push_back(&function);
    }
    for (GlobalValue *value : unused) value->eraseFromParent();
    // The module that they are joined to has these.
    while (!module.named_metadata_empty()) module.eraseNamedMetadata(&*module.named_metadata_begin());

    std::error_code code;
    raw_fd_ostream stream(output, code, sys::fs::OF_None);
    if (code) { error = code.message(); return false; }
    WriteBitcodeToFile(module, stream);
    stream.close();
    if (stream.has_error()) { error = stream.error().message(); stream.clear_error(); return false; }
    if (ending) {
        (void)read->release();
        (void)owned.release();
    }
    return true;
}

// Runs the parts, at most `jobs` at a time, in children of one process that waits for them: opt goes on beside it.
struct AblaPrepareStart { pid_t process = -1; };
static AblaPrepareStart abla_prepare_started;

static std::string abla_prepare_path(const std::string &scratch, unsigned part) {
    return scratch + ".part" + std::to_string(part);
}

static void abla_prepare_wait(pid_t child) {
    int status;
    while (waitpid(child, &status, 0) < 0 && errno == EINTR) {}
}

static void abla_parallel_prepare_start(const std::string &input, const std::string &scratch, unsigned jobs) {
    if (jobs < 2 || abla_prepare_started.process >= 0) return;
    for (unsigned part = 0; part < ablaPrepareParts; part++) llvm::sys::fs::remove(abla_prepare_path(scratch, part));
    llvm::outs().flush();
    llvm::errs().flush();
    const pid_t process = fork();
    if (process != 0) { abla_prepare_started.process = process; return; }
    std::vector<pid_t> children;
    for (unsigned part = 0; part < ablaPrepareParts; part++) {
        if (part >= jobs && children[part - jobs] > 0) abla_prepare_wait(children[part - jobs]);
        const pid_t child = fork();
        if (child == 0) {
            // Its file appears under its name only when all of it is there: a part that failed is made by opt.
            const std::string path = abla_prepare_path(scratch, part);
            std::string ignored;
            if (!abla_prepare_part(input, path + ".new", part, true, ignored)) _exit(1);
            _exit(rename((path + ".new").c_str(), path.c_str()) ? 1 : 0);
        }
        children.push_back(child);
    }
    for (pid_t child : children) if (child > 0) abla_prepare_wait(child);
    _exit(0);
}

static void abla_prepare_finish(const std::string &scratch, bool remove) {
    if (abla_prepare_started.process > 0) abla_prepare_wait(abla_prepare_started.process);
    abla_prepare_started.process = -1;
    for (unsigned part = 0; part < ablaPrepareParts; part++) {
        llvm::sys::fs::remove(abla_prepare_path(scratch, part) + ".new");
        if (remove) llvm::sys::fs::remove(abla_prepare_path(scratch, part));
    }
}

// Replaces the functions of `module`, which was read from `input`, with cleaned ones. False leaves an error that ends the build;
// a module with something the parts don't handle stays as it was, for opt to do all of the work.
static bool abla_parallel_prepare(llvm::Module &module, const std::string &input, const std::string &scratch,
                                  std::string &error) {
    using namespace llvm;
    bool parts = true;
    if (!module.ifunc_empty() || !module.getComdatSymbolTable().empty() || module.getNamedMetadata("llvm.dbg.cu")) parts = false;
    for (GlobalAlias &alias : module.aliases()) if (!alias.hasName() || !alias.getAliaseeObject()) parts = false;
    for (GlobalObject &object : module.global_objects()) if (object.hasAvailableExternallyLinkage()) parts = false;
    if (!parts) { abla_prepare_finish(scratch, true); return true; }

    abla_prepare_names(module);
    struct Kept { Function *function; std::string name; GlobalValue::LinkageTypes linkage; GlobalValue::VisibilityTypes visibility; bool local; };
    std::vector<Kept> kept;
    for (Function *function : abla_prepare_shared(module))
        kept.push_back({function, function->getName().str(), function->getLinkage(), function->getVisibility(), function->isDSOLocal()});
    struct Data { GlobalValue *value; GlobalValue::LinkageTypes linkage; GlobalValue::VisibilityTypes visibility; bool local; };
    std::vector<Data> data;
    auto expose = [&](GlobalValue &value) {
        if (!value.hasLocalLinkage()) return;
        data.push_back({&value, value.getLinkage(), value.getVisibility(), value.isDSOLocal()});
        abla_prepare_expose(value);
    };
    for (GlobalVariable &global : module.globals()) expose(global);
    for (GlobalAlias &alias : module.aliases()) expose(alias);
    for (Kept &one : kept) { abla_prepare_expose(*one.function); one.function->deleteBody(); }
    for (Function &function : module) if (!function.isDeclaration()) expose(function);

    abla_prepare_finish(scratch, false);
    bool ok = true;
    Linker linker(module);
    for (unsigned part = 0; part < ablaPrepareParts; part++) {
        const std::string path = abla_prepare_path(scratch, part);
        if (ok && !sys::fs::exists(path)) ok = abla_prepare_part(input, path, part, false, error);
        if (ok) {
            auto buffer = MemoryBuffer::getFile(path);
            if (!buffer) { error = buffer.getError().message(); ok = false; }
            else {
                auto read = parseBitcodeFile((*buffer)->getMemBufferRef(), module.getContext());
                if (!read) { error = toString(read.takeError()); ok = false; }
                else if (linker.linkInModule(std::move(*read))) { error = "cannot join the parts"; ok = false; }
            }
        }
        sys::fs::remove(path);
    }
    if (!ok) return false;
    for (Kept &one : kept) {
        Function *function = module.getFunction(one.name);
        if (!function || function->isDeclaration()) { error = "a part lost " + one.name; return false; }
        function->setLinkage(one.linkage);
        function->setVisibility(one.visibility);
        function->setDSOLocal(one.local);
    }
    for (Data &one : data) {
        one.value->setLinkage(one.linkage);
        one.value->setVisibility(one.visibility);
        one.value->setDSOLocal(one.local);
    }
    return true;
}
