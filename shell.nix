{ pkgs ? import ./nix/nixpkgs.nix
  # LLVM with the experimental Xtensa backend for ESP32 work (abla-embedded).
  # x86_64 Linux takes the prebuilt one (nix/llvm-prebuilt.nix); elsewhere it is
  # built from source, so CI (GitHub sets CI=true) leaves it off there. Override
  # with ABLA_NIX_XTENSA=1/0 or --arg xtensa true/false.
, xtensa ? (let forced = builtins.getEnv "ABLA_NIX_XTENSA"; in
    if forced != "" then forced == "1"
    else builtins.getEnv "CI" == "" || pkgs.stdenv.hostPlatform.system == "x86_64-linux")
  # Build LLVM from nix/llvm.nix and its patches: ABLA_NIX_LLVM_SOURCE=1 or
  # --arg llvmFromSource true. A change to those patches does this by itself
  # until a new release is pinned, and is an error on CI.
, llvmFromSource ? builtins.getEnv "ABLA_NIX_LLVM_SOURCE" == "1"
, androidTests ? builtins.getEnv "ABLA_NIX_ANDROID_TESTS" == "1" }:

let
  toolchain = import ./nix/llvm.nix { inherit pkgs; };
  llvm = toolchain.llvmPackages;
  prebuilt = import ./nix/llvm-prebuilt.nix { inherit pkgs; };
  prebuiltUsable = pkgs.stdenv.hostPlatform.system == "x86_64-linux" && !llvmFromSource &&
    (prebuilt.matchesPatches || (if builtins.getEnv "CI" == "" then false else throw
      "nix/llvm-xtensa-*.patch differ from the pinned LLVM: release a new one (docs/llvm-xtensa.md)"));
  llvmTools = if !xtensa then llvm.llvm
    else if prebuiltUsable then prebuilt.llvm
    else toolchain.llvm;
  # The clang of a Wasm or ELF LTO build's pre-link step optimizes with the LLVM inside it: the patched one (the fdiv fix) with the prebuilt LLVM.
  clang = if xtensa && prebuiltUsable then llvm.clang.override { cc = prebuilt.clangUnwrapped; } else llvm.clang;
  releasePlanPlugin = pkgs.runCommand "abla-release-plan-plugin" {
    nativeBuildInputs = [ pkgs.stdenv.cc pkgs.glibc.bin ];
  } ''
    mkdir -p "$out/lib"
    # The prebuilt LLVM has no headers. Its patches change none, so nixpkgs' LLVM of the same version has them, as for the
    # static compiler (tools/static-llvm-env.sh).
    # Nix copies each file to a separate store path. Keep the planner's
    # inputs together without depending on unrelated runtime sources.
    cp ${./runtime/abla_release_plan.h} abla_release_plan.h
    cp ${./runtime/abla_parallel_prepare.h} abla_parallel_prepare.h
    "$CXX" -std=c++17 -O2 -fno-exceptions -fno-rtti -fPIC -shared \
      -I. -I${if xtensa && !prebuiltUsable then toolchain.llvm.dev else llvm.libllvm.dev}/include ${./runtime/abla_release_plan.cpp} \
      -o "$out/lib/abla-release-plan.so"
    cp ${./tools/abla-release-plan-driver} "$out/lib/abla-release-plan-driver"
    chmod +x "$out/lib/abla-release-plan-driver"
    patchShebangs "$out/lib/abla-release-plan-driver"
    "$out/lib/abla-release-plan-driver" bind ${llvmTools}/bin/opt "$out/lib/abla-release-plan.so" \
      > "$out/lib/abla-release-plan.so.llvm"
  '';
  xtensaCohort = import ./nix/xtensa-cohort.nix { inherit pkgs llvmTools; };
  androidInputs = import ./nix/android-tests.nix { inherit pkgs; };
  # tools/test-aarch64-linux-library.sh: a glibc process for AArch64 (its runtime files only, from the binary cache) that
  # loads an aarch64-linux Abla library under qemu-aarch64 (#811). Only on an x86-64 Linux host.
  aarch64Glibc = if pkgs.stdenv.hostPlatform.system == "x86_64-linux"
    then (import pkgs.path { system = "aarch64-linux"; }).glibc else null;
