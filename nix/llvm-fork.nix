# The LLVM of nix/llvm.nix, built from the fork that carries its patches as
# commits: what tools/package-llvm-xtensa.sh packages for nix/llvm-prebuilt.nix.
# The fork's branch and nix/llvm-xtensa-*.patch have the same content.
{ pkgs }:

let
  base = (import ./llvm.nix { inherit pkgs; }).llvmPackages.libllvm;
  commit = "e4da75d481e81131665fbc2c368d3a956bbc4f2b";
  fork = pkgs.fetchzip {
    name = "llvm-project-${commit}";
    url = "https://github.com/AndreBaltazar8/llvm-project/archive/${commit}.tar.gz";
    # GitHub writes an abbreviated commit id into this file, and its length changes over time.
    postFetch = "find $out -name .git_archival.txt -delete";
    sha256 = "1vjvkpfrvbrv5xy3ws1kd9n95ldbv1yqxr9fi0hz9msm5rnfsg3j";
  };
in
(base.override {
  # nixpkgs takes its directories of the monorepo from here; its own patches
  # still apply.
  monorepoSrc = fork;
  devExtraCmakeFlags = [ "-DLLVM_EXPERIMENTAL_TARGETS_TO_BUILD=Xtensa" ];
}).overrideAttrs (old: {
  doCheck = false;
  # The fork's pinned commit carries the Xtensa patches; the remaining fixes come
  # on top as the same nix/ patches llvm.nix applies.
  patches = (old.patches or [ ]) ++ [
    ./llvm-instcombine-fdiv-zero.patch
    ./llvm-hoist-spills-order.patch
    ./llvm-machine-combiner-size.patch
  ];
  passthru = (old.passthru or { }) // { inherit commit; };
})
