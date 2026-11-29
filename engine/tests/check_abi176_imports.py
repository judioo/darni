#!/usr/bin/env python3
"""ABI 1.76 (what of Safe Browsing a bridge tab holds: ReArcTabCopySafeBrowsingState, tab/108, the check of tab/079's adapter at Chromium 159): preserve the ABI 1.75 struct layouts and typecheck gated Swift adoption.

The header that is checked is the one of this patch's own overlay commit, read with `git show`, so the
check stays true when later patches land on top. The two commits are found by their patches' names
(abi_import_check.overlay_commit), not by hash: the overlay is one commit per patch.
REARC_TEST_ABI_HEADER_DIR names another directory with the patched headers and module map (a patch
not applied yet)."""
import os
import subprocess
import tempfile
from pathlib import Path

from abi_import_check import SRC, check, overlay_commit

BASE = overlay_commit("tab/107-native-messaging-own-directory.patch")  # ABI 1.75
if "REARC_TEST_ABI_HEADER_DIR" not in os.environ:
    import abi_import_check
    headers = Path(tempfile.mkdtemp(prefix="rearc-abi176-headers-"))
    overlay = overlay_commit("tab/108-safe-browsing-tab-state.patch")  # ABI 1.76
    for name in ("rearc_engine_abi.h", "rearc_engine_entry_mac.h", "module.modulemap"):
        (headers / name).write_bytes(subprocess.check_output(
            ["git", "-C", str(SRC), "show", f"{overlay}:chrome/browser/rearc_bridge/{name}"]))
    abi_import_check.BRIDGE = headers  # check() reads the new header from here

# One call that answers with JSON: a host reaches it by symbol lookup, so no type is added.
check(base_commit=BASE, base_minor=75, minor=76,
      added=["ReArcTabCopySafeBrowsingState"], swift='''import Foundation
import ReArcEngine
func safeBrowsingOnTabABI176(tab: UInt64) -> String? {
    guard ReArcEngineABIMinorVersion() >= 76, ReArcEngineHasFeature("safe_browsing_tab_state") else { return nil }
    var json: UnsafeMutablePointer<CChar>?
    guard ReArcTabCopySafeBrowsingState(tab, &json) == ReArcStatus(REARC_OK), let json else { return nil }
    defer { ReArcBufferFree(json) }
    return String(cString: json)
}
''')
print("ABI 1.76: one function, no struct and no callback type added PASS")
