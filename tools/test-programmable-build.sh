#!/usr/bin/env bash
set -euo pipefail
# The ABI checks grep readable function symbols (`@abla_scalar_next = alias ...`), which a build
# carries only with debug information; tools/run-tests.sh builds without it.
export ABLA_DEBUG=1
# The ABI checks below inspect the generated LLVM, including fast libraries.
export ABLA_KEEP_LLVM_TEXT=1

compiler=${1:-build/ablac.bin}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)

# Its build graphs target x86_64-linux: the programs they build run here and
# their artifacts are checked as ELF. Elsewhere there is nothing to run them on.
if [[ $(uname -s) != Linux || $(uname -m) != x86_64 ]]; then
    echo "programmable build: skipped on $(uname -s) $(uname -m) (builds and runs x86_64-linux programs)"
    exit 0
fi
output_directory="$project_root/build/programmable-build"
mkdir -p "$output_directory"

"$compiler" build \
    "$project_root/tests/cases/program-build/program-root.ab" \
    -o "$output_directory/program-root" --fast --no-cache
"$compiler" build \
    "$project_root/tests/cases/program-build/generated-root.ab" \
    -o "$output_directory/generated-root" --fast --no-cache
"$compiler" build \
    "$project_root/tests/cases/program-build/artifacts-root.ab" \
    -o "$output_directory/artifacts-root" --fast --no-cache
"$compiler" build \
    "$project_root/tests/cases/program-build/exported-scalar-only.ab" \
    --emit shared-library -o "$output_directory/libabla_scalar.so" \
    --fast --no-cache
"$compiler" build \
    "$project_root/tests/cases/program-build/export-initialization-slice.ab" \
    --emit shared-library -o "$output_directory/libabla_init_slice.so" \
    --fast --no-cache

set +e
"$output_directory/program-root"
root_status=$?
"$output_directory/program-child"
child_status=$?
"$output_directory/program-grandchild"
grandchild_status=$?
"$output_directory/generated-root"
generated_root_status=$?
"$output_directory/generated-child"
generated_child_status=$?
"$output_directory/artifacts-root"
artifacts_root_status=$?
set -e

[[ $root_status -eq 40 ]] || exit 1
[[ $child_status -eq 41 ]] || exit 1
[[ $grandchild_status -eq 42 ]] || exit 1
[[ $generated_root_status -eq 39 ]] || exit 1
[[ $generated_child_status -eq 43 ]] || exit 1
[[ $artifacts_root_status -eq 38 ]] || exit 1

# Runtime support can own initialization state even when the user scalar
# exports need none. Check the exported paths, not the whole runtime module.
grep -q '^@abla_scalar_next = alias .*@exported-scalar-only.scalarNext' \
    "$output_directory/libabla_scalar.so.ll"
grep -q '^@abla_scalar_add_u32 = alias .*@exported-scalar-only.scalarAddU32' \
    "$output_directory/libabla_scalar.so.ll"
awk '
    /^define .*@exported-scalar-only\.(scalarNext|scalarAddU32)\(/ { inside = 1; count++ }
    inside && /@abla_export_ensure_initialized/ { guarded = 1 }
    inside && /^}/ { inside = 0 }
    END { exit (count == 2 && !guarded) ? 0 : 1 }
' "$output_directory/libabla_scalar.so.ll"
if grep -q 'export.arguments' \
    "$output_directory/libabla_scalar.so.ll"; then
    echo "scalar-only export retained boxed argument storage" >&2
    exit 1
fi
if grep -q '^define .*@abla_runtime_set_arguments' \
    "$output_directory/libabla_scalar.so.ll"; then
    echo "export-only module retained the hosted argument setter" >&2
    exit 1
fi
if awk '
    /^define .*@abla_guardless_add\(/ { inside = 1 }
    inside && /@abla_export_ensure_initialized/ { found = 1 }
    inside && /^}/ { exit found ? 0 : 1 }
    END { if (!inside || !found) exit 1 }
' "$output_directory/libabla_init_slice.so.ll"; then
    echo "pure export retained an unrelated lazy-global guard" >&2
    exit 1
