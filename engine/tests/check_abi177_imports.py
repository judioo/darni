#!/usr/bin/env python3
"""ABI 1.77 (external extensions are not read from Google Chrome's system folder: ReArcEngineCopyExternalExtensionsState, tab/109, security EX-01): preserve the ABI 1.76 struct layouts and typecheck gated Swift adoption.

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

BASE = overlay_commit("tab/108-safe-browsing-tab-state.patch")  # ABI 1.76
if "REARC_TEST_ABI_HEADER_DIR" not in os.environ:
    import abi_import_check
    headers = Path(tempfile.mkdtemp(prefix="rearc-abi177-headers-"))
    overlay = overlay_commit("tab/109-external-extensions-own-directory.patch")  # ABI 1.77
    for name in ("rearc_engine_abi.h", "rearc_engine_entry_mac.h", "module.modulemap"):
        (headers / name).write_bytes(subprocess.check_output(
            ["git", "-C", str(SRC), "show", f"{overlay}:chrome/browser/rearc_bridge/{name}"]))
    abi_import_check.BRIDGE = headers  # check() reads the new header from here

# One call that answers with JSON: a host reaches it by symbol lookup, so no type is added.
check(base_commit=BASE, base_minor=76, minor=77,
      added=["ReArcEngineCopyExternalExtensionsState"], swift='''import Foundation
import ReArcEngine
func externalExtensionsFolderABI177() -> String? {
    guard ReArcEngineABIMinorVersion() >= 77, ReArcEngineHasFeature("external_extensions_own_directory") else { return nil }
    var json: UnsafeMutablePointer<CChar>?
    guard ReArcEngineCopyExternalExtensionsState(&json) == ReArcStatus(REARC_OK), let json else { return nil }
    defer { ReArcBufferFree(json) }
    return String(cString: json)
}
''')
print("ABI 1.77: one function, no struct and no callback type added PASS")