in
pkgs.mkShell {
  packages = with pkgs; [
    gcc
    gnumake
    time
    curl
    gdb
    valgrind
    # Listed before clang so its opt/llc win over anything clang brings.
    llvmTools
    llvm.clang-tools
    clang
    llvm.lld
    binaryen
    nodejs
    wasmtime
    # tools/readiness.sh: saved release and measurement evidence.
    jq
    openssl
    # tools/test-http2.sh, tools/test-http2-server.sh: nghttpd, nghttp and h2load (HTTP/2 server, client and load generator).
    nghttp2
    # tools/test-http2-h2o.sh: h2o (server) and h2o-httpclient, a second HTTP/2 implementation next to nghttp2.
    h2o
    # tools/test-http2-server.sh: the HTTP/2 conformance suite.
    h2spec
    # tests/cases/rsa-keygen/check.sh: independent arithmetic on a generated key.
    bc
    # prlimit, for tools/run-limited.sh: an image may have none of its own.
    util-linux
    # tools/build-self-hosted-current.sh, for a compiler linked elsewhere.
    patchelf
    # What the test scripts call: rg, AArch64/x86-64 emulation (test-ct,
    # crypto-pure, bignum-secret), and a bash with its interactive builtins
    # (compgen) on hosts whose own bash lacks them, such as CI.
    ripgrep
    qemu-user
    bashInteractive
  ];

  shellHook = ''
    export ABLAC_DEV_SHELL=1
    export ABLA_DOC_SQLITE_LIB="${pkgs.lib.getLib pkgs.sqlite}/lib"
    ${pkgs.lib.optionalString androidTests ''
      export ABLA_ANDROID_NDK="${androidInputs}/ndk"
      export ABLA_BIONIC_ROOT="${androidInputs}/bionic"
      export ABLA_REQUIRE_ANDROID_TESTS=1
    ''}
    ${pkgs.lib.optionalString (aarch64Glibc != null) ''
      export ABLA_AARCH64_GLIBC="${aarch64Glibc}/lib"
    ''}
    # A host build's opt and llc (src/toolchain.ab), whatever else is first on PATH.
    export ABLA_LLVM_TOOLS="${llvmTools}/bin"
    ${pkgs.lib.optionalString (pkgs.stdenv.hostPlatform.system == "x86_64-linux") ''
      # The development shell's clang wrapper carries its own resource directory.
      export ABLA_COMPILER_RT_BUILTINS="''${ABLA_COMPILER_RT_BUILTINS-${clang}/resource-root/lib/linux/libclang_rt.builtins-x86_64.a}"
    ''}
    ${pkgs.lib.optionalString (pkgs.stdenv.hostPlatform.system == "x86_64-linux") ''
      export ABLA_RELEASE_PLAN_DEFAULT_PLUGIN="${releasePlanPlugin}/lib/abla-release-plan.so"
      export ABLA_RELEASE_PLAN_DEFAULT_OPT="${llvmTools}/bin/opt"
    ''}
    ${pkgs.lib.optionalString xtensa ''
      # Target-local metadata, not another opt/llc directory on global PATH.
      export ABLA_XTENSA_LLVM_ROOT="''${ABLA_XTENSA_LLVM_ROOT:-${xtensaCohort}}"
    ''}
    export ABLA_MACOS_CLANG="${llvm.clang-unwrapped}/bin/clang"
    # Historical seeds and macOS cross-link stubs may still need these libraries.
    export ABLA_LINUX_OPENSSL_LIB="${pkgs.openssl.out}/lib"
    # The libLLVM of the LLVM above. A released compiler is linked to the one its own build had, a store path
    # that this shell may not hold (a new pinned LLVM is another path): the bootstrap's located copy
    # gets this one too (tools/build-self-hosted-current.sh).
    export ABLA_LINUX_LLVM_LIB="${pkgs.lib.getLib llvmTools}/lib"
    # nixpkgs' linker wrapper also adds this shell's own lib directory (a store path that does not exist and whose hash
    # follows the shell's arguments) to every link's rpath: it made two builds of one source differ in the rpath and the
    # build id. Keep it out so a third party's shell links the same bytes (tools/test-shell-environment.sh).
    export NIX_LDFLAGS="$(printf ' %s' "''${NIX_LDFLAGS:-}" | sed "s| -rpath $out/lib||g; s|^ ||")"
  '';
}
