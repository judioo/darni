#!/usr/bin/env python3
"""ABI 1.83 (one site's cache or cookies cleared, and the page's connection: ReArcTabClearSiteData,
ReArcTabGetConnectionInfo; tab/123, the owner's report of 2026-12-07 on the site controls panel):
preserve the ABI 1.82 struct layouts and typecheck gated Swift adoption. Adds two functions and
one callback type (ReArcSiteDataClearedCallback, which returns nothing), and no struct: a tab id,
an origin and a kind go in, a status, the site's name and a count come back; the connection is
JSON the host frees.

The shell reaches both functions by symbol lookup (ChromiumSiteData.swift), so the types it casts
to are checked against the header's here.

The header that is checked is the one of this patch's own overlay commit, read with `git show`,
so the check stays true when later patches land on top. REARC_TEST_ABI_HEADER_DIR names another
directory with the patched headers and module map (a patch not applied yet). REARC_TEST_ABI_OVERLAY
names the overlay commit when it is not under HEAD yet (a dev build from its own ref): its headers
and export lists are then read from that commit."""
import os
import re
import subprocess
import tempfile
from pathlib import Path

from abi_import_check import SRC, check, overlay_commit

BASE = overlay_commit("tab/122-extension-tab-group-ask.patch")  # ABI 1.82
overlay = None
if "REARC_TEST_ABI_HEADER_DIR" not in os.environ:
    import abi_import_check
    headers = Path(tempfile.mkdtemp(prefix="rearc-abi183-headers-"))
    overlay = os.environ.get("REARC_TEST_ABI_OVERLAY") or overlay_commit("tab/123-site-data-and-certificate.patch")  # ABI 1.83
    for name in ("rearc_engine_abi.h", "rearc_engine_entry_mac.h", "module.modulemap"):
        (headers / name).write_bytes(subprocess.check_output(
            ["git", "-C", str(SRC), "show", f"{overlay}:chrome/browser/rearc_bridge/{name}"]))
    abi_import_check.BRIDGE = headers  # check() reads the new header from here

check(base_commit=BASE, base_minor=82, minor=83, adds_types=True,
      added=["ReArcTabClearSiteData", "ReArcTabGetConnectionInfo"], swift='''import Foundation
import ReArcEngine
private var answers: [(ReArcStatus, UInt32, String, UInt32)] = []
func siteDataABI183(tab: UInt64) -> Bool {
    guard ReArcEngineABIMinorVersion() >= 83, ReArcEngineHasFeature("site_data") else { return false }
    let status = "https://www.example.com".withCString { origin in
        ReArcTabClearSiteData(tab, origin, UInt32(REARC_SITE_DATA_COOKIES), { _, status, _, kind, site, removed in
            answers.append((status, kind, site.map { String(cString: $0) } ?? "", removed))
        }, nil)
    }
    var json: UnsafeMutablePointer<CChar>?
    if ReArcTabGetConnectionInfo(tab, &json) == REARC_OK, let json {
        defer { ReArcBufferFree(json) }
        _ = String(cString: json)
    }
    return status == REARC_OK && UInt32(REARC_SITE_DATA_CACHE) == 1
}
// The shell reaches both by symbol lookup (it compiles against an older header too): the types it
// casts to must be the header's.
typealias Cleared = @convention(c) (UnsafeMutableRawPointer?, ReArcStatus, UInt64, UInt32, UnsafePointer<CChar>?, UInt32) -> Void
typealias Clear = @convention(c) (UInt64, UnsafePointer<CChar>?, UInt32, Cleared?, UnsafeMutableRawPointer?) -> ReArcStatus
typealias GetConnection = @convention(c) (UInt64, UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?) -> ReArcStatus
let headerClear: Clear = ReArcTabClearSiteData
let headerGetConnection: GetConnection = ReArcTabGetConnectionInfo
let headerCleared: ReArcSiteDataClearedCallback = { _, _, _, _, _, _ in }
let shellCleared: Cleared = headerCleared
''')

import abi_import_check  # noqa: E402  (BRIDGE may have been replaced above)
header = (abi_import_check.BRIDGE / "rearc_engine_abi.h").read_text()
old = subprocess.check_output(["git", "-C", str(SRC), "show", f"{BASE}:chrome/browser/rearc_bridge/rearc_engine_abi.h"], text=True)
assert set(re.findall(r"typedef struct (\w+)\s*\{", header)) == set(re.findall(r"typedef struct (\w+)\s*\{", old)), "no struct added"
returning = dict((name, kind) for kind, name in re.findall(r"typedef (\w[\w* ]*?)\s*\(\*(ReArc\w+)\)", header))
assert returning["ReArcSiteDataClearedCallback"] == "void", returning["ReArcSiteDataClearedCallback"]
others = {name: kind for name, kind in returning.items() if name != "ReArcTabGroupAskCallback" and kind != "void"}
assert not others, f"a callback type that returns a value needs its own security PRE: {others}"
added_types = set(returning) - set(name for _, name in re.findall(r"typedef (\w[\w* ]*?)\s*\(\*(ReArc\w+)\)", old))
assert added_types == {"ReArcSiteDataClearedCallback"}, added_types
for name, value in (("REARC_SITE_DATA_CACHE", 1), ("REARC_SITE_DATA_COOKIES", 2)):
    assert re.search(rf"\b{name} = {value}\b", header), name
# The shell's numbers for the two kinds (SiteDataKind.engineValue) are the header's.
kinds = (Path(__file__).resolve().parents[2] / "shell/Sources/SidebarModel/SiteDataAndConnection.swift").read_text()
assert re.search(r"case \.cache: return 1\b", kinds) and re.search(r"case \.cookies: return 2\b", kinds), "SiteDataKind.engineValue"
for path in ("chrome/app/framework.exports", "chrome/app/framework.order"):
    if overlay is None:
        break  # a patch not applied yet: its export lists are in the patch, not in a commit
    text = subprocess.check_output(["git", "-C", str(SRC), "show", f"{overlay}:{path}"], text=True)
    assert "_ReArcTabClearSiteData\n" in text and "_ReArcTabGetConnectionInfo\n" in text, path
print("ABI 1.83: two functions and one callback type (returns void) added, no struct; the shell's lookup types "
      "and kind numbers are the header's PASS")
