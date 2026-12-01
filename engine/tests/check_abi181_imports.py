#!/usr/bin/env python3
"""ABI 1.81 (extension tab groups told to the host and the person's edits told back:
ReArcEngineSetTabGroupCallback, ReArcTabGroupSetProperties, ReArcTabSetGroup, ReArcTabGroupRemove,
ReArcTabGroupsGet; tab/116, security PRE-extension-tab-groups.md): preserve the ABI 1.80 struct
layouts and typecheck gated Swift adoption. Adds one struct (ReArcTabGroupEvent) and one callback
type.

The header that is checked is the one of this patch's own overlay commit, read with `git show`, so the
check stays true when later patches land on top. REARC_TEST_ABI_HEADER_DIR names another directory
with the patched headers and module map (a patch not applied yet)."""
import os
import subprocess
import tempfile
from pathlib import Path

from abi_import_check import SRC, check, overlay_commit

BASE = overlay_commit("tab/117-test-no-ipv6-probe.patch")  # ABI 1.80 (tab/117 changed no signature)
if "REARC_TEST_ABI_HEADER_DIR" not in os.environ:
    import abi_import_check
    headers = Path(tempfile.mkdtemp(prefix="rearc-abi181-headers-"))
    overlay = overlay_commit("tab/116-extension-tab-groups-host.patch")  # ABI 1.81
    for name in ("rearc_engine_abi.h", "rearc_engine_entry_mac.h", "module.modulemap"):
        (headers / name).write_bytes(subprocess.check_output(
            ["git", "-C", str(SRC), "show", f"{overlay}:chrome/browser/rearc_bridge/{name}"]))
    abi_import_check.BRIDGE = headers  # check() reads the new header from here

check(base_commit=BASE, base_minor=80, minor=81, adds_types=True,
      added=["ReArcEngineSetTabGroupCallback", "ReArcTabGroupSetProperties", "ReArcTabSetGroup",
             "ReArcTabGroupRemove", "ReArcTabGroupsGet"], swift='''import Foundation
import ReArcEngine
private var groupEvents: [(Int32, UInt64, UInt32, UInt32)] = []
func tabGroupsABI181(tab: UInt64) -> Bool {
    guard ReArcEngineABIMinorVersion() >= 81, ReArcEngineHasFeature("extension_tab_groups_host") else { return false }
    ReArcEngineSetTabGroupCallback({ _, event in
        guard let event else { return }
        groupEvents.append((event.pointee.group_id, event.pointee.tab_id, event.pointee.kind, event.pointee.color))
        _ = event.pointee.title.map { String(cString: $0) }
        _ = event.pointee.extension_id.map { String(cString: $0) }
        _ = (event.pointee.window_id, event.pointee.profile_id, event.pointee.collapsed)
    }, nil)
    _ = ReArcTabGroupsGet({ _, _ in }, nil)
    _ = ReArcTabGroupSetProperties(1, "Work", 2, -1)
    _ = ReArcTabGroupSetProperties(1, nil, -1, 1)
    _ = ReArcTabSetGroup(tab, -1)
    return ReArcTabGroupRemove(1) == ReArcStatus(REARC_OK)
}
''')
print("ABI 1.81: five functions, ReArcTabGroupEvent and its callback type added PASS")