fi
# A hosted library wraps an export that can reach the runtime in enter/leave
# (#811), so its guard lives in the renamed inner definition.
awk '
    /^define .*@abla_guarded_value(\.unlocked)?\(/ { inside = 1; seen = 1; found = 0 }
    inside && /@abla_export_ensure_initialized/ { found = 1 }
    inside && /^}/ { inside = 0; if (found) ok = 1 }
    END { exit (seen && ok) ? 0 : 1 }
' "$output_directory/libabla_init_slice.so.ll"
clang "$project_root/tests/cases/program-build/export-scalar-caller.c" \
    -L"$output_directory" -Wl,-rpath,"$output_directory" -labla_scalar \
    -o "$output_directory/export-scalar-caller"
"$output_directory/export-scalar-caller"

grep -q 'REL (Relocatable file)' <<<"$(llvm-readelf -h "$output_directory/program.o")"
grep -q '.o$' <<<"$(llvm-ar t "$output_directory/libprogram.a")"
grep -q 'DYN (Shared object file)' <<<"$(llvm-readelf -h "$output_directory/libabla_app.so")"
grep -q ' abla_app_answer$' <<<"$(llvm-nm -D --defined-only "$output_directory/libabla_app.so")"
grep -q ' abla_app_next$' <<<"$(llvm-nm -D --defined-only "$output_directory/libabla_app.so")"
grep -q ' abla_app_resource_next$' <<<"$(llvm-nm -D --defined-only "$output_directory/libabla_app.so")"
grep -q ' abla_app_add$' <<<"$(llvm-nm -D --defined-only "$output_directory/libabla_app.so")"
grep -q ' abla_app_i8_identity$' <<<"$(llvm-nm -D --defined-only "$output_directory/libabla_app.so")"
grep -q ' abla_app_u64_identity$' <<<"$(llvm-nm -D --defined-only "$output_directory/libabla_app.so")"
grep -q ' abla_app_bytes_score$' <<<"$(llvm-nm -D --defined-only "$output_directory/libabla_app.so")"
grep -q ' abla_app_bytes_length$' <<<"$(llvm-nm -D --defined-only "$output_directory/libabla_app.so")"
grep -q ' abla_app_echo_bytes$' <<<"$(llvm-nm -D --defined-only "$output_directory/libabla_app.so")"
grep -q ' abla_app_invoke$' <<<"$(llvm-nm -D --defined-only "$output_directory/libabla_app.so")"
grep -q ' abla_app_checked_divide$' <<<"$(llvm-nm -D --defined-only "$output_directory/libabla_app.so")"
grep -q ' abla_owned_bytes_release$' <<<"$(llvm-nm -D --defined-only "$output_directory/libabla_app.so")"
if grep -q ' abla_global_' <<<"$(llvm-nm -D --defined-only "$output_directory/libabla_app.so")"; then
    echo "internal Abla global escaped the shared-library ABI" >&2
    exit 1
fi
grep -q '"symbol":"abla_app_add"' \
    "$output_directory/libabla_app.so.abi.json"
grep -q '"name":"value","abi":"i64","ownership":"value"' \
    "$output_directory/libabla_app.so.abi.json"
grep -q '"name":"value","abi":"i8","ownership":"value"' \
    "$output_directory/libabla_app.so.abi.json"
grep -q '"name":"value","abi":"u64","ownership":"value"' \
    "$output_directory/libabla_app.so.abi.json"
grep -q '"name":"value","abi":"bytes","lowering":\["pointer","u64"\],"ownership":"borrowed","calleeAction":"copy"' \
    "$output_directory/libabla_app.so.abi.json"
grep -q '^define i64 @abla_app_bytes_score(ptr' \
    "$output_directory/libabla_app.so.ll"
grep -q 'call void @abla_string_from_foreign' \
    "$output_directory/libabla_app.so.ll"
grep -q '"abi":"owned-bytes-handle","ownership":"owned"' \
    "$output_directory/libabla_app.so.abi.json"
grep -q '"release":"abla_owned_bytes_release","releaseExactlyOnce":true' \
    "$output_directory/libabla_app.so.abi.json"
grep -q '"abi":"callback","callingConvention":"c","lowering":\["function-pointer","context-pointer"\]' \
    "$output_directory/libabla_app.so.abi.json"
