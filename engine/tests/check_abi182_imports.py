#!/usr/bin/env python3
"""ABI 1.82 (the host is asked before an extension's tabs.group or tabs.ungroup changes a tab's
group: ReArcEngineSetTabGroupAskCallback; tab/122, security PRE-tab-122-extension-tab-group-ask.md):
preserve the ABI 1.81 struct layouts and typecheck gated Swift adoption. Adds one function and one
callback type (ReArcTabGroupAskCallback), and no struct: a tab id and an action go in, a number
comes out, and no string crosses.

The callback is the one of the ABI that is synchronous and returns a value; the check asserts that
its type returns `uint32_t` and that every other callback type still returns `void`, so a second
one of this kind cannot be added without this file saying so (each needs its own security PRE).

The header that is checked is the one of this patch's own overlay commit, read with `git show`, so
the check stays true when later patches land on top. REARC_TEST_ABI_HEADER_DIR names another
directory with the patched headers and module map (a patch not applied yet)."""
import os
import re
import subprocess
import tempfile
from pathlib import Path

from abi_import_check import SRC, check, overlay_commit

BASE = overlay_commit("tab/121-no-apps-folder.patch")  # ABI 1.81 (tab/117 to tab/121 changed no signature)
if "REARC_TEST_ABI_HEADER_DIR" not in os.environ:
    import abi_import_check
    headers = Path(tempfile.mkdtemp(prefix="rearc-abi182-headers-"))
    overlay = overlay_commit("tab/122-extension-tab-group-ask.patch")  # ABI 1.82
    for name in ("rearc_engine_abi.h", "rearc_engine_entry_mac.h", "module.modulemap"):
        (headers / name).write_bytes(subprocess.check_output(
            ["git", "-C", str(SRC), "show", f"{overlay}:chrome/browser/rearc_bridge/{name}"]))
    abi_import_check.BRIDGE = headers  # check() reads the new header from here

check(base_commit=BASE, base_minor=81, minor=82, adds_types=True,
      added=["ReArcEngineSetTabGroupAskCallback"], swift='''import Foundation
import ReArcEngine
private var asked: [(UInt64, UInt32)] = []
func tabGroupAskABI182() -> Bool {
    guard ReArcEngineABIMinorVersion() >= 82, ReArcEngineHasFeature("extension_tab_group_ask") else { return false }
    ReArcEngineSetTabGroupAskCallback({ _, tab, action in
        asked.append((tab, action))
        if action == UInt32(REARC_TAB_GROUP_ACTION_LEAVE) { return UInt32(REARC_TAB_GROUP_REFUSE_SPLIT) }
        return action == UInt32(REARC_TAB_GROUP_ACTION_JOIN) ? UInt32(REARC_TAB_GROUP_REFUSE_PINNED) : UInt32(REARC_TAB_GROUP_ALLOW)
    }, nil)
    ReArcEngineSetTabGroupAskCallback(nil, nil)
    return true
}
// The shell reaches the setter by symbol lookup (it compiles against an older header too): the
// types it casts to must be the header's.
typealias AskCallback = @convention(c) (UnsafeMutableRawPointer?, UInt64, UInt32) -> UInt32
typealias AskSetter = @convention(c) (AskCallback?, UnsafeMutableRawPointer?) -> Void
let headerSetter: AskSetter = ReArcEngineSetTabGroupAskCallback
let headerCallback: ReArcTabGroupAskCallback = { _, _, _ in 0 }
let shellCallback: AskCallback = headerCallback
''')

import abi_import_check  # noqa: E402  (BRIDGE may have been replaced above)
header = (abi_import_check.BRIDGE / "rearc_engine_abi.h").read_text()
old = subprocess.check_output(["git", "-C", str(SRC), "show", f"{BASE}:chrome/browser/rearc_bridge/rearc_engine_abi.h"], text=True)
assert set(re.findall(r"typedef struct (\w+)\s*\{", header)) == set(re.findall(r"typedef struct (\w+)\s*\{", old)), "no struct added"
returning = dict((name, kind) for kind, name in re.findall(r"typedef (\w[\w* ]*?)\s*\(\*(ReArc\w+)\)", header))
assert returning["ReArcTabGroupAskCallback"] == "uint32_t", returning["ReArcTabGroupAskCallback"]
others = {name: kind for name, kind in returning.items() if name != "ReArcTabGroupAskCallback" and kind != "void"}
assert not others, f"a callback type that returns a value needs its own security PRE: {others}"
added_types = set(returning) - set(name for _, name in re.findall(r"typedef (\w[\w* ]*?)\s*\(\*(ReArc\w+)\)", old))
assert added_types == {"ReArcTabGroupAskCallback"}, added_types
for name, value in (("REARC_TAB_GROUP_ALLOW", 0), ("REARC_TAB_GROUP_REFUSE_SPLIT", 1), ("REARC_TAB_GROUP_REFUSE_PINNED", 2),
                    ("REARC_TAB_GROUP_ACTION_JOIN", 0), ("REARC_TAB_GROUP_ACTION_LEAVE", 1)):
    assert re.search(rf"\b{name} = {value}\b", header), name
for path in ("chrome/app/framework.exports", "chrome/app/framework.order"):
    if "REARC_TEST_ABI_HEADER_DIR" in os.environ:
        break  # a patch not applied yet: its export lists are in the patch, not in a commit
    text = subprocess.check_output(["git", "-C", str(SRC), "show", f"{overlay}:{path}"], text=True)
    assert "_ReArcEngineSetTabGroupAskCallback\n" in text, path
print("ABI 1.82: one function and one callback type added, no struct; the one callback that returns a value is "
      "ReArcTabGroupAskCallback (uint32_t) PASS")
