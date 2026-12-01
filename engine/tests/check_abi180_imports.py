#!/usr/bin/env python3
"""ABI 1.80 (Turn Off on the debugger strip: ReArcProfileDisableExtension, disable only, tab/115,
security DB-01): preserve the ABI 1.79 struct layouts and typecheck gated Swift adoption.

The header that is checked is the one of this patch's own overlay commit, read with `git show`, so the
check stays true when later patches land on top. REARC_TEST_ABI_HEADER_DIR names another directory
with the patched headers and module map (a patch not applied yet)."""
import os
import subprocess
import tempfile
from pathlib import Path

from abi_import_check import SRC, check, overlay_commit

BASE = overlay_commit("tab/114-extension-tabs-move.patch")  # ABI 1.79
if "REARC_TEST_ABI_HEADER_DIR" not in os.environ:
    import abi_import_check
    headers = Path(tempfile.mkdtemp(prefix="rearc-abi180-headers-"))
    overlay = overlay_commit("tab/115-extension-disable.patch")  # ABI 1.80
    for name in ("rearc_engine_abi.h", "rearc_engine_entry_mac.h", "module.modulemap"):
        (headers / name).write_bytes(subprocess.check_output(
            ["git", "-C", str(SRC), "show", f"{overlay}:chrome/browser/rearc_bridge/{name}"]))
    abi_import_check.BRIDGE = headers  # check() reads the new header from here

check(base_commit=BASE, base_minor=79, minor=80,
      added=["ReArcProfileDisableExtension"], swift='''import Foundation
import ReArcEngine
func turnOffABI180(profile: UInt64, extensionID: String) -> Bool {
    guard ReArcEngineABIMinorVersion() >= 80, ReArcEngineHasFeature("extension_disable") else { return false }
    return ReArcProfileDisableExtension(profile, extensionID) == ReArcStatus(REARC_OK)
}
''')
print("ABI 1.80: one function, no struct and no callback type added PASS")
