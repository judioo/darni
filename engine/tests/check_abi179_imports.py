#!/usr/bin/env python3
"""ABI 1.79 (tabs.move asked of the host: extension tab request kind 5 and
ReArcExtensionTabRequestGetIndex, tab/114): preserve the ABI 1.78 struct layouts (the request
struct is unchanged; the index comes from the new call) and typecheck gated Swift adoption.

The header that is checked is the one of this patch's own overlay commit, read with `git show`, so the
check stays true when later patches land on top. REARC_TEST_ABI_HEADER_DIR names another directory
with the patched headers and module map (a patch not applied yet)."""
import os
import subprocess
import tempfile
from pathlib import Path

from abi_import_check import SRC, check, overlay_commit

BASE = overlay_commit("tab/113-extension-tab-size.patch")  # ABI 1.78
if "REARC_TEST_ABI_HEADER_DIR" not in os.environ:
    import abi_import_check
    headers = Path(tempfile.mkdtemp(prefix="rearc-abi179-headers-"))
    overlay = overlay_commit("tab/114-extension-tabs-move.patch")  # ABI 1.79
    for name in ("rearc_engine_abi.h", "rearc_engine_entry_mac.h", "module.modulemap"):
        (headers / name).write_bytes(subprocess.check_output(
            ["git", "-C", str(SRC), "show", f"{overlay}:chrome/browser/rearc_bridge/{name}"]))
    abi_import_check.BRIDGE = headers  # check() reads the new header from here

check(base_commit=BASE, base_minor=78, minor=79,
      added=["ReArcExtensionTabRequestGetIndex"], swift='''import Foundation
import ReArcEngine
func moveIndexABI179(_ request: UInt64) -> Int32? {
    guard ReArcEngineABIMinorVersion() >= 79, ReArcEngineHasFeature("extension_tab_move") else { return nil }
    var index: Int32 = -1
    guard ReArcExtensionTabRequestGetIndex(request, &index) == ReArcStatus(REARC_OK) else { return nil }
    return index
}
''')
print("ABI 1.79: one function, no struct and no callback type added PASS")