grep -q '"lifetime":"call","retention":"forbidden","invocation":"synchronous"' \
    "$output_directory/libabla_app.so.abi.json"
grep -q '"panic":"contained","statusAbi":"i32"' \
    "$output_directory/libabla_app.so.abi.json"
grep -q '"panicContainment":"sjlj"' \
    "$output_directory/libabla_app.so.abi.json"
if grep -q ' abla_fn_' <<<"$(llvm-nm -D --defined-only "$output_directory/libabla_app.so")"; then
    echo "internal Abla function symbol escaped the shared-library ABI" >&2
    exit 1
fi
clang "$project_root/tests/cases/program-build/export-caller.c" \
    -L"$output_directory" -Wl,-rpath,"$output_directory" -labla_app \
    -o "$output_directory/export-caller"
"$output_directory/export-caller"

# A graph-producing root must never skip plan evaluation on a native-object
# cache hit. Remove only its requested artifacts and prove a repeated cached
# build recreates the complete nested graph.
rm -f "$output_directory/program-child" \
    "$output_directory/program-grandchild"
"$compiler" build \
    "$project_root/tests/cases/program-build/program-root.ab" \
    -o "$output_directory/program-root" --fast
[[ -x "$output_directory/program-child" ]] || exit 1
[[ -x "$output_directory/program-grandchild" ]] || exit 1

set +e
"$compiler" build \
    "$project_root/tests/cases/program-build/invalid-request.ab" \
    -o "$output_directory/invalid-request" --fast --no-cache \
    >"$output_directory/invalid-request.out" \
    2>"$output_directory/invalid-request.err"
invalid_request_status=$?
"$compiler" build \
    "$project_root/tests/cases/program-build/duplicate-request.ab" \
    -o "$output_directory/duplicate-request" --fast --no-cache \
    >"$output_directory/duplicate-request.out" \
    2>"$output_directory/duplicate-request.err"
duplicate_request_status=$?
"$compiler" build \
    "$project_root/tests/cases/program-build/unsupported-artifact.ab" \
    -o "$output_directory/unsupported-artifact" --fast --no-cache \
    >"$output_directory/unsupported-artifact.out" \
    2>"$output_directory/unsupported-artifact.err"
unsupported_artifact_status=$?
rm -f "$output_directory/ghost"
"$compiler" build \
    "$project_root/tests/cases/program-build/missing-entry.ab" \
    -o "$output_directory/missing-entry" --fast --no-cache \
    >"$output_directory/missing-entry.out" \
    2>"$output_directory/missing-entry.err"
missing_entry_status=$?
set -e

# A requested program whose entry is not there fails the build, naming it, and gets no output.
[[ $missing_entry_status -ne 0 ]] || { echo "a program with a missing entry built" >&2; exit 1; }
grep -qE "error\[E_SOURCE_NOT_FOUND\]: program 'ghost': no such file: ([^ ]*/)?tests/cases/program-build/no-such-entry.ab" \
    "$output_directory/missing-entry.err" || { cat "$output_directory/missing-entry.err" >&2; exit 1; }
[[ ! -e $output_directory/ghost ]] || { echo "the missing entry still produced ghost" >&2; exit 1; }

# An output that leaves the project is refused as that (E_BUILD_PATH_OUTSIDE), not also as an invalid request; a second program
# node with the same name is an invalid or duplicate one (E_BUILD_PROGRAM_REQUEST).
[[ $invalid_request_status -ne 0 ]] || exit 1
grep -q 'error\[E_BUILD_PATH_OUTSIDE\]' \
    "$output_directory/invalid-request.err" || { cat "$output_directory/invalid-request.err" >&2; exit 1; }
! grep -q 'E_BUILD_PROGRAM_REQUEST' "$output_directory/invalid-request.err" ||
    { cat "$output_directory/invalid-request.err" >&2; exit 1; }
[[ $duplicate_request_status -ne 0 ]] || exit 1
grep -q 'error\[E_BUILD_PROGRAM_REQUEST\]' \
    "$output_directory/duplicate-request.err" || { cat "$output_directory/duplicate-request.err" >&2; exit 1; }
