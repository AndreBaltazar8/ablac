# The fork's prebuilt LLVM for x86_64 Linux and the static SDK for Windows
# (docs/llvm-xtensa.md).
#
# The archive holds the build's out, lib and dev outputs. These outputs have the
# same names, so their store paths are the same length: the old hashes are
# replaced in place, as a store rewrite would, and autoPatchelf points the
# binaries at this nixpkgs' libraries.
{ pkgs }:

let
  tag = "llvm-23.1.3-xtensa-4";
  archive = "${tag}-x86_64-linux";
  staticArchive = "${tag}-static-x86_64-linux";
  release = "https://github.com/AndreBaltazar8/llvm-project/releases/download/${tag}";
  # Hash of these patches, in nix/llvm.nix's order, joined.
  patchesSha256 = "15445eeb12e63a2fd91493c26ff13892143c759dc5aa63785cac8305381c1ccf";
  patchFiles = [
    "llvm-xtensa-direct-calls.patch"
    "llvm-xtensa-extui.patch"
    "llvm-xtensa-text-section-literals.patch"
    "llvm-xtensa-rematerialize.patch"
    "llvm-xtensa-narrow-branches.patch"
    "llvm-xtensa-bit-tests.patch"
    "llvm-xtensa-scavenging-slot.patch"
    "llvm-instcombine-fdiv-zero.patch"
    "llvm-hoist-spills-order.patch"
  ];
