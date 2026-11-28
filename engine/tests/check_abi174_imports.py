#!/usr/bin/env python3
"""ABI 1.74 (the person's Sleep freezes at once: ReArcTabFreezeNow, tab/106): preserve the ABI 1.73 struct layouts and typecheck gated Swift adoption.

The header that is checked is the one of this patch's own overlay commit, read with `git show`, so the
check stays true when later patches land on top. REARC_TEST_ABI_HEADER_DIR names another directory with
the patched headers and module map (a patch not applied yet)."""
import os
import subprocess
import tempfile
from pathlib import Path

SRC = Path(__file__).resolve().parents[1] / "chromium/src"
BASE = "faf0faf7a4"
# faf0faf7a4: the overlay through tab/104 on 156.0.8078.114 (ABI 1.73, bridge 0.86.0).
OVERLAY = "c7fa9acc3b"
# c7fa9acc3b: tab/106 on it (ABI 1.74, bridge 0.87.0).
if "REARC_TEST_ABI_HEADER_DIR" not in os.environ:
    headers = Path(tempfile.mkdtemp(prefix="rearc-abi174-headers-"))
    for name in ("rearc_engine_abi.h", "rearc_engine_entry_mac.h", "module.modulemap"):
        (headers / name).write_bytes(subprocess.check_output(
            ["git", "-C", str(SRC), "show", f"{OVERLAY}:chrome/browser/rearc_bridge/{name}"]))
    os.environ["REARC_TEST_ABI_HEADER_DIR"] = str(headers)

from abi_import_check import check  # noqa: E402 (after the header directory is chosen)

# One scalar call, no callback: a host reaches it by symbol lookup, so no type is added.
check(base_commit=BASE, base_minor=73, minor=74,
      added=["ReArcTabFreezeNow"], swift='''import Foundation
import ReArcEngine
func sleepByPersonABI174(tab: UInt64) -> ReArcStatus {
    guard ReArcEngineABIMinorVersion() >= 74, ReArcEngineHasFeature("tab_freeze_now") else {
        return ReArcTabFreeze(tab)
    }
    let status = ReArcTabFreezeNow(tab)
    var requested = false
    var frozen = false
    _ = ReArcTabGetFreezeState(tab, &requested, &frozen)
    return status
}
''')
print("ABI 1.74: one function, no struct and no callback type added PASS")
