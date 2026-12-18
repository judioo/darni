# Keep shell/Package.resolved as it was around a build or a test run. Sourced, not run.
# Tested by shell/scripts/release/tests/test_package_resolved.py.
#
# swift test, swift build and xcodebuild delete or rewrite shell/Package.resolved while they
# resolve the package (plain swift test drops the Sparkle pin). keep_package_resolved copies the
# file as it is before the run. put_back_package_resolved puts exactly that copy back if the
# file changed, so a change that was not committed is never lost (security,
# MERGE-49e041964..1f61bdcbd-ios-device-install.md). When there was no file before the run,
# nothing is put back. Users: ios/scripts/build-helpers.sh (the iOS device and TestFlight
# builds, real-store-tests.sh), chromium-compile-check.sh, train.sh --checks and the job
# affected-tests.sh --run starts.
# Usage: keep_package_resolved <repo root> <scratch folder>, then put_back_package_resolved.
keep_package_resolved() {
    _darni_resolved="$1/shell/Package.resolved"
    _darni_resolved_copy=""
    if [ -f "$_darni_resolved" ]; then
        _darni_resolved_copy="$2/Package.resolved.before-build"
        cp -p "$_darni_resolved" "$_darni_resolved_copy"
    fi
}

put_back_package_resolved() {
    [ -n "${_darni_resolved_copy:-}" ] && [ -f "$_darni_resolved_copy" ] || return 0
    cmp -s "$_darni_resolved_copy" "$_darni_resolved" 2>/dev/null || cp -p "$_darni_resolved_copy" "$_darni_resolved"
}