[[ $unsupported_artifact_status -ne 0 ]] || exit 1
grep -q 'error\[E_BUILD_ARTIFACT_UNSUPPORTED\]' \
    "$output_directory/unsupported-artifact.err"

# A later child's failure fails the build and leaves that child no output, while
# the root, built before it, keeps its new artifact and generated source: each
# node publishes its own outputs.
printf 'previous-root-artifact\n' >"$output_directory/rollback-root"
rm -f "$output_directory/rollback-generated.ab" "$output_directory/rollback-child"
set +e
"$compiler" build \
    "$project_root/tests/cases/program-build/rollback-root.ab" \
    -o "$output_directory/rollback-root" --fast --no-cache \
    >"$output_directory/rollback.out" \
    2>"$output_directory/rollback.err"
rollback_status=$?
set -e
[[ $rollback_status -ne 0 ]] || exit 1
! grep -q '^previous-root-artifact$' "$output_directory/rollback-root"
[[ -x $output_directory/rollback-root ]] || exit 1
grep -q 'generatedRollbackProbe' "$output_directory/rollback-generated.ab"
[[ ! -e $output_directory/rollback-child ]] || exit 1
grep -q 'error\[E_EXPORT_SIGNATURE_UNSUPPORTED\]' \
    "$output_directory/rollback.err"

set +e
"$compiler" build \
    "$project_root/tests/cases/program-build/invalid-export.ab" \
    --emit shared-library -o "$output_directory/invalid-export.so" \
    --fast --no-cache >"$output_directory/invalid-export.out" \
    2>"$output_directory/invalid-export.err"
invalid_export_status=$?
"$compiler" build \
    "$project_root/tests/cases/program-build/invalid-callback-export.ab" \
    --emit shared-library -o "$output_directory/invalid-callback-export.so" \
    --fast --no-cache >"$output_directory/invalid-callback-export.out" \
    2>"$output_directory/invalid-callback-export.err"
invalid_callback_export_status=$?
set -e
[[ $invalid_export_status -ne 0 ]] || exit 1
grep -q 'error\[E_EXPORT_SIGNATURE_UNSUPPORTED\]' \
    "$output_directory/invalid-export.err"
[[ $invalid_callback_export_status -ne 0 ]] || exit 1
grep -q 'error\[E_EXPORT_SIGNATURE_UNSUPPORTED\]' \
    "$output_directory/invalid-callback-export.err"
# The refusal names the refused function's declaration, and the failed site has a file and line, not byte offsets.
grep -q -- '--> .*invalid-callback-export\.ab:8:1$' "$output_directory/invalid-callback-export.err"
# A name nothing declares has no declaration to name: the refusal is placed at the #exportFunction call.
set +e
"$compiler" build "$project_root/tests/cases/program-build/unknown-export.ab" \
    --emit shared-library -o "$output_directory/unknown-export.so" --fast --no-cache \
    >"$output_directory/unknown-export.out" 2>"$output_directory/unknown-export.err"
unknown_export_status=$?
set -e
[[ $unknown_export_status -ne 0 ]] || exit 1
grep -A2 'error\[E_EXPORT_SIGNATURE_UNSUPPORTED\]' "$output_directory/unknown-export.err" |
    grep -- '--> .*unknown-export\.ab:6:' > /dev/null || {
    echo "programmable build: the refused export of an undeclared function has no position" >&2
    head -4 "$output_directory/unknown-export.err" >&2
    exit 1
}
if grep -q 'compilerExportFunction` at [0-9]*:[0-9]*$' "$output_directory/invalid-callback-export.err"; then
    echo "programmable build: the export refusal reports raw byte offsets" >&2
    exit 1
fi

set +e
"$compiler" --emit-llvm \
    "$project_root/tests/cases/program-build/program-root.ab" \
    >"$output_directory/emit-build-plan.ll" \
    2>"$output_directory/emit-build-plan.err"
emit_plan_status=$?
set -e
[[ $emit_plan_status -ne 0 ]] || exit 1
grep -q 'error\[E_BUILD_COMMAND_UNSUPPORTED\]' \
    "$output_directory/emit-build-plan.err"

echo "programmable build: generated/nested programs + object/static/shared artifacts + C ABI export passed"
