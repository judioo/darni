# The setup of a shell build against the Chromium engine. Sourced, not run, by
# bundle-chromium.sh (the app bundle) and chromium-compile-check.sh (the REARC_CHROMIUM compile
# check). Tested by shell/scripts/release/tests/test_engine_build_env.py.
#
# Both build in the same scratch folder (shell/.build-chromium by default), and two builds in
# one scratch folder at once can clash: run either under the heavy-job lock (release.sh holds it
# for bundle-chromium.sh; train.sh and affected-tests.sh --run hold it for the compile check).

# engine_build_env <bridge dir> <engine out dir> <scratch folder>: the two public headers and the
# module map (C-ABI.md: "Expose the two public headers and module map in an include directory")
# copied into <scratch>/include, and REARC_CHROMIUM_OUT and REARC_ENGINE_INCLUDE exported, which
# make Package.swift build the Chromium module. Fails, naming the file, when a header is missing.
engine_build_env() {
    local bridge="$1" out="$2" include="$3/include" header
    for header in rearc_engine_abi.h rearc_engine_entry_mac.h module.modulemap; do
        [ -f "$bridge/$header" ] || { echo "missing $bridge/$header" >&2; return 1; }
    done
    mkdir -p "$include" || return 1
    for header in rearc_engine_abi.h rearc_engine_entry_mac.h module.modulemap; do
        cp "$bridge/$header" "$include/$header" || return 1
    done
    export REARC_CHROMIUM_OUT="$out" REARC_ENGINE_INCLUDE="$include"
}

# darni_main_checkout <any checkout of the repository>: the main checkout (the first working
# tree git lists), where engine/chromium and the engine out dirs are.
darni_main_checkout() {
    git -C "$1" worktree list --porcelain | sed -n '1s/^worktree //p'
}
