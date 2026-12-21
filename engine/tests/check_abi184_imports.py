#!/usr/bin/env python3
"""ABI 1.84 (a discard that asks the page first: ReArcTabDiscardAskingPage; tab/125, the automatic
tab unload keeps a tab's back and forward history, security PRE-tab-discard-asking-page.md):
preserve the ABI 1.83 struct layouts and typecheck gated Swift adoption. Adds one function and one
callback type (ReArcDiscardCallback, which returns nothing), and no struct: a tab id goes in, one
status comes back, posted.

The shell reaches the function by symbol lookup (ChromiumTabDiscardAsking.swift), so the types it
casts to are checked against the header's here.

The header that is checked is the one of this patch's own overlay commit, read with `git show`,
so the check stays true when later patches land on top. REARC_TEST_ABI_HEADER_DIR names another
directory with the patched headers and module map (a patch not applied yet). REARC_TEST_ABI_OVERLAY
names the overlay commit when it is not under HEAD yet: its headers and export lists are then read
from that commit."""
import os
import re
import subprocess
import tempfile
from pathlib import Path

from abi_import_check import SRC, check, overlay_commit

BASE = overlay_commit("tab/123-site-data-and-certificate.patch")  # ABI 1.83 (tab/124 changes no ABI)
overlay = None
if "REARC_TEST_ABI_HEADER_DIR" not in os.environ:
    import abi_import_check
    headers = Path(tempfile.mkdtemp(prefix="rearc-abi184-headers-"))
    overlay = os.environ.get("REARC_TEST_ABI_OVERLAY") or overlay_commit("tab/125-discard-asking-page.patch")  # ABI 1.84
    for name in ("rearc_engine_abi.h", "rearc_engine_entry_mac.h", "module.modulemap"):
        (headers / name).write_bytes(subprocess.check_output(
            ["git", "-C", str(SRC), "show", f"{overlay}:chrome/browser/rearc_bridge/{name}"]))
    abi_import_check.BRIDGE = headers  # check() reads the new header from here

check(base_commit=BASE, base_minor=83, minor=84, adds_types=True,
      added=["ReArcTabDiscardAskingPage"], swift='''import Foundation
import ReArcEngine
private var answers: [ReArcStatus] = []
func discardAskingABI184(tab: UInt64) -> Bool {
    guard ReArcEngineABIMinorVersion() >= 84, ReArcEngineHasFeature("tab_discard_asking") else { return false }
    let status = ReArcTabDiscardAskingPage(tab, { _, status in answers.append(status) }, nil)
    return status == REARC_OK
}
// The shell reaches it by symbol lookup (it compiles against an older header too): the types it
// casts to must be the header's.
typealias Answered = @convention(c) (UnsafeMutableRawPointer?, ReArcStatus) -> Void
typealias DiscardAskingPage = @convention(c) (UInt64, Answered?, UnsafeMutableRawPointer?) -> ReArcStatus
let headerDiscardAskingPage: DiscardAskingPage = ReArcTabDiscardAskingPage
let headerAnswered: ReArcDiscardCallback = { _, _ in }
let shellAnswered: Answered = headerAnswered
''')

import abi_import_check  # noqa: E402  (BRIDGE may have been replaced above)
header = (abi_import_check.BRIDGE / "rearc_engine_abi.h").read_text()
old = subprocess.check_output(["git", "-C", str(SRC), "show", f"{BASE}:chrome/browser/rearc_bridge/rearc_engine_abi.h"], text=True)
assert set(re.findall(r"typedef struct (\w+)\s*\{", header)) == set(re.findall(r"typedef struct (\w+)\s*\{", old)), "no struct added"
returning = dict((name, kind) for kind, name in re.findall(r"typedef (\w[\w* ]*?)\s*\(\*(ReArc\w+)\)", header))
assert returning["ReArcDiscardCallback"] == "void", returning["ReArcDiscardCallback"]
others = {name: kind for name, kind in returning.items() if name != "ReArcTabGroupAskCallback" and kind != "void"}
assert not others, f"a callback type that returns a value needs its own security PRE: {others}"
added_types = set(returning) - set(name for _, name in re.findall(r"typedef (\w[\w* ]*?)\s*\(\*(ReArc\w+)\)", old))
assert added_types == {"ReArcDiscardCallback"}, added_types
# The shell's lookup type is the header's (ChromiumTabDiscardAsking.swift).
shell = (Path(__file__).resolve().parents[2] / "shell/Sources/ReArc/Chromium/ChromiumTabDiscardAsking.swift")
if shell.exists():
    text = shell.read_text()
    assert "@convention(c) (UInt64, Answered?, UnsafeMutableRawPointer?) -> ReArcStatus" in text, "shell lookup type"
    assert "@convention(c) (UnsafeMutableRawPointer?, ReArcStatus) -> Void" in text, "shell callback type"
for path in ("chrome/app/framework.exports", "chrome/app/framework.order"):
    if overlay is None:
        break  # a patch not applied yet: its export lists are in the patch, not in a commit
    text = subprocess.check_output(["git", "-C", str(SRC), "show", f"{overlay}:{path}"], text=True)
    assert "_ReArcTabDiscardAskingPage\n" in text, path
print("ABI 1.84: one function and one callback type (returns void) added, no struct; the shell's lookup "
      "types are the header's PASS")
