#!/usr/bin/env python3
"""ABI 1.78 (debugger sessions told to the host: ReArcEngineSetDebuggerCallback, ReArcDebuggerStop,
ReArcDebuggerGetSessions, tab/112, security DB-01): preserve the ABI 1.77 struct layouts and
typecheck gated Swift adoption. Adds one struct (ReArcDebuggerEvent) and one callback type.

The header that is checked is the one of this patch's own overlay commit, read with `git show`, so the
check stays true when later patches land on top. REARC_TEST_ABI_HEADER_DIR names another directory
with the patched headers and module map (a patch not applied yet)."""
import os
import subprocess
import tempfile
from pathlib import Path

from abi_import_check import SRC, check, overlay_commit

BASE = overlay_commit("tab/111-boost-styles-host-world.patch")  # ABI 1.77
if "REARC_TEST_ABI_HEADER_DIR" not in os.environ:
    import abi_import_check
    headers = Path(tempfile.mkdtemp(prefix="rearc-abi178-headers-"))
    overlay = overlay_commit("tab/112-debugger-sessions.patch")  # ABI 1.78
    for name in ("rearc_engine_abi.h", "rearc_engine_entry_mac.h", "module.modulemap"):
        (headers / name).write_bytes(subprocess.check_output(
            ["git", "-C", str(SRC), "show", f"{overlay}:chrome/browser/rearc_bridge/{name}"]))
    abi_import_check.BRIDGE = headers  # check() reads the new header from here

check(base_commit=BASE, base_minor=77, minor=78, adds_types=True,
      added=["ReArcEngineSetDebuggerCallback", "ReArcDebuggerStop", "ReArcDebuggerGetSessions"], swift='''import Foundation
import ReArcEngine
private var debuggerEvents: [(UInt64, UInt64, UInt32)] = []
func debuggerSessionsABI178() -> Bool {
    guard ReArcEngineABIMinorVersion() >= 78, ReArcEngineHasFeature("debugger_sessions") else { return false }
    ReArcEngineSetDebuggerCallback({ _, event in
        guard let event else { return }
        debuggerEvents.append((event.pointee.session_id, event.pointee.tab_id, event.pointee.kind))
        _ = event.pointee.extension_id.map { String(cString: $0) }
        _ = event.pointee.extension_name.map { String(cString: $0) }
    }, nil)
    _ = ReArcDebuggerGetSessions({ _, _ in }, nil)
    return ReArcDebuggerStop(0) == ReArcStatus(REARC_OK)
}
''')
print("ABI 1.78: three functions, ReArcDebuggerEvent and its callback type added PASS")