in
rec {
  matchesPatches = patchesSha256 == builtins.hashString "sha256" (builtins.concatStringsSep ""
    (map (name: builtins.readFile (./. + "/${name}")) patchFiles));

  # The same build's libLLVM*.a, for the statically linked compiler (tools/static-llvm-env.sh).
  staticLibs = pkgs.stdenv.mkDerivation {
    name = "llvm-23.1.3-static-libs";
    src = pkgs.fetchurl {
      url = "${release}/${staticArchive}.tar.xz";
      sha256 = "4587cb7aa200bbaafa1e298e91226dc7a7129ad65fb5e96863bd5a8f85387ac7";
    };
    dontConfigure = true;
    dontBuild = true;
    dontFixup = true;
    installPhase = "mkdir -p $out/lib && cp lib/libLLVM*.a $out/lib/";
  };

  # x64 COFF LLVM and lld archives built with /MT, plus their headers and tools.
  # The JSON pin is also readable by native Windows tooling.
  windowsStatic =
    let pin = builtins.fromJSON (builtins.readFile ./llvm-windows-static-pin.json); in
    assert builtins.hashFile "sha256" ./llvm-instcombine-fdiv-zero.patch == pin.patchSha256;
    assert builtins.hashFile "sha256" ./llvm-hoist-spills-order.patch == pin.spillOrderPatchSha256;
    assert builtins.hashFile "sha256" ./llvm-windows-opt-utf8.patch == pin.optUtf8PatchSha256;
    pkgs.runCommand "llvm-23.1.3-x86_64-windows-msvc-static" {
      src = pkgs.fetchurl { inherit (pin) url sha256; };
      nativeBuildInputs = [ pkgs.gnutar pkgs.xz ];
    } ''
      mkdir -p "$out"
      tar -xJf "$src" -C "$out" --strip-components=1
      test -s "$out/lib/LLVMOptDriver.lib" && test -s "$out/lib/lldCOFF.lib" && test -s "$out/bin/llvm-objcopy.exe"
    '';

  llvm = pkgs.stdenv.mkDerivation {
    name = "llvm-23.1.3";
    outputs = [ "out" "lib" "dev" ];
    src = pkgs.fetchurl {
      url = "${release}/${archive}.tar.xz";
      sha256 = "dde8f0305c470ca4de89cf3369054c01cb007eca85311f421f386b21a09f630e";
    };
    nativeBuildInputs = [ pkgs.autoPatchelfHook ];
    buildInputs = with pkgs; [ stdenv.cc.cc.lib libffi libxml2 zlib ];
    # What the source-built LLVM's dev output propagates.
    propagatedBuildInputs = with pkgs; [ ncurses zlib ];
    dontConfigure = true;
    dontBuild = true;
    dontStrip = true;
    dontPatchELF = true;
    # $out/clang/bin/clang-23 finds libclang-cpp next to it: clangUnwrapped sets that run path.
    autoPatchelfIgnoreMissingDeps = [ "libclang-cpp.so.23.1" ];
    installPhase = ''
      runHook preInstall
      rewrites=()
      for output in out lib dev; do
        old=$(awk -v output="$output" '$1 == output { print $2 }' store-hashes)
        new=$(basename "''${!output}" | cut -d- -f1)
        rewrites+=(-e "s/$old/$new/g")
        mkdir -p "''${!output}"
        cp -a "$output"/. "''${!output}"/
      done
      mkdir -p "$out/clang" && cp -a clang/. "$out/clang/"
      find "$out" "$lib" "$dev" -type f -exec sed -i "''${rewrites[@]}" {} +
      mkdir -p "$out/share/licenses"
      cp LICENSE.TXT SOURCE "$out/share/licenses/"
      runHook postInstall
    '';
  };

  # nixpkgs' clang-unwrapped with the driver binary and libclang-cpp of the fork build (linked to this LLVM): `clang -O2 -flto -c` is the
  # pre-link step of a Wasm and of a non-whole-program ELF LTO build, and it optimizes with the LLVM inside clang. Everything else (the resource
  # directory with its headers, the other tools, passthru, outputs) is nixpkgs' own, so its wrapper takes this as `cc`:
  # llvm.clang.override { cc = clangUnwrapped; }. A symlink farm, not a copy: the lib output holds a gigabyte of static archives.
  clangUnwrapped =
    let stock = pkgs.llvmPackages_23.clang-unwrapped; in
    pkgs.runCommand "clang-23.1.3-fdiv"
      {
        outputs = stock.outputs;
        nativeBuildInputs = [ pkgs.patchelf ];
        inherit (stock) version meta pname;
        passthru = stock.passthru;
      }
      ''
        patched=${llvm}/clang
        # out: nixpkgs' tree, its bin with the driver and its copies under other names (clang++, clang-cl, clang-cpp) replaced.
        mkdir -p $out/bin
        for entry in ${stock}/*; do
          [ "$(basename "$entry")" = bin ] || ln -s "$entry" "$out/$(basename "$entry")"
        done
        for entry in ${stock}/bin/*; do
          if [ -L "$entry" ]; then cp -P "$entry" $out/bin/
          elif cmp -s "$entry" ${stock}/bin/clang-23; then cp $patched/bin/clang-23 "$out/bin/$(basename "$entry")"
          else ln -s "$entry" "$out/bin/$(basename "$entry")"; fi
        done
        # lib: nixpkgs' lib output (the resource directory, a gigabyte of archives) with libclang-cpp replaced.
        mkdir -p $lib/lib
        for entry in ${stock.lib}/*; do
          [ "$(basename "$entry")" = lib ] || ln -s "$entry" "$lib/$(basename "$entry")"
        done
        for entry in ${stock.lib}/lib/*; do
          case "$(basename "$entry")" in libclang-cpp.so*) ;; *) ln -s "$entry" "$lib/lib/$(basename "$entry")" ;; esac
        done
        cp $patched/lib/libclang-cpp.so.23.1 $lib/lib/libclang-cpp.so.23.1
        ln -s libclang-cpp.so.23.1 $lib/lib/libclang-cpp.so
        # Run paths: this clang-cpp and this LLVM first, then what nixpkgs' clang had (glibc, libstdc++).
        rest=$(patchelf --print-rpath ${stock}/bin/clang-23 | tr : '\n' | grep -v 'llvm-23\|clang-23' | tr '\n' :)
        for f in $out/bin/clang-23 $lib/lib/libclang-cpp.so.23.1; do
          chmod u+w "$f"
          patchelf --set-rpath "$lib/lib:${llvm.lib}/lib:$rest" "$f"
        done
        # Every other output of nixpkgs' clang (headers, scripts) as it is.
        ${pkgs.lib.concatMapStrings (o: "ln -s ${stock.${o}} \$${o}\n") (pkgs.lib.subtractLists [ "out" "lib" ] stock.outputs)}
      '';
}
