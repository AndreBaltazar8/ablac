# The wasm-opt the dynamic Linux toolchain package ships: the pin's Binaryen as a static build (it needs no loader or libraries in the package),
# without Binaryen's own test run. The tests only add Node (and, through it, nodejs-slim-static and ada-static, whose checks failed on a clean
# runner and are not in the binary cache), and nothing in the package uses their result; the binary is the one the gate runs.
with import ./nixpkgs.nix;
pkgsStatic.binaryen.overrideAttrs (_: { doCheck = false; })
